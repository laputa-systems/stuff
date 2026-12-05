from __future__ import annotations

import re
from dataclasses import dataclass
from pathlib import Path, PurePosixPath

from repomod import alpine_repository
from repomod.alpine_repository import AlpineRepository
from repomod.rules.musl_toolchain import (
    _FROM,
    _RUN,
    _apk_commands,
    _ApkCommand,
    _arg_values,
    _expand,
    _logical_lines,
    _LogicalLine,
    _shell_tokens,
    _split_image,
)
from repomod.types import Finding, FixPlan, Repository, Rule, TagPredicate, operational, violation

_RULE_ID = "alpine-apk-repository"
_KEY_INSTALLERS = frozenset({"ADD", "COPY"})
_ALPINE_TAG = re.compile(r"([0-9]+\.[0-9]+)(?:\.[0-9]+)?$")


@dataclass(slots=True)
class _Stage:
    start: _LogicalLine
    parent: _Stage | None
    image: str
    key: _LogicalLine | None = None
    stale_key: _LogicalLine | None = None
    needs_key: bool = False

    def installs_key(self) -> bool:
        stage: _Stage | None = self
        while stage is not None:
            if stage.key is not None or (stage is not self and stage.needs_key):
                return True
            stage = stage.parent
        return False

    def other_branch(self, branch: str) -> str | None:
        """The base image when it names an Alpine release outside `branch`, which the repository cannot serve."""
        stage = self
        while stage.parent is not None:
            stage = stage.parent
        repo, tag, _ = _split_image(stage.image)
        if repo.rsplit("/", 1)[-1].casefold() != "alpine" or tag is None:
            return None
        match = _ALPINE_TAG.match(tag)
        if match is None or f"v{match.group(1)}" == branch:
            return None
        return stage.image


@dataclass(slots=True)
class _Analysis:
    findings: list[Finding]
    edits: list[tuple[int, int, str]]


def key_instruction(alpine: AlpineRepository) -> str:
    return f"ADD --checksum=sha256:{alpine.key_sha256} {alpine.key_url} {alpine.key_destination}"


def _is_dockerfile(relative: str) -> bool:
    name = PurePosixPath(relative).name
    return name in {"Dockerfile", "Containerfile"} or name.startswith("Dockerfile.") or name.endswith(".Dockerfile")


def _insertion_point(run_text: str, command: _ApkCommand, line: _LogicalLine, offset: int) -> int | None:
    first = min(package.start for package in command.packages)
    previous = max(
        (token for token in _shell_tokens(run_text) if token.end <= first and not token.separator),
        key=lambda token: token.end,
        default=None,
    )
    if previous is None:
        return None
    span = line.span(offset + previous.start, offset + previous.end)
    return None if span is None else span[1]


def _analyze_dockerfile(repository: Repository, alpine: AlpineRepository, relative: str, source: str) -> _Analysis:
    lines = _logical_lines(source)
    arguments = _arg_values(lines)
    instruction = key_instruction(alpine)
    findings: list[Finding] = []
    edits: list[tuple[int, int, str]] = []
    stages: list[_Stage] = []
    named: dict[str, _Stage] = {}
    for line in lines:
        from_match = _FROM.fullmatch(line.text)
        if from_match is not None:
            image = _expand(from_match.group("image"), arguments)
            stages.append(_Stage(line, named.get(image.casefold()), image))
            if alias := from_match.group("alias"):
                named[alias.casefold()] = stages[-1]
            continue
        if not stages:
            continue
        stage = stages[-1]
        words = line.text.split()
        if words and words[0].upper() in _KEY_INSTALLERS and words[-1] == alpine.key_destination:
            if " ".join(words) == instruction:
                stage.key = line
            else:
                stage.stale_key = line
            continue
        run_match = _RUN.match(line.text)
        if run_match is None:
            continue
        run_text = line.text[run_match.end() :]
        for command in _apk_commands(run_text):
            pinned = [package for package in command.packages if "=" in _expand(package.raw, arguments)]
            if not pinned or any(argument.startswith("--repositories-file") for argument in command.arguments):
                continue
            if (base := stage.other_branch(alpine.manifest.branch)) is not None:
                findings.append(
                    violation(
                        repository,
                        _RULE_ID,
                        relative,
                        f"apk add pins {_expand(pinned[0].raw, arguments)} on {base}; the stuff Alpine repository "
                        f"serves only {alpine.manifest.branch}, so move the base to {alpine.manifest.branch} first",
                        line=line.line,
                    )
                )
                continue
            if not stage.installs_key():
                stage.needs_key = True
            present = {_expand(url, arguments) for url in command.repositories}
            missing = [url for url in alpine.repository_urls if url not in present]
            if not missing:
                continue
            flags = " ".join(f"--repository={url}" for url in missing)
            insertion = _insertion_point(run_text, command, line, run_match.end())
            example = _expand(pinned[0].raw, arguments)
            findings.append(
                violation(
                    repository,
                    _RULE_ID,
                    relative,
                    f"apk add pins {example} without the stuff Alpine repository; add {flags}",
                    fixable=insertion is not None,
                    line=line.line,
                )
            )
            if insertion is not None:
                edits.append((insertion, insertion, f" {flags}"))
    for stage in stages:
        if not stage.needs_key:
            continue
        findings.append(
            violation(
                repository,
                _RULE_ID,
                relative,
                f"stage installs pinned apk packages without the stuff Alpine key; add `{instruction}`",
                fixable=True,
                line=stage.start.line,
            )
        )
        if stage.stale_key is not None:
            edits.append((stage.stale_key.offsets[0], stage.stale_key.offsets[-1] + 1, instruction))
        else:
            end = stage.start.offsets[-1] + 1
            edits.append((end, end, f"\n{instruction}"))
    return _Analysis(findings, edits)


def _shell_findings(repository: Repository, alpine: AlpineRepository, relative: str, source: str) -> list[Finding]:
    pinned_lines = {line for line, _, _ in alpine_repository.pins_in_text(source)}
    findings: list[Finding] = []
    for number, line in alpine_repository.logical_lines(source):
        if number in pinned_lines and not all(url in line for url in alpine.repository_urls):
            findings.append(
                violation(
                    repository,
                    _RULE_ID,
                    relative,
                    "pinned apk add must install from the stuff Alpine repository: pass "
                    + " ".join(f"--repository={url}" for url in alpine.repository_urls)
                    + f" and install the stuff key at {alpine.key_destination} (sha256 {alpine.key_sha256})",
                    line=number,
                )
            )
    return findings


def _sources(root: Path) -> list[tuple[str, str]]:
    sources: list[tuple[str, str]] = []
    for relative in alpine_repository.pin_files(root):
        path = root / relative
        if path.is_symlink() or not path.is_file():
            continue
        try:
            text = path.read_text(encoding="utf-8")
        except (OSError, UnicodeError):
            continue
        if "apk" in text:
            sources.append((relative, text))
    return sources


def _findings(root: Path, repository: Repository) -> list[Finding]:
    if "fork" in repository.tags:
        return []
    try:
        alpine = alpine_repository.current()
    except ValueError as error:
        return [operational(repository, _RULE_ID, "mirror/alpine.toml", str(error))]
    findings: list[Finding] = []
    for relative, source in _sources(root):
        for line, _, pin in alpine_repository.pins_in_text(source):
            if pin is None:
                continue
            missing = alpine.missing_arches(pin)
            if missing:
                findings.append(
                    violation(
                        repository,
                        _RULE_ID,
                        relative,
                        f"apk pin {pin} is not in the stuff Alpine repository for {' and '.join(missing)}; "
                        "add it with `repomod deps apks --write` in stuff and publish the mirror, "
                        "or repin it if Alpine no longer serves it",
                        line=line,
                    )
                )
        if _is_dockerfile(relative):
            findings.extend(_analyze_dockerfile(repository, alpine, relative, source).findings)
        else:
            findings.extend(_shell_findings(repository, alpine, relative, source))
    return findings


def _fix(root: Path, repository: Repository) -> FixPlan:
    if "fork" in repository.tags:
        return {}
    alpine = alpine_repository.current()
    plan: FixPlan = {}
    for relative, source in _sources(root):
        if not _is_dockerfile(relative):
            continue
        edits = _analyze_dockerfile(repository, alpine, relative, source).edits
        fixed = source
        for start, end, text in sorted(edits, key=lambda edit: edit[0], reverse=True):
            fixed = fixed[:start] + text + fixed[end:]
        if fixed != source:
            plan[relative] = fixed
    return plan


def alpine_repository_rules() -> tuple[Rule, ...]:
    return (
        Rule(
            _RULE_ID,
            "Install pinned Alpine packages from the signed stuff Alpine repository",
            TagPredicate(),
            _findings,
            _fix,
            "build(apk): install pinned Alpine packages from the stuff repository",
            (
                "Dockerfile",
                "*/Dockerfile",
                "Dockerfile.*",
                "*/Dockerfile.*",
                "*.Dockerfile",
                "Containerfile",
                "*/Containerfile",
            ),
        ),
    )
