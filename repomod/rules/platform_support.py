from __future__ import annotations

import re
import tomllib
from collections import defaultdict
from collections.abc import Iterable
from dataclasses import dataclass
from pathlib import Path, PurePosixPath

from repomod import paths
from repomod.git import GitError, run_git
from repomod.run_cache import cached
from repomod.types import Finding, RepoId, Repository, Rule, TagPredicate, operational, violation

RULE = "platform-support"
_POLICY = "fleet/policy/platforms.toml"
_MAX_BYTES = 1 << 20
_EXFAT_FORBIDDEN = re.compile(r'[\x00-\x1f"*:<>?\\|]')

_ARCH = (
    r"x86_64|amd64|aarch64|arm64e?|i[3-6]86|x86|armv[4-8]\w*|armebv7\w*|arm|thumbv\w+|riscv(?:32|64)\w*"
    r"|powerpc\w*|ppc64\w*|ppc|s390x|mips\w*|loongarch64|sparc\w*|wasm32|wasm64|bpfel|bpfeb|bpf|hexagon|avr|msp430|nvptx64"
)
_OS = (
    r"linux|darwin\d*(?:\.\d+)*|macosx?\d*(?:\.\d+)*|windows|win32|mingw32|cygwin|freebsd\d*|netbsd|openbsd|dragonfly"
    r"|illumos|solaris|android\w*|ios\w*|tvos\w*|watchos\w*|visionos\w*|wasi\w*|emscripten|fuchsia|haiku|uefi|none|unknown"
)
_TRIPLE = re.compile(
    rf"(?<![\w./-])(?P<arch>{_ARCH})-(?:(?P<vendor>unknown|pc|apple|w64|uwp|none|nvidia)-)?(?P<os>{_OS})"
    rf"(?:-(?P<abi>gnu\w*|musl\w*|msvc|eabi\w*|android\w*|sim|macabi|elf|uclibc\w*))?(?![\w-])"
)
_PAIR = re.compile(
    r"(?<![\w./-])(?P<pair>(?:linux|windows|darwin|freebsd)/(?:amd64|arm64|arm|386|ppc64le|s390x|riscv64|mips64le)"
    r"(?:/v\d)?)(?![\w/-])"
)
_RUNNER_LINE = re.compile(r"(?:^|[\s{,\[])(?:runs-on|os|runner|platform)\s*:|^\s*-\s")
_RUNNER_TOKEN = re.compile(r"[A-Za-z0-9][\w.-]*")

_RUST_CFG = re.compile(r"\bcfg(?:_attr)?!?\s*\(|\[target\.'cfg\(|\[target\.\"cfg\(")
_RUST_KEY = re.compile(r'\btarget_(os|arch|env|family|pointer_width|endian|vendor)\s*=\s*"([^"]+)"')
_RUST_WINDOWS = re.compile(r"(?<![\w\"-])windows(?![\w\"-])")
_RUST_ALLOWED = {
    "os": {"linux", "macos", "none", "unknown", "wasi"},
    "arch": {"x86_64", "aarch64", "wasm32", "bpf"},
    "env": {"musl", "", "p1", "p2"},
    "family": {"unix", "wasm"},
    "pointer_width": {"64"},
    "endian": {"little"},
    "vendor": {"apple", "unknown", "pc"},
}
_PYTHON_PLATFORM = re.compile(
    r"\bsys\.platform\b[^#\n]*[\"'](?P<value>win32|cygwin|msys|freebsd\w*|openbsd\w*|netbsd\w*|aix|emscripten|wasi|ios|android)[\"']"
    r"|\bos\.name\s*[=!]=\s*[\"']nt[\"']|\bplatform\.system\(\)[^#\n]*[\"'](?:Windows|FreeBSD|OpenBSD|NetBSD|Java)[\"']"
)
_PYTHON_MARKER = re.compile(
    r"\b(?:sys_platform|platform_system|os_name)\s*[=!]=\s*[\\]?[\"'](?:win32|Windows|nt|cygwin|freebsd\w*|FreeBSD|emscripten)[\\]?[\"']"
)
_NODE_PLATFORM = re.compile(
    r"\b(?:process\.platform|os\.platform\(\))\s*[!=]==?\s*[\"'`](?:win32|freebsd|openbsd|netbsd|sunos|aix|android|cygwin|haiku)[\"'`]"
)
_ZIG_OS = re.compile(
    r"\bos\.tag\s*[!=]=\s*\.(?P<value>windows|freebsd|netbsd|openbsd|dragonfly|haiku|solaris|illumos|ios|tvos|watchos|visionos|wasi|uefi|plan9|emscripten)\b"
    r"|^\s*\.(?P<arm>windows|freebsd|netbsd|openbsd|dragonfly|haiku|solaris|illumos|ios|tvos|watchos|visionos|uefi|plan9)\b[^=\n]*=>"
)
_SWIFT_OS = re.compile(
    r"#(?:else)?if\b[^\n]*\bos\((?P<value>iOS|tvOS|watchOS|visionOS|Windows|Android|FreeBSD|OpenBSD|WASI)\)"
)
_C_MACRO = re.compile(
    r"^\s*#\s*(?:if|ifdef|ifndef|elif)\b[^\n]*\b(?:_WIN32|_WIN64|_MSC_VER|__MINGW32__|__MINGW64__|__CYGWIN__|__FreeBSD__|__OpenBSD__"
    r"|__NetBSD__|__DragonFly__|__ANDROID__|__sun|_AIX|__i386__|_M_IX86|__arm__|_M_ARM|__powerpc__|__s390x__|__riscv)\b"
)
_GO_BUILD = re.compile(
    r"^//go:build\b[^\n]*\b(?:windows|freebsd|openbsd|netbsd|dragonfly|solaris|illumos|aix|plan9|android|ios|js|wasip1"
    r"|386|arm|ppc64|s390x|riscv64|mips\w*)\b"
)
_PLATFORM_FILE = re.compile(
    r"(?:^|[_./-])(?P<os>windows|win32|win64|freebsd|openbsd|netbsd|android|ios)(?:[_.-][^/]*)?"
    r"\.(?:rs|go|py|ts|tsx|js|mjs|c|h|cc|cpp|zig|swift)$"
)
# "windows" is also an English word (time windows, tmux windows, decoding windows), so a file name holding it is
# platform evidence only under Go's GOOS file-name constraint or beside a sibling that splits the same name by platform.
_GO_WINDOWS_FILE = re.compile(r"_windows(?:_\w+)?\.go$")
_SIBLING_OS = ("unix", "linux", "macos", "darwin", "posix", "apple")

_SOURCE_SUFFIXES = {
    ".rs": "rust", ".py": "python", ".pyi": "python", ".ts": "node", ".tsx": "node", ".js": "node", ".mjs": "node",
    ".cjs": "node", ".zig": "zig", ".swift": "swift", ".go": "go", ".c": "c", ".h": "c", ".cc": "c", ".cpp": "c",
    ".hpp": "c", ".m": "c", ".mm": "c",
}


@dataclass(frozen=True, slots=True)
class HostTarget:
    arch: frozenset[str]
    os: frozenset[str]
    abi: frozenset[str]


@dataclass(frozen=True, slots=True)
class RepositoryExemption:
    repository: RepoId
    reason: str
    paths: tuple[str, ...]

    def covers(self, path: str) -> bool:
        return not self.paths or _matches(self.paths, path)

    def scope(self) -> str:
        return f"under {', '.join(self.paths)}" if self.paths else "in the whole repository"


@dataclass(frozen=True, slots=True)
class FleetExemption:
    reason: str
    paths: tuple[str, ...]

    def covers(self, path: str) -> bool:
        return _matches(self.paths, path)

    def scope(self) -> str:
        return "under fleet-wide paths"


@dataclass(frozen=True, slots=True)
class Policy:
    hosts: tuple[HostTarget, ...]
    compile_only_arch: frozenset[str]
    platform_pairs: frozenset[str]
    excluded_runners: re.Pattern[str]
    skip_components: frozenset[str]
    skip_suffixes: tuple[str, ...]
    exempt: tuple[RepositoryExemption, ...]
    fleet_exempt: tuple[FleetExemption, ...]


def _matches(patterns: tuple[str, ...], path: str) -> bool:
    target = PurePosixPath(path)
    return any(target.full_match(pattern) for pattern in patterns)


def _strings(value: object, label: str) -> tuple[str, ...]:
    if not isinstance(value, list):
        raise ValueError(f"{_POLICY}: {label} must be a list of strings")
    items: list[str] = []
    for item in value:
        if not isinstance(item, str):
            raise ValueError(f"{_POLICY}: {label} must be a list of strings")
        items.append(item)
    return tuple(items)


def _tables(value: object, label: str) -> list[dict[str, object]]:
    if value is None:
        return []
    if not isinstance(value, list):
        raise ValueError(f"{_POLICY}: {label} must be an array of tables")
    tables: list[dict[str, object]] = []
    for item in value:
        if not isinstance(item, dict):
            raise ValueError(f"{_POLICY}: {label} must be an array of tables")
        tables.append({str(key): entry for key, entry in item.items()})
    return tables


def _exemption_fields(entry: dict[str, object], label: str, allowed: set[str]) -> tuple[str, tuple[str, ...] | None]:
    unknown = set(entry) - allowed
    if unknown:
        raise ValueError(f"{_POLICY}: {label} has unknown keys: {', '.join(sorted(unknown))}")
    reason = entry.get("reason")
    if not isinstance(reason, str) or not reason.strip():
        raise ValueError(f"{_POLICY}: {label} needs a non-empty reason")
    if "paths" not in entry:
        return reason.strip(), None
    paths = _strings(entry["paths"], f"{label}.paths")
    if not paths:
        raise ValueError(f"{_POLICY}: {label}.paths must name at least one glob")
    for pattern in paths:
        if not pattern or pattern.startswith("/"):
            raise ValueError(f"{_POLICY}: {label}.paths entry {pattern!r} must be a relative path glob")
    return reason.strip(), paths


def _read_exemptions(data: dict[str, object]) -> tuple[tuple[RepositoryExemption, ...], tuple[FleetExemption, ...]]:
    repositories: list[RepositoryExemption] = []
    for index, entry in enumerate(_tables(data.get("exempt"), "[[exempt]]")):
        label = f"exempt[{index}]"
        reason, paths = _exemption_fields(entry, label, {"repository", "reason", "paths"})
        name = entry.get("repository")
        parts = name.split("/") if isinstance(name, str) else []
        if len(parts) != 2 or not all(parts):
            raise ValueError(f"{_POLICY}: {label}.repository must be an OWNER/REPO catalog key")
        repositories.append(RepositoryExemption(RepoId(parts[0], parts[1]), reason, paths or ()))
    fleet: list[FleetExemption] = []
    for index, entry in enumerate(_tables(data.get("fleet_exempt"), "[[fleet_exempt]]")):
        label = f"fleet_exempt[{index}]"
        reason, paths = _exemption_fields(entry, label, {"reason", "paths"})
        if paths is None:
            raise ValueError(f"{_POLICY}: {label}.paths must name at least one glob")
        fleet.append(FleetExemption(reason, paths))
    return tuple(repositories), tuple(fleet)


def _read_policy(path: Path) -> Policy:
    try:
        data = tomllib.loads(path.read_text(encoding="utf-8"))
    except (OSError, UnicodeDecodeError, tomllib.TOMLDecodeError) as error:
        raise ValueError(f"{_POLICY}: {error}") from error
    if data.get("version") != 1:
        raise ValueError(f"{_POLICY}: version must be 1")
    hosts = data.get("host")
    if not isinstance(hosts, list) or not hosts:
        raise ValueError(f"{_POLICY}: [[host]] entries are required")
    runners = data.get("excluded_runners")
    if not isinstance(runners, str):
        raise ValueError(f"{_POLICY}: excluded_runners must be a regular expression")
    exempt, fleet_exempt = _read_exemptions(data)
    return Policy(
        tuple(
            HostTarget(
                frozenset(_strings(host.get("arch"), "host.arch")),
                frozenset(_strings(host.get("os"), "host.os")),
                frozenset(_strings(host.get("abi"), "host.abi")),
            )
            for host in hosts
        ),
        frozenset(_strings(data.get("compile_only_arch"), "compile_only_arch")),
        frozenset(_strings(data.get("platform_pairs"), "platform_pairs")),
        re.compile(runners),
        frozenset(_strings(data.get("skip_components"), "skip_components")),
        _strings(data.get("skip_suffixes"), "skip_suffixes"),
        exempt,
        fleet_exempt,
    )


def _load_policy() -> Policy:
    target = paths.ROOT / _POLICY
    return cached(("platform-support-policy", target), lambda: _read_policy(target))


def _os_family(value: str) -> str:
    return re.sub(r"[\d.]+$", "", value)


def triple_supported(policy: Policy, match: re.Match[str]) -> bool | None:
    """Whether a target spelling names a supported or compile-only target; None when it is too vague to judge."""
    arch, os_name, abi = match.group("arch"), _os_family(match.group("os")), match.group("abi") or ""
    if arch in policy.compile_only_arch:
        return True
    if os_name in {"unknown", "none"} and match.group("vendor") is None:
        return None
    if os_name == "linux" and not abi:
        return None
    return any(
        arch in host.arch and os_name in host.os and (not host.abi or any(abi.startswith(item) for item in host.abi))
        for host in policy.hosts
    )


def _rust_cfg_excluded(line: str) -> list[str]:
    if not _RUST_CFG.search(line):
        return []
    found = [
        f'target_{key} = "{value}"'
        for key, value in _RUST_KEY.findall(line)
        if value not in _RUST_ALLOWED[key]
    ]
    stripped = _RUST_KEY.sub("", line)
    if _RUST_WINDOWS.search(stripped):
        found.append("windows")
    return found


def _source_hits(kind: str, line: str) -> list[str]:
    if kind == "rust":
        return _rust_cfg_excluded(line)
    pattern = {
        "python": _PYTHON_PLATFORM,
        "node": _NODE_PLATFORM,
        "zig": _ZIG_OS,
        "swift": _SWIFT_OS,
        "c": _C_MACRO,
        "go": _GO_BUILD,
    }[kind]
    match = pattern.search(line)
    return [match.group(0).strip()] if match else []


def _is_text(data: bytes) -> bool:
    return b"\0" not in data[:8192]


def _vendored(policy: Policy, path: str) -> bool:
    return any(part in policy.skip_components for part in PurePosixPath(path).parts[:-1])


def _scanned(policy: Policy, path: str) -> bool:
    return not _vendored(policy, path) and not path.endswith(policy.skip_suffixes)


def _warn(repository: Repository, path: str, message: str, code: str, line: int | None = None) -> Finding:
    return violation(repository, RULE, path, message, severity="warning", line=line, code=code)


def _tracked(root: Path) -> list[tuple[str, str]]:
    result = run_git(["ls-files", "-s", "-z"], cwd=root, check=False)
    if result.returncode != 0:
        raise GitError(result.stderr.strip() or "git ls-files failed")
    entries = []
    for record in result.stdout.split("\0"):
        if not record:
            continue
        meta, _, path = record.partition("\t")
        entries.append((meta.split(" ", 1)[0], path))
    return entries


def _tree_findings(repository: Repository, entries: list[tuple[str, str]]) -> Iterable[Finding]:
    by_fold: dict[str, list[str]] = defaultdict(list)
    for mode, path in entries:
        by_fold[path.casefold()].append(path)
        if mode == "120000":
            yield _warn(repository, path, "committed symlink; exfat checkouts cannot hold it", "tree")
        for part in PurePosixPath(path).parts:
            if _EXFAT_FORBIDDEN.search(part) or len(part.encode()) > 255:
                yield _warn(repository, path, f"path component {part!r} is invalid on exfat", "tree")
                break
    for group in by_fold.values():
        if len(group) > 1:
            first, *rest = sorted(group)
            for path in rest:
                message = f"differs from {first!r} only by case; apfs and exfat see one file"
                yield _warn(repository, path, message, "tree")


def _resolution_findings(root: Path, repository: Repository, paths_: set[str]) -> Iterable[Finding]:
    for lock in sorted(path for path in paths_ if PurePosixPath(path).name == "uv.lock"):
        parent = PurePosixPath(lock).parent
        project = str(parent / "pyproject.toml") if str(parent) != "." else "pyproject.toml"
        try:
            data = tomllib.loads((root / project).read_text(encoding="utf-8"))
        except FileNotFoundError:
            continue
        except (OSError, UnicodeDecodeError, tomllib.TOMLDecodeError) as error:
            yield operational(repository, RULE, project, f"cannot read {project}: {error}")
            continue
        uv = data.get("tool", {}).get("uv", {})
        if not isinstance(uv, dict) or "environments" not in uv:
            message = "uv resolves for every platform; set [tool.uv] environments to Linux and macOS"
            yield _warn(repository, project, message, "resolution")
    for lock in sorted(path for path in paths_ if PurePosixPath(path).name == "pnpm-lock.yaml"):
        parent = PurePosixPath(lock).parent
        names = ("pnpm-workspace.yaml", "package.json", ".npmrc")
        configs = [str(parent / name) if str(parent) != "." else name for name in names]
        text = ""
        for config in configs:
            try:
                text += (root / config).read_text(encoding="utf-8")
            except FileNotFoundError:
                continue
            except (OSError, UnicodeDecodeError) as error:
                yield operational(repository, RULE, config, f"cannot read {config}: {error}")
        if "supportedArchitectures" not in text and "supported-architectures" not in text:
            message = "pnpm installs packages for every platform; set supportedArchitectures"
            yield _warn(repository, configs[0], message, "resolution")


def _platform_file(path: str, tracked: frozenset[str]) -> bool:
    target = PurePosixPath(path)
    match = _PLATFORM_FILE.search(target.name)
    if match is None:
        return False
    if match.group("os") != "windows" or _GO_WINDOWS_FILE.search(target.name):
        return True
    start, end = match.span("os")
    siblings = (str(target.parent / f"{target.name[:start]}{word}{target.name[end:]}") for word in _SIBLING_OS)
    return any(sibling in tracked for sibling in siblings)


def _file_findings(
    policy: Policy, repository: Repository, path: str, text: str, tracked: frozenset[str]
) -> Iterable[Finding]:
    name = PurePosixPath(path).name
    suffix = PurePosixPath(path).suffix
    workflow = path.startswith(".github/workflows/") and suffix in {".yml", ".yaml"}
    kind = _SOURCE_SUFFIXES.get(suffix)
    if kind is not None and _platform_file(path, tracked):
        yield violation(repository, RULE, path, "file exists for an excluded platform", severity="warning", code="code")
    manifest = name in {"Cargo.toml", "pyproject.toml", "package.json"} or name.startswith("requirements")
    for number, line in enumerate(text.splitlines(), start=1):
        for match in _TRIPLE.finditer(line):
            if triple_supported(policy, match) is False:
                yield violation(
                    repository, RULE, path, f"names excluded target {match.group(0)!r}", severity="warning",
                    line=number, column=match.start() + 1, code="target",
                )
        for match in _PAIR.finditer(line):
            if match.group("pair") not in policy.platform_pairs:
                yield violation(
                    repository, RULE, path, f"names excluded platform {match.group('pair')!r}", severity="warning",
                    line=number, column=match.start() + 1, code="target",
                )
        if workflow and _RUNNER_LINE.search(line.partition("#")[0]):
            for token in _RUNNER_TOKEN.finditer(line.partition("#")[0]):
                if policy.excluded_runners.fullmatch(token.group(0)):
                    yield violation(
                        repository, RULE, path, f"runs on excluded runner {token.group(0)!r}", severity="warning",
                        line=number, column=token.start() + 1, code="runner",
                    )
        if name == "Cargo.toml" or path.endswith(".cargo/config.toml"):
            hits = _rust_cfg_excluded(line)
        elif manifest:
            hits = [m.group(0) for m in _PYTHON_MARKER.finditer(line)]
        elif kind is not None:
            hits = _source_hits(kind, line)
        else:
            hits = []
        for hit in hits:
            yield violation(
                repository, RULE, path, f"conditional for an excluded platform: {hit}", severity="warning",
                line=number, code="dependency" if manifest else "code",
            )


def _exemption_findings(policy: Policy, repository: Repository, findings: list[Finding]) -> list[Finding]:
    name = str(repository.id).casefold()
    own = [item for item in policy.exempt if str(item.repository).casefold() == name]
    exemptions: list[RepositoryExemption | FleetExemption] = [*own, *policy.fleet_exempt]
    counts = [0] * len(exemptions)
    kept: list[Finding] = []
    for finding in findings:
        path = finding.file
        index = None
        if finding.kind == "violation" and path is not None:
            index = next((position for position, exemption in enumerate(exemptions) if exemption.covers(path)), None)
        if index is None:
            kept.append(finding)
        else:
            counts[index] += 1
    for exemption, count in zip(exemptions, counts, strict=True):
        if count:
            noun = "finding" if count == 1 else "findings"
            message = f"{count} {noun} exempted {exemption.scope()}: {exemption.reason}"
            kept.append(violation(repository, RULE, _POLICY, message, severity="info"))
        elif isinstance(exemption, RepositoryExemption):
            message = f"stale exemption {exemption.scope()}: it exempts no finding; remove it ({exemption.reason})"
            kept.append(violation(repository, RULE, _POLICY, message, severity="warning"))
    return kept


def check(root: Path, repository: Repository) -> list[Finding]:
    try:
        policy = _load_policy()
    except ValueError as error:
        return [operational(repository, RULE, _POLICY, str(error))]
    if "fork" in repository.tags and "fork-diverged" not in repository.tags:
        return _exemption_findings(policy, repository, [])
    try:
        entries = _tracked(root)
    except GitError as error:
        return [operational(repository, RULE, None, str(error))]
    findings = list(_tree_findings(repository, entries))
    tracked = frozenset(path for mode, path in entries if mode != "120000")
    findings.extend(_resolution_findings(root, repository, {path for path in tracked if not _vendored(policy, path)}))
    for path in sorted(tracked):
        if not _scanned(policy, path):
            continue
        target = root / path
        try:
            if not target.is_file() or target.stat().st_size > _MAX_BYTES:
                continue
            data = target.read_bytes()
        except OSError as error:
            findings.append(operational(repository, RULE, path, f"cannot read {path}: {error}"))
            continue
        if not _is_text(data):
            continue
        findings.extend(_file_findings(policy, repository, path, data.decode("utf-8", errors="replace"), tracked))
    return _exemption_findings(policy, repository, findings)


def platform_rules() -> tuple[Rule, ...]:
    return (
        Rule(
            RULE,
            "software targets only the supported platforms in fleet/policy/platforms.toml",
            TagPredicate(),
            check,
            None,
            None,
            (),
        ),
    )
