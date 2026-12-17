from __future__ import annotations

import tomllib
from pathlib import Path
from typing import Any

from ruamel.yaml import YAML
from ruamel.yaml.error import YAMLError

from repomod import paths
from repomod.catalog import load_catalog_cached
from repomod.rules.actions import ActionPins
from repomod.rules.ci_workflow import _step_problem, _trigger_problem
from repomod.rules.consistency import _declared_make_targets
from repomod.rules.workflows import read_workflow_sources
from repomod.run_cache import cached
from repomod.types import Finding, Repository, operational, violation

_SETTINGS = {
    'rust.unsafe_code=forbid',
    'clippy.needless_pass_by_value=deny',
    'clippy.redundant_clone=deny',
    'ty.missing-type-argument=error',
    'ty.unsound-return-statement=error',
    'ty.unused-ignore-comment=error',
    'ruff.ANN401=selected',
}


def _policy() -> dict[str, Any]:
    path = paths.POLICY / 'retention.toml'
    return cached(("retention-policy", path), lambda: _read_policy(path))


def _read_policy(path: Path) -> dict[str, Any]:
    if path.is_symlink():
        raise ValueError('retention policy is a symlink')
    try:
        data = tomllib.loads(path.read_text(encoding='utf-8'))
        catalog = load_catalog_cached(paths.CATALOG)
    except (OSError, ValueError) as error:
        raise ValueError(f'cannot load retention policy or catalog: {error}') from error
    if set(data) != {'version', 'mutation-lane', 'coverage-target', 'strict-profile'} or data['version'] != 1:
        raise ValueError('unknown or missing retention guarantee, or invalid version')
    known = {str(repo.id) for repo in (*catalog.repositories, *catalog.ignored, *catalog.retired_checkouts)}
    known.update(str(repo) for repo in catalog.pending)
    for guarantee in ('mutation-lane', 'coverage-target'):
        section = data[guarantee]
        if (not isinstance(section, dict) or set(section) != {'repositories'}
                or not isinstance(section['repositories'], list)):
            raise ValueError(f'invalid {guarantee} policy')
        if any(not isinstance(repo, str) or repo not in known for repo in section['repositories']):
            raise ValueError(f'{guarantee} names a repository outside the catalog')
    strict = data['strict-profile']
    if not isinstance(strict, dict):
        raise ValueError('invalid strict-profile policy')
    for repo, entry in strict.items():
        if repo not in known:
            raise ValueError(f'strict-profile names a repository outside the catalog: {repo}')
        if not isinstance(entry, dict) or set(entry) != {'settings'} or not isinstance(entry['settings'], list):
            raise ValueError(f'invalid strict-profile settings for {repo}')
        if any(not isinstance(setting, str) or setting not in _SETTINGS for setting in entry['settings']):
            raise ValueError(f'unknown strict-profile setting for {repo}')
    return data


def _registered(repository: Repository, guarantee: str) -> bool:
    """Whether the retention policy explicitly registers the repository for a guarantee."""
    return str(repository.id) in _policy()[guarantee]['repositories']


def _targets(root: Path, repository: Repository, rule: str, target: str) -> list[Finding]:
    path = root / 'Makefile'
    try:
        declared = _declared_make_targets(path) if path.is_file() else set()
        source = path.read_text(encoding='utf-8') if path.is_file() else ''
    except (OSError, UnicodeError) as error:
        return [operational(repository, rule, 'Makefile', str(error))]
    if declared is None:
        return [operational(repository, rule, 'Makefile', f'cannot determine {target} target')]
    rules = (line.partition(':')[0].split() for line in source.splitlines()
             if line and not line[0].isspace() and ':' in line and not line.startswith('#'))
    has_rule = any(target in names and '.PHONY' not in names for names in rules)
    return [] if target in declared and has_rule else [
        violation(repository, rule, 'Makefile', f'missing {target} target')
    ]


def _mutation(root: Path, repository: Repository, rule: str, pin: str) -> list[Finding]:
    findings = _targets(root, repository, rule, 'mutants-diff')
    sources, problems = read_workflow_sources(root)
    findings.extend(operational(repository, rule, path, message) for path, message in problems)
    if not sources:
        pins = None
    else:
        try:
            pins = ActionPins.read(root)
        except ValueError as error:
            return [*findings, operational(repository, rule, None, str(error))]
    for path, source in sources:
        assert pins is not None
        try:
            doc = YAML(typ='safe').load(source)
        except YAMLError as error:
            findings.append(operational(repository, rule, path, f'cannot parse workflow YAML: {error}'))
            continue
        if not isinstance(doc, dict):
            continue
        pr, trigger_problem = _trigger_problem(doc, root)
        if not pr or trigger_problem is not None:
            continue
        jobs = doc.get('jobs', {})
        if not isinstance(jobs, dict):
            continue
        for job in jobs.values():
            if not isinstance(job, dict) or not isinstance(job.get('steps'), list):
                continue
            if job.get('if') == "github.event_name == 'pull_request'":
                job = {key: value for key, value in job.items() if key != 'if'}
            steps = [step for step in job['steps'] if isinstance(step, dict)]
            for index, step in enumerate(steps):
                if _step_problem(doc, job, step, frozenset({'mutants-diff'})) is not None:
                    continue
                setup = [
                    item for item in steps[:index]
                    if 'if' not in item and item.get('continue-on-error', False) is False
                ]
                checkout = any(
                    pins.approves_step(item.get('uses'), 'actions/checkout', path)
                    and isinstance(item.get('with'), dict) and item['with'].get('fetch-depth') == 0
                    for item in setup
                )
                tool = any(
                    pins.approves_step(item.get('uses'), 'taiki-e/install-action', path)
                    and isinstance(item.get('with'), dict)
                    and item['with'].get('tool') == f'cargo-mutants@{pin}'
                    for item in setup
                )
                if checkout and tool:
                    return findings
    message = ('missing supported pull_request mutants-diff job with full checkout '
               f'and cargo-mutants pinned at {pin}')
    findings.append(violation(repository, rule, '.github/workflows', message))
    return findings
