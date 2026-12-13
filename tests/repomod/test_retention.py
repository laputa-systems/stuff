from __future__ import annotations

from pathlib import Path

import pytest
from action_lock_fakes import write_action_lock

from repomod.rules import actions, retention
from repomod.rules.actions import Pin
from repomod.types import RepoId, Repository


@pytest.fixture
def project(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> tuple[Path, Repository]:
    monkeypatch.setattr(actions, "load_pins", lambda: {
        "actions/checkout": Pin("v4", "v4.0.0", "a" * 40),
        "taiki-e/install-action": Pin("v2", "v2.0.0", "b" * 40),
        "astral-sh/setup-uv": Pin("v6", "v6.0.0", "b" * 40),
    })
    repo = Repository(RepoId('laputa-systems', 'srv'), ('tool', 'rust'))
    policy = {
        'mutation-lane': {'repositories': [str(repo.id)]},
        'coverage-target': {'repositories': [str(repo.id)]},
        'strict-profile': {str(repo.id): {'settings': ['rust.unsafe_code=forbid']}},
    }
    monkeypatch.setattr(retention, '_policy', lambda: policy)
    (tmp_path / 'Makefile').write_text('mutants-diff:\n\ttrue\ncoverage:\n\ttrue\n')
    (tmp_path / 'Cargo.toml').write_text('[lints.rust]\nunsafe_code = "forbid"\n')
    (tmp_path / 'TODO-DESLOP.md').write_text('tests complete\n')
    workflows = tmp_path / '.github/workflows'
    workflows.mkdir(parents=True)
    (workflows / 'ci.yml').write_text(
        'on: pull_request\njobs:\n  mutants:\n    runs-on: ubuntu-latest\n    steps:\n'
        '      - uses: actions/checkout@' + 'a' * 40 + '\n'
        '        with:\n          fetch-depth: 0\n'
        '      - uses: taiki-e/install-action@' + 'b' * 40 + '\n'
        '        with:\n          tool: cargo-mutants@27.1.0\n'
        '      - run: make mutants-diff BASE="origin/$BASE_REF"\n'
    )
    return tmp_path, repo


@pytest.mark.parametrize("python_job", [False, True])
@pytest.mark.parametrize(
    ("form", "accepted"), [("locked", True), ("drift", False), ("missing", False), ("inline", True)],
)
def test_retention_checks_mutation_workflow_action_approval(
    project: tuple[Path, Repository], form: str, accepted: bool, python_job: bool,
) -> None:
    root, repo = project
    relative = ".github/workflows/ci.yml"
    workflow = root / relative
    source = workflow.read_text(encoding="utf-8")
    if python_job:
        repo = Repository(repo.id, ("python",))
        (root / "pyproject.toml").write_text('[dependency-groups]\ndev = ["mutmut==3.8.1"]\n')
        (root / "uv.lock").write_text('[[package]]\nname = "mutmut"\nversion = "3.8.1"\n')
        source = source.replace("taiki-e/install-action", "astral-sh/setup-uv").replace(
            "tool: cargo-mutants@27.1.0", "version: 0.13.7",
        )

    names = ("actions/checkout", ("astral-sh/setup-uv" if python_job else "taiki-e/install-action"))
    entries = {}
    if form != "inline":
        for name in names:
            pin = actions.load_pins()[name]
            source = source.replace(f"{name}@{pin.sha}", f"{name}@{pin.version}")
            if name == "actions/checkout" and form == "missing":
                continue
            commit = "c" * 40 if name == "actions/checkout" and form == "drift" else pin.sha
            entries[f"{name}@{pin.version}"] = commit
        write_action_lock(root, {relative: entries})
    workflow.write_text(source, encoding="utf-8")

    findings = retention._check(root, repo, "mutation-lane")

    assert len(findings) == (0 if accepted else 1)


def test_removing_repository_files_does_not_remove_retention(project: tuple[Path, Repository]) -> None:
    root, repo = project
    for rule in ('mutation-lane', 'coverage-target', 'strict-profile'):
        assert retention._check(root, repo, rule) == []
    (root / 'TODO-DESLOP.md').unlink()
    for rule in ('mutation-lane', 'coverage-target', 'strict-profile'):
        assert retention._check(root, repo, rule) == []


@pytest.mark.parametrize(('change', 'rule', 'message'), [
    ('target', 'mutation-lane', 'missing mutants-diff target'),
    ('job', 'mutation-lane', 'missing supported pull_request mutants-diff job'),
    ('if', 'mutation-lane', 'missing supported pull_request mutants-diff job'),
    ('continue', 'mutation-lane', 'missing supported pull_request mutants-diff job'),
    ('setup-if', 'mutation-lane', 'missing supported pull_request mutants-diff job'),
    ('setup-late', 'mutation-lane', 'missing supported pull_request mutants-diff job'),
    ('coverage', 'coverage-target', 'missing coverage target'),
    ('strict', 'strict-profile', 'rust.unsafe_code=forbid'),
])
def test_removal_is_reported(
    project: tuple[Path, Repository], change: str, rule: str, message: str
) -> None:
    root, repo = project
    workflow = root / '.github/workflows/ci.yml'
    if change == 'target':
        (root / 'Makefile').write_text('.PHONY: mutants-diff coverage\ncoverage:\n\ttrue\n')
    elif change == 'job':
        workflow.write_text('on: pull_request\njobs: {}\n')
    elif change in {'if', 'continue'}:
        key = 'if: false' if change == 'if' else 'continue-on-error: true'
        workflow.write_text(workflow.read_text().replace(
            '      - run: make mutants-diff', f'      - {key}\n        run: make mutants-diff'
        ))
    elif change == 'setup-if':
        workflow.write_text(workflow.read_text().replace(
            '        with:\n          fetch-depth', '        if: false\n        with:\n          fetch-depth'
        ))
    elif change == 'setup-late':
        source = workflow.read_text()
        command = '      - run: make mutants-diff BASE="origin/$BASE_REF"\n'
        workflow.write_text(source.replace(command, '').replace('    steps:\n', '    steps:\n' + command))
    elif change == 'coverage':
        (root / 'Makefile').write_text('mutants-diff:\n\ttrue\n')
    else:
        (root / 'Cargo.toml').write_text('[lints.rust]\nunsafe_code = "warn"\n')
    findings = retention._check(root, repo, rule)
    assert any(message in finding.message for finding in findings), findings


@pytest.mark.parametrize(('makefile', 'message'), [
    (
        'ifeq ($(HOST_OS),Darwin)\nTARGET ?= aarch64-apple-darwin\n'
        'else ifeq ($(HOST_ARCH),aarch64)\nTARGET ?= aarch64-unknown-linux-musl\n'
        'else\nTARGET ?= x86_64-unknown-linux-musl\nendif\ncoverage:\n\ttrue\n',
        None,
    ),
    (
        'ifeq ($(HOST_OS),Darwin)\ncoverage:\n\ttrue\nendif\n',
        'cannot determine coverage target',
    ),
    (
        'coverage:\nifeq ($(HOST_OS),Darwin)\n\ttrue\nendif\n',
        'cannot determine coverage target',
    ),
])
def test_coverage_with_make_conditionals(
    project: tuple[Path, Repository], makefile: str, message: str | None
) -> None:
    root, repo = project
    (root / 'Makefile').write_text(makefile)
    findings = retention._check(root, repo, 'coverage-target')
    assert [finding.message for finding in findings] == ([] if message is None else [message])


def test_clippy_profile_requires_the_lints_in_cargo(project: tuple[Path, Repository]) -> None:
    root, repo = project
    manifest = root / 'Cargo.toml'
    settings = ['clippy.needless_pass_by_value=deny', 'clippy.redundant_clone=deny']
    manifest.write_text('[lints.clippy]\nneedless_pass_by_value = "deny"\nredundant_clone = "deny"\n')
    assert retention._strict(root, repo, settings) == []

    manifest.write_text('[lints.clippy]\nneedless_pass_by_value = "deny"\nredundant_clone = "warn"\n')
    findings = retention._strict(root, repo, settings)
    assert [finding.message for finding in findings] == ['missing strict setting clippy.redundant_clone=deny']


@pytest.mark.parametrize(('member_lints', 'expected'), [
    ('[lints]\nworkspace = true\n', []),
    ('[lints.rust]\nunsafe_code = { level = "forbid", priority = -1 }\n', []),
    ('[lints.rust]\nunsafe_code = "allow"\n', ['member/Cargo.toml']),
    ('[lints]\nworkspace = true\n[lints.rust]\nunsafe_code = "allow"\n', ['member/Cargo.toml']),
    ('', ['member/Cargo.toml']),
])
def test_workspace_strict_profile_checks_effective_member_lints(
    project: tuple[Path, Repository], member_lints: str, expected: list[str]
) -> None:
    root, repo = project
    (root / 'Cargo.toml').write_text(
        '[workspace]\nmembers = ["member"]\nexclude = ["excluded"]\n'
        '[workspace.lints.rust]\nunsafe_code = "forbid"\n'
    )
    member = root / 'member'
    member.mkdir()
    (member / 'Cargo.toml').write_text(
        '[package]\nname = "member"\nversion = "0.1.0"\n' + member_lints
    )
    excluded = root / 'excluded'
    excluded.mkdir()
    (excluded / 'Cargo.toml').write_text('[package]\nname = "excluded"\nversion = "0.1.0"\n')

    findings = retention._check(root, repo, 'strict-profile')
    assert [finding.file for finding in findings] == expected


def test_unlisted_repository_is_skipped(project: tuple[Path, Repository]) -> None:
    root, _ = project
    repo = Repository(RepoId('acme', 'other'), ('tool',))
    for rule in ('mutation-lane', 'coverage-target', 'strict-profile'):
        assert retention._check(root, repo, rule) == []


@pytest.mark.parametrize(('event', 'retained'), [('pull_request', True), ('push', False)])
def test_conditional_rust_mutation_job(
    project: tuple[Path, Repository], event: str, retained: bool,
) -> None:
    root, repo = project
    workflow = root / '.github/workflows/ci.yml'
    source = workflow.read_text().replace(
        '    runs-on:', f"    if: github.event_name == '{event}'\n    runs-on:",
    ).replace(
        '      - run: make mutants-diff BASE="origin/$BASE_REF"\n',
        '      - env:\n'
        '          TMPDIR: "${{ github.workspace }}/.work/tmp"\n'
        '        run: make mutants-diff BASE="$BASE_SHA" SHARD="$SHARD"\n',
    )
    workflow.write_text(source)
    findings = retention._check(root, repo, 'mutation-lane')
    if retained:
        assert findings == []
    else:
        assert len(findings) == 1
        assert 'missing supported pull_request mutants-diff job' in findings[0].message


@pytest.mark.parametrize(('change', 'message'), [
    ('backlog', None),
    ('lock', 'missing exact mutmut development pin'),
    ('manifest', 'missing exact mutmut development pin'),
    ('setup', 'full checkout and pinned setup-uv'),
    ('checkout', 'full checkout and pinned setup-uv'),
    ('command', 'full checkout and pinned setup-uv'),
    ('conditional skip', 'full checkout and pinned setup-uv'),
])
def test_python_mutation_retention(
    project: tuple[Path, Repository], change: str, message: str | None,
) -> None:
    root, registered = project
    repo = Repository(registered.id, ('python',))
    manifest = root / 'pyproject.toml'
    lock = root / 'uv.lock'
    manifest.write_text('[dependency-groups]\ndev = ["mutmut==3.8.1"]\n')
    lock.write_text('[[package]]\nname = "mutmut"\nversion = "3.8.1"\n')
    workflow = root / '.github/workflows/ci.yml'
    source = workflow.read_text().replace('taiki-e/install-action', 'astral-sh/setup-uv').replace(
        'tool: cargo-mutants@27.1.0', 'version: 0.13.7',
    ).replace(
        '    runs-on:', "    if: github.event_name == 'pull_request'\n    runs-on:",
    )
    workflow.write_text(source)
    assert retention._check(root, repo, 'mutation-lane') == []
    (root / 'TODO-DESLOP.md').unlink()
    if change == 'lock':
        lock.unlink()
    elif change == 'manifest':
        manifest.write_text(manifest.read_text().replace('==', '>='))
    elif change == 'setup':
        workflow.write_text(source.replace('version: 0.13.7', 'version: latest'))
    elif change == 'checkout':
        workflow.write_text(source.replace('fetch-depth: 0', 'fetch-depth: 1'))
    elif change == 'command':
        workflow.write_text(source.replace('make mutants-diff', 'make test'))
    elif change == 'conditional skip':
        workflow.write_text(source.replace("'pull_request'", "'push'"))
    findings = retention._check(root, repo, 'mutation-lane')
    if message is None:
        assert findings == []
    else:
        assert len(findings) == 1
        assert message in findings[0].message


@pytest.mark.parametrize(('bad', 'message'), [
    ('[unknown]\nrepositories = []\n', 'unknown or missing retention guarantee'),
    ('[mutation-lane]\nrepositories = ["missing/repo"]\n', 'outside the catalog'),
    ('[strict-profile."laputa-systems/srv"]\nsettings = ["unknown=error"]\n', 'unknown strict-profile setting'),
])
def test_invalid_policy_is_operational(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, bad: str, message: str
) -> None:
    from repomod import paths

    monkeypatch.setattr(paths, 'POLICY', tmp_path)
    sections = {
        'mutation-lane': '[mutation-lane]\nrepositories = []\n',
        'coverage-target': '[coverage-target]\nrepositories = []\n',
        'strict-profile': '[strict-profile]\n',
    }
    key = bad.split(']')[0].split('.')[0].lstrip('[')
    sections[key] = bad
    (tmp_path / 'retention.toml').write_text('version = 1\n' + ''.join(sections.values()))
    repo = Repository(RepoId('laputa-systems', 'srv'), ('tool',))
    findings = retention._check(tmp_path, repo, 'mutation-lane')
    assert len(findings) == 1
    assert findings[0].kind == 'operational'
    assert message in findings[0].message
