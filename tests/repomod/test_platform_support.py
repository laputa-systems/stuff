from __future__ import annotations

import re
import subprocess
import tomllib
from pathlib import Path

import pytest

from repomod import paths
from repomod.catalog import load_catalog
from repomod.rules import rules
from repomod.types import RepoId, Repository

check = next(rule.check for rule in rules() if rule.id == "platform-support")


def repository(*tags: str) -> Repository:
    return Repository(RepoId("acme", "demo"), tags or ("tool",))


def commit(root: Path, files: dict[str, str], symlinks: dict[str, str] | None = None) -> Path:
    root.mkdir(parents=True, exist_ok=True)
    subprocess.run(["git", "init", "-q"], cwd=root, check=True)
    for name, text in files.items():
        path = root / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text, encoding="utf-8")
    for name, target in (symlinks or {}).items():
        (root / name).symlink_to(target)
    subprocess.run(["git", "add", "-A"], cwd=root, check=True)
    return root


def summary(root: Path, *tags: str) -> list[tuple[str | None, str | None, int | None, str]]:
    return [(finding.code, finding.file, finding.line, finding.message) for finding in check(root, repository(*tags))]


def test_target_spellings_are_judged_by_arch_os_and_abi(tmp_path: Path) -> None:
    makefile = (
        "SUPPORTED := x86_64-unknown-linux-musl aarch64-unknown-linux-musl aarch64-apple-darwin\n"
        "ZIG := x86_64-linux-musl aarch64-macos\n"
        "COMPILE_ONLY := wasm32-unknown-unknown bpfel-unknown-none\n"
        "GLIBC := x86_64-unknown-linux-gnu\n"
        "WINDOWS := x86_64-pc-windows-msvc\n"
        "INTEL_MAC := x86_64-apple-darwin\n"
        "VAGUE := x86_64-linux\n"
    )
    commit(tmp_path, {"Makefile": makefile})

    assert [(code, line, message) for code, _, line, message in summary(tmp_path)] == [
        ("target", 4, "names excluded target 'x86_64-unknown-linux-gnu'"),
        ("target", 5, "names excluded target 'x86_64-pc-windows-msvc'"),
        ("target", 6, "names excluded target 'x86_64-apple-darwin'"),
    ]


def test_platform_pairs_and_runners(tmp_path: Path) -> None:
    workflow = (
        "jobs:\n"
        "  build:\n"
        "    strategy:\n"
        "      matrix:\n"
        "        os: [ubuntu-26.04, windows-2025, macos-15-intel, xcode-27]\n"
        "    runs-on: ${{ matrix.os }}\n"
        "    steps:\n"
        "      - run: docker buildx build --platform linux/amd64,linux/arm64,linux/arm/v7 .\n"
    )
    commit(tmp_path, {".github/workflows/ci.yml": workflow})

    assert [(code, line, message) for code, _, line, message in summary(tmp_path)] == [
        ("runner", 5, "runs on excluded runner 'windows-2025'"),
        ("runner", 5, "runs on excluded runner 'macos-15-intel'"),
        ("target", 8, "names excluded platform 'linux/arm/v7'"),
    ]


def test_conditionals_for_excluded_platforms_in_sources_and_manifests(tmp_path: Path) -> None:
    commit(
        tmp_path,
        {
            "src/lib.rs": (
                '#[cfg(windows)]\nfn a() {}\n#[cfg(target_os = "macos")]\nfn b() {}\n'
                '#[cfg(any(target_os = "linux", target_os = "freebsd"))]\nfn c() {}\n#[cfg(unix)]\nfn d() {}\n'
            ),
            "tool.py": "import sys\nif sys.platform == 'win32':\n    pass\nif sys.platform == 'darwin':\n    pass\n",
            "cli.ts": "if (process.platform === 'win32') {}\nif (process.platform === 'darwin') {}\n",
            "Cargo.toml": "[target.'cfg(windows)'.dependencies]\nwindows-sys = \"0.61\"\n",
            "src/pipe_windows.rs": "pub fn open() {}\n",
            "src/pipe_unix.rs": "pub fn open() {}\n",
        },
    )

    assert summary(tmp_path) == [
        ("dependency", "Cargo.toml", 1, "conditional for an excluded platform: windows"),
        ("code", "cli.ts", 1, "conditional for an excluded platform: process.platform === 'win32'"),
        ("code", "src/lib.rs", 1, "conditional for an excluded platform: windows"),
        ("code", "src/lib.rs", 5, 'conditional for an excluded platform: target_os = "freebsd"'),
        ("code", "src/pipe_windows.rs", None, "file exists for an excluded platform"),
        ("code", "tool.py", 2, "conditional for an excluded platform: sys.platform == 'win32'"),
    ]


def test_windows_in_a_file_name_needs_platform_evidence(tmp_path: Path) -> None:
    commit(
        tmp_path,
        {
            "cloudflare/src/cli/windows.ts": "export const windows = [];\n",
            "tests/tmux_windows.rs": "fn main() {}\n",
            "tests/tests/dv1_windows.rs": "fn main() {}\n",
            "zig/src/core/lanes/windows.zig": "pub const a = 1;\n",
            "zig/src/core/lanes/windows_chances_test.zig": "test {}\n",
            "zig/src/core/lanes/windows_grammar_test.zig": "test {}\n",
            "conn/pipe_windows.go": "package conn\n",
            "conn/pipe_windows_amd64.go": "package conn\n",
            "sys/windows.rs": "pub fn open() {}\n",
            "sys/unix.rs": "pub fn open() {}\n",
            "term/size_windows.zig": "pub const a = 1;\n",
            "term/size_posix.zig": "pub const a = 1;\n",
            "src/fs_freebsd.rs": "pub fn open() {}\n",
        },
    )

    assert [file for code, file, _, _ in summary(tmp_path) if code == "code"] == [
        "conn/pipe_windows.go",
        "conn/pipe_windows_amd64.go",
        "src/fs_freebsd.rs",
        "sys/windows.rs",
        "term/size_windows.zig",
    ]


def test_exfat_unsafe_trees_and_unrestricted_resolution(tmp_path: Path) -> None:
    commit(
        tmp_path,
        {
            "README": "a\n",
            "docs/Notes.txt": "a\n",
            "pyproject.toml": "[project]\nname = 'demo'\n",
            "uv.lock": "version = 1\n",
            "web/pnpm-lock.yaml": "lockfileVersion: '9.0'\n",
            "web/pnpm-workspace.yaml": "supportedArchitectures:\n  os: [linux, darwin]\n",
        },
        {"link": "README"},
    )
    blob = subprocess.run(
        ["git", "hash-object", "-w", "--stdin"], cwd=tmp_path, input="b\n", text=True, capture_output=True, check=True
    ).stdout.strip()
    index_entry = f"100644,{blob},docs/notes.txt"
    subprocess.run(["git", "update-index", "--add", "--cacheinfo", index_entry], cwd=tmp_path, check=True)

    assert summary(tmp_path) == [
        ("tree", "link", None, "committed symlink; exfat checkouts cannot hold it"),
        ("tree", "docs/notes.txt", None, "differs from 'docs/Notes.txt' only by case; apfs and exfat see one file"),
        (
            "resolution",
            "pyproject.toml",
            None,
            "uv resolves for every platform; set [tool.uv] environments to Linux and macOS",
        ),
    ]


def test_upstream_forks_keep_their_platform_code(tmp_path: Path) -> None:
    commit(tmp_path, {"src/lib.rs": "#[cfg(windows)]\nfn a() {}\n"})

    assert summary(tmp_path, "fork") == []
    assert [code for code, *_ in summary(tmp_path, "fork", "fork-diverged")] == ["code"]


def test_an_unreadable_manifest_is_operational(tmp_path: Path) -> None:
    commit(tmp_path, {"pyproject.toml": "[project\n", "uv.lock": "version = 1\n"})

    findings = check(tmp_path, repository())

    assert [(finding.kind, finding.file) for finding in findings] == [("operational", "pyproject.toml")]


_BASE_POLICY = """version = 1
compile_only_arch = []
platform_pairs = []
excluded_runners = '^windows-.*$'
skip_components = ["vendor"]
skip_suffixes = [".md"]

[[host]]
arch = ["x86_64"]
os = ["linux"]
abi = ["musl"]
"""


def policy(tmp_path: Path, exemptions: str) -> Path:
    path = tmp_path / "policy" / "platforms.toml"
    path.parent.mkdir()
    path.write_text(_BASE_POLICY + exemptions, encoding="utf-8")
    return tmp_path / "catalog.toml"


def use_policy(monkeypatch: pytest.MonkeyPatch, catalog: Path) -> None:
    monkeypatch.setattr(paths, "CATALOG", catalog)


@pytest.mark.parametrize(
    ("exemptions", "error"),
    [
        ('[[exempt]]\nrepository = "acme/demo"\n', "exempt\\[0\\] needs a non-empty reason"),
        ('[[exempt]]\nrepository = "acme/demo"\nreason = " "\n', "exempt\\[0\\] needs a non-empty reason"),
        ('[[fleet_exempt]]\npaths = ["**/CLAUDE.md"]\n', "fleet_exempt\\[0\\] needs a non-empty reason"),
        ('[[exempt]]\nreason = "r"\n', "exempt\\[0\\].repository must be an OWNER/REPO"),
        ('[[exempt]]\nrepository = "acme"\nreason = "r"\n', "exempt\\[0\\].repository must be an OWNER/REPO"),
        ('[[exempt]]\nrepository = "acme/demo"\nreason = "r"\npath = ["src/**"]\n', "unknown keys: path"),
        ('[[exempt]]\nrepository = "acme/demo"\nreason = "r"\npaths = []\n', "must name at least one glob"),
        ('[[exempt]]\nrepository = "acme/demo"\nreason = "r"\npaths = ["/src/**"]\n', "relative path glob"),
        ('[[fleet_exempt]]\nreason = "r"\n', "fleet_exempt\\[0\\].paths must name at least one glob"),
    ],
)
def test_an_exemption_needs_a_reason_and_a_precise_scope(
    tmp_path: Path, exemptions: str, error: str, monkeypatch: pytest.MonkeyPatch,
) -> None:
    use_policy(monkeypatch, policy(tmp_path, exemptions))
    findings = check(tmp_path, repository())
    assert len(findings) == 1
    assert findings[0].kind == "operational"
    assert re.search(error, findings[0].message)


def test_a_policy_without_a_reason_makes_the_rule_operational(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    shipped = tmp_path / "fleet/policy/platforms.toml"
    shipped.parent.mkdir(parents=True)
    shipped.write_text(_BASE_POLICY + '[[exempt]]\nrepository = "acme/demo"\n', encoding="utf-8")
    use_policy(monkeypatch, tmp_path / "fleet/catalog.toml")
    root = commit(tmp_path / "repo", {"src/lib.rs": "#[cfg(windows)]\nfn a() {}\n"})

    findings = check(root, repository())

    assert [(finding.kind, finding.file) for finding in findings] == [("operational", "fleet/policy/platforms.toml")]


def test_path_exemptions_cover_matching_findings_of_every_category(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    use_policy(
        monkeypatch,
        policy(
            tmp_path,
            '[[exempt]]\nrepository = "acme/demo"\nreason = "carried upstream"\n'
            'paths = ["upstream/**", "vendor/**"]\n'
            '[[fleet_exempt]]\nreason = "agent links"\npaths = ["**/CLAUDE.md", "**/.claude/skills/*"]\n',
        ),
    )
    root = tmp_path / "repo"
    (root / "vendor" / "lib").mkdir(parents=True)
    (root / "crates" / "a").mkdir(parents=True)
    (root / ".claude" / "skills").mkdir(parents=True)
    commit(
        root,
        {
            "AGENTS.md": "a\n",
            "LICENSE": "a\n",
            "src/lib.rs": "#[cfg(windows)]\nfn a() {}\n",
            "upstream/src/lib.rs": "#[cfg(windows)]\nfn a() {}\n#[cfg(target_os = \"freebsd\")]\nfn b() {}\n",
            ".claude/skills/tool/run.py": "import sys\nif sys.platform == 'win32':\n    pass\n",
        },
        {
            "vendor/lib/LICENSE": "../../LICENSE",
            "crates/a/CLAUDE.md": "../../AGENTS.md",
            ".claude/skills/review": "../../AGENTS.md",
            "link": "LICENSE",
        },
    )

    assert summary(root) == [
        ("tree", "link", None, "committed symlink; exfat checkouts cannot hold it"),
        ("code", ".claude/skills/tool/run.py", 2, "conditional for an excluded platform: sys.platform == 'win32'"),
        ("code", "src/lib.rs", 1, "conditional for an excluded platform: windows"),
        (
            None,
            "fleet/policy/platforms.toml",
            None,
            "3 findings exempted under upstream/**, vendor/**: carried upstream",
        ),
        (None, "fleet/policy/platforms.toml", None, "2 findings exempted under fleet-wide paths: agent links"),
    ]
    assert [finding.severity for finding in check(root, repository())][-2:] == ["info", "info"]


def test_a_whole_repository_exemption_counts_what_it_covers_and_stale_entries_warn(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    use_policy(
        monkeypatch,
        policy(
            tmp_path,
            '[[exempt]]\nrepository = "acme/demo"\nreason = "upstream fork"\n'
            '[[exempt]]\nrepository = "acme/demo"\nreason = "gone"\npaths = ["old/**"]\n'
            '[[exempt]]\nrepository = "acme/other"\nreason = "elsewhere"\n',
        ),
    )
    root = commit(
        tmp_path / "repo",
        {"src/lib.rs": "#[cfg(windows)]\nfn a() {}\n", "pyproject.toml": "[project\n", "uv.lock": "version = 1\n"},
        {"link": "src/lib.rs"},
    )

    findings = check(root, repository())

    assert [(finding.kind, finding.severity, finding.file, finding.message) for finding in findings] == [
        ("operational", "error", "pyproject.toml", findings[0].message),
        (
            "violation",
            "info",
            "fleet/policy/platforms.toml",
            "2 findings exempted in the whole repository: upstream fork",
        ),
        (
            "violation",
            "warning",
            "fleet/policy/platforms.toml",
            "stale exemption under old/**: it exempts no finding; remove it (gone)",
        ),
    ]


def test_an_exemption_for_an_undiverged_fork_is_stale(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    use_policy(monkeypatch, policy(tmp_path, '[[exempt]]\nrepository = "acme/demo"\nreason = "fork"\n'))
    root = commit(tmp_path / "repo", {"src/lib.rs": "#[cfg(windows)]\nfn a() {}\n"})

    assert summary(root, "fork") == [
        (
            None,
            "fleet/policy/platforms.toml",
            None,
            "stale exemption in the whole repository: it exempts no finding; remove it (fork)",
        ),
    ]


def test_shipped_exemptions_name_active_catalog_repositories() -> None:
    shipped = tomllib.loads((paths.ROOT / "fleet/policy/platforms.toml").read_text())["exempt"]
    active = {str(repository.id).casefold() for repository in load_catalog(paths.CATALOG).repositories}

    assert shipped
    assert [item["repository"] for item in shipped if item["repository"].casefold() not in active] == []
