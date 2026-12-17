from __future__ import annotations

import glob
import os
from pathlib import Path
from typing import Any

from repomod.git import GitError, run_git
from repomod.io import read_toml, safe_relative
from repomod.run_cache import cached

_IGNORED_PACKAGES = {".git", ".work", "node_modules", "vendor", "dist", "build", ".venv", "zig-pkg"}
_IGNORED_SOURCE_PARTS = {
    ".git",
    ".venv",
    ".work",
    "__pycache__",
    "dist",
    "fixtures",
    "generated",
    "node_modules",
    "target",
    "tests",
    "third_party",
    "vendor",
    "zig-pkg",
}
_MANIFEST_SEARCH_DEPTH = 4


def _ignored_paths_uncached(root: Path) -> frozenset[str]:
    if not (root / ".git").exists():
        return frozenset[str]()
    try:
        result = run_git(
            ["ls-files", "-z", "--others", "--ignored", "--exclude-standard", "--directory"],
            cwd=root,
            check=False,
        )
    except GitError:
        return frozenset[str]()
    if result.returncode != 0:
        return frozenset[str]()
    return frozenset(value.rstrip("/") for value in result.stdout.split("\0") if value)


def _ignored(root: Path, path: Path) -> bool:
    """Whether git ignores `path`, such as upstream source a build fetched into an ignored `src/`."""
    ignored = cached(("ignored_paths", root), lambda: _ignored_paths_uncached(root))
    if not ignored:
        return False
    parts = path.relative_to(root).parts
    return any("/".join(parts[: index + 1]) in ignored for index in range(len(parts)))


def _manifest_paths_uncached(root: Path, name: str) -> list[Path]:
    found = []
    pending = [(root, 0)]
    while pending:
        directory, depth = pending.pop()
        try:
            entries = sorted(os.scandir(directory), key=lambda entry: entry.name.casefold())
        except OSError:
            continue
        for entry in entries:
            if _ignored(root, Path(entry.path)):
                continue
            if entry.name == name and (entry.is_file(follow_symlinks=False) or entry.is_symlink()):
                found.append(Path(entry.path))
            elif (
                depth < _MANIFEST_SEARCH_DEPTH
                and entry.name not in _IGNORED_SOURCE_PARTS
                and entry.is_dir(follow_symlinks=False)
            ):
                pending.append((Path(entry.path), depth + 1))
    return sorted(found, key=lambda path: path.relative_to(root).as_posix().casefold())


def _manifest_paths(root: Path, name: str) -> list[Path]:
    return cached(("manifest_paths", root, name), lambda: _manifest_paths_uncached(root, name))


def _manifest_bases(root: Path, name: str) -> tuple[str, ...]:
    bases = (
        path.parent.relative_to(root).as_posix()
        for path in _manifest_paths(root, name)
        if not path.is_symlink() and safe_relative(root, path) is not None
    )
    return tuple("" if base == "." else base for base in bases)


def _cargo_candidates(root: Path) -> list[Path]:
    return _manifest_paths(root, "Cargo.toml")


def _safe_manifest(root: Path, path: Path) -> bool:
    if any(part in {".git", ".work", "node_modules", "vendor", "dist", ".venv", "target"}
        for part in path.relative_to(root).parts
    ):
        return False
    return path.is_file() and safe_relative(root, path) is not None


def _rust_manifests_uncached(
    root: Path,
) -> tuple[list[tuple[Path, dict[str, Any], dict[str, Any], Path]], list[tuple[str, str]]]:
    candidates = _cargo_candidates(root)
    documents: dict[Path, dict[str, Any]] = {}
    problems: list[tuple[str, str]] = []
    for path in candidates:
        relative = path.relative_to(root).as_posix()
        if path.is_symlink():
            problems.append((relative, "Cargo manifest is a symlink and is not followed"))
            continue
        if not _safe_manifest(root, path):
            continue
        document, error = read_toml(path)
        if document is None:
            problems.append((relative, f"Cargo manifest is unreadable: {error}"))
            continue
        documents[path] = document
    workspaces = {
        path: document
        for path, document in documents.items()
        if isinstance(document.get("workspace"), dict)
    }
    for workspace_path, document in tuple(workspaces.items()):
        workspace = document["workspace"]
        members = workspace.get("members", [])
        if not isinstance(members, list):
            problems.append(
                (workspace_path.relative_to(root).as_posix(), "workspace.members must be an array")
            )
            continue
        for pattern in members:
            if not isinstance(pattern, str):
                problems.append(
                    (workspace_path.relative_to(root).as_posix(), "workspace.members contains a non-string path")
                )
                continue
            for member_name in glob.glob(str(workspace_path.parent / pattern / "Cargo.toml")):
                member = Path(member_name)
                if not _safe_manifest(root, member) or member in documents:
                    continue
                member_document, error = read_toml(member)
                if member_document is None:
                    problems.append(
                        (member.relative_to(root).as_posix(), f"Cargo manifest is unreadable: {error}")
                    )
                else:
                    documents[member] = member_document
    manifests = []
    for path, document in documents.items():
        parents = [
            workspace_path
            for workspace_path in workspaces
            if path == workspace_path or workspace_path.parent in path.parents
        ]
        workspace_path = max(parents, key=lambda item: len(item.parts)) if parents else path
        manifests.append((path, document, workspaces.get(workspace_path, document), workspace_path.parent))
    manifests.sort(key=lambda item: item[0].relative_to(root).as_posix().casefold())
    return manifests, sorted(problems)


def _rust_manifests(
    root: Path,
) -> tuple[list[tuple[Path, dict[str, Any], dict[str, Any], Path]], list[tuple[str, str]]]:
    return cached(("rust_manifests", root), lambda: _rust_manifests_uncached(root))


def _js_manifests_uncached(root: Path) -> list[Path]:
    return [
        path for path in _manifest_paths(root, "package.json")
        if not path.is_symlink()
        and not any(part in _IGNORED_PACKAGES for part in path.relative_to(root).parts)
        and safe_relative(root, path) is not None
    ]


def _js_manifests(root: Path) -> list[Path]:
    return cached(("js_manifests", root), lambda: _js_manifests_uncached(root))


_PYTHON_BUILD_PATTERNS = ("*.py", "build/*.py", "buildsys/*.py")
_PYTHON_MANAGED_PATTERNS = (
    "src/*.py",
    "src/*/*.py",
    "src/*/*/*.py",
    "python/*.py",
    "python/*/*.py",
    "scripts/*.py",
    "scripts/*/*.py",
    "tools/*.py",
    "tools/*/*.py",
    ".github/scripts/*.py",
    ".github/scripts/*/*.py",
    "packages/*/src/*.py",
    "packages/*/src/*/*.py",
)


def _declared_package_patterns(root: Path) -> tuple[str, ...]:
    path = root / "pyproject.toml"
    if not _regular_file(path):
        return ()
    document, _ = read_toml(path)
    project = document.get("project") if document is not None else None
    name = project.get("name") if isinstance(project, dict) else None
    if not isinstance(name, str) or not name:
        return ()
    tool = document.get("tool") if document is not None else None
    uv = tool.get("uv") if isinstance(tool, dict) else None
    backend = uv.get("build-backend") if isinstance(uv, dict) else None
    settings = backend if isinstance(backend, dict) else {}
    module_root = settings.get("module-root", "src")
    module = settings.get("module-name", name.replace("-", "_").replace(".", "_"))
    if not isinstance(module_root, str) or not isinstance(module, str) or not module:
        return ()
    base = "/".join(part for part in (module_root.strip("/"), module) if part)
    return (f"{glob.escape(base)}/*.py",)


def _python_source_present_uncached(root: Path, managed_roots: bool) -> bool:
    patterns = (
        _PYTHON_BUILD_PATTERNS
        + (_PYTHON_MANAGED_PATTERNS if managed_roots else ())
        + _declared_package_patterns(root)
    )
    for pattern in sorted(patterns):
        for candidate_name in glob.glob(str(root / pattern)):
            candidate = Path(candidate_name)
            if (
                not _safe_manifest(root, candidate)
                or any(part in _IGNORED_SOURCE_PARTS for part in candidate.relative_to(root).parts)
                or _ignored(root, candidate)
            ):
                continue
            try:
                return candidate.is_file()
            except OSError:
                continue
    return False


def _python_source_present(root: Path, *, managed_roots: bool = True) -> bool:
    return cached(
        ("python_source_present", root, managed_roots),
        lambda: _python_source_present_uncached(root, managed_roots),
    )


def _source_present(root: Path, patterns: tuple[str, ...], suffixes: frozenset[str]) -> bool:
    for pattern in patterns:
        for candidate in root.glob(pattern):
            if not candidate.is_file() or candidate.is_symlink() or candidate.suffix.casefold() not in suffixes:
                continue
            if candidate.suffix.casefold() == ".go" and candidate.name.endswith("_test.go"):
                continue
            if candidate.name == "build.rs":
                continue
            relative = candidate.relative_to(root)
            if any(part in _IGNORED_SOURCE_PARTS for part in relative.parts) or _ignored(root, candidate):
                continue
            current = root
            safe = True
            for part in relative.parts:
                current = current / part
                if current.is_symlink():
                    safe = False
                    break
            if not safe:
                continue
            try:
                if candidate.resolve().is_relative_to(root.resolve()):
                    return True
            except OSError:
                continue
    return False


def _shallow_source_patterns(
    directories: tuple[str, ...], suffixes: tuple[str, ...], base: str = ""
) -> tuple[str, ...]:
    prefix = f"{base}/" if base else ""
    patterns = [f"{prefix}*.{suffix}" for suffix in suffixes]
    for directory in directories:
        patterns.extend(
            f"{prefix}{directory}/{'/'.join('*' for _ in range(depth))}.{suffix}"
            for depth in range(1, 4)
            for suffix in suffixes
        )
    return tuple(patterns)


def _rust_source_present(root: Path, *, nested_manifests: bool = True) -> bool:
    manifests, _ = _rust_manifests(root)
    for path, _, _, workspace_root in manifests:
        if not nested_manifests and workspace_root != root:
            continue
        package = path.parent.relative_to(root).as_posix()
        prefix = "" if package == "." else package + "/"
        patterns = tuple(
            prefix + pattern
            for pattern in (
                "*.rs",
                "src/*.rs",
                "src/*/*.rs",
                "src/bin/*.rs",
                "src/bin/*/*.rs",
            )
        )
        if _source_present(root, patterns, frozenset({".rs"})):
            return True
    return False


def _javascript_project_bases(root: Path) -> tuple[str, ...]:
    manifests = _js_manifests(root) + [
        path
        for path in _manifest_paths(root, "tsconfig.json")
        if not path.is_symlink()
        and not any(part in _IGNORED_PACKAGES for part in path.relative_to(root).parts)
        and safe_relative(root, path) is not None
    ]
    return tuple(
        sorted({"" if path.parent == root else path.parent.relative_to(root).as_posix() for path in manifests})
    )


def _regular_file(path: Path) -> bool:
    return path.is_file() and not path.is_symlink()


def _language_sources_uncached(root: Path, *, nested_manifests: bool = True) -> set[str]:
    observed = set()
    javascript_bases = tuple(
        base for base in _javascript_project_bases(root) if nested_manifests or base == ""
    )
    go_bases = _manifest_bases(root, "go.mod") if nested_manifests else (
        ("",) if _regular_file(root / "go.mod") else ()
    )
    managed = set()
    if javascript_bases:
        managed.add("javascript")
        directories = ("src", "web", "app", "packages", "extensions", "ts")
        javascript_patterns = tuple(
            pattern
            for base in javascript_bases
            for pattern in _shallow_source_patterns(directories, ("js", "jsx", "mjs", "cjs"), base)
        )
        typescript_patterns = tuple(
            pattern
            for base in javascript_bases
            for pattern in _shallow_source_patterns(directories, ("ts", "tsx", "mts", "cts"), base)
        )
        if _source_present(root, javascript_patterns, frozenset({".js", ".jsx", ".mjs", ".cjs"})):
            observed.add("javascript")
        if _source_present(root, typescript_patterns, frozenset({".ts", ".tsx", ".mts", ".cts"})):
            observed.add("typescript")
    if any(nested_manifests or workspace_root == root for *_, workspace_root in _rust_manifests(root)[0]):
        managed.add("rust")
    if _rust_source_present(root, nested_manifests=nested_manifests):
        observed.add("rust")
    if go_bases:
        managed.add("go")
    go_patterns = tuple(
        f"{glob.escape(base)}/{pattern}" if base else pattern
        for base in go_bases
        for pattern in ("*.go", "cmd/*/*.go", "cmd/*/*/*.go", "internal/*/*.go", "pkg/*/*.go")
    )
    if _source_present(root, go_patterns, frozenset({".go"})):
        observed.add("go")
    managed.update(
        language
        for language, manifest in (("swift", "Package.swift"), ("zig", "build.zig"), ("python", "pyproject.toml"))
        if _regular_file(root / manifest)
    )
    if _python_source_present(root, managed_roots="python" in managed or not managed):
        observed.add("python")
    swift_manifest = root / "Package.swift"
    if (
        swift_manifest.is_file()
        and not swift_manifest.is_symlink()
        and _source_present(root, ("Sources/*/*.swift", "Sources/*/*/*.swift"), frozenset({".swift"}))
    ):
        observed.add("swift")
    native_manifest = any(
        (root / name).is_file() and not (root / name).is_symlink()
        for name in ("CMakeLists.txt", "Makefile", "meson.build")
    )
    c_sources = ("src/*.c", "src/*/*.c", "lib/*.c", "*.c")
    cpp_sources = (
        "src/*.cc", "src/*.cpp", "src/*.cxx", "src/*/*.cc", "src/*/*.cpp", "src/*/*.cxx",
        "include/*.hh", "include/*.hpp", "include/*.hxx", "lib/*.cc", "lib/*.cpp",
        "*.cc", "*.cpp", "*.cxx",
    )
    if native_manifest and not managed and _source_present(root, c_sources, frozenset({".c"})):
        observed.add("c")
    if native_manifest and not managed and _source_present(
        root,
        cpp_sources,
        frozenset({".cc", ".cpp", ".cxx", ".hh", ".hpp", ".hxx"}),
    ):
        observed.add("cpp")
    zig_manifest = root / "build.zig"
    zig_built = zig_manifest.is_file() and not zig_manifest.is_symlink()
    if (zig_built or (native_manifest and not managed)) and _source_present(
        root, ("*.zig", "src/*.zig", "src/*/*.zig"), frozenset({".zig"})
    ):
        observed.add("zig")
    if not managed and _source_present(
        root,
        ("*.sh", "*.bash", "scripts/*.sh", "scripts/*/*.sh", "bin/*.sh", "src/*.sh"),
        frozenset({".bash", ".sh"}),
    ):
        observed.add("shell")
    if _source_present(root, ("*.xsh", "*/*.xsh", "*/*/*.xsh", "*/*/*/*.xsh"), frozenset({".xsh"})):
        observed.add("xsh")
    return observed


def _language_sources(root: Path, *, nested_manifests: bool = True) -> set[str]:
    return cached(
        ("language_sources", root, nested_manifests),
        lambda: _language_sources_uncached(root, nested_manifests=nested_manifests),
    )
