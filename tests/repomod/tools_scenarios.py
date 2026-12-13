"""Frozen scenarios for the XSH owned-tools commands.

Each scenario builds a disposable world (catalog, policy, checkouts and an installed
home) and names one repomod invocation. The recorded outputs live in tools-golden.json.
"""

from __future__ import annotations

import json
import os
import re
import shutil
import subprocess
from collections.abc import Callable, Mapping
from dataclasses import dataclass, field
from pathlib import Path

from repomod import owned_tools

POLICY_HEAD = """version = 1
maintainer = "Acme Maintainer"
procedure = "https://example.test/procedure"
owners = ["acme", "other"]
install_manifest = ".local/state/sync/dl-owned.verified.json"
"""

TOOL_COMMANDS = """[producers."acme/tool"]
upstream = "up/tool"
sources = ["acme/tool-fork", "other/tool-fork"]

[producers."acme/tool".commands]
tool = { help = { source = "src/help.rs", test = "tests/help.rs" } }
tool-gap = { gap = "help is generated upstream" }
tool-record = { help = { source = "src/help.rs", test = "tests/help.rs" }, record = ".local/state/dl/tool-record" }
tool-up = { help = { source = "src/help.rs", test = "tests/help.rs" }, installed_from = "up/tool" }
tool-alt = { exempt = "companion", launcher_dir = ".alt/bin" }
"""

POLICY_BASE = (
    POLICY_HEAD
    + "\n"
    + TOOL_COMMANDS
    + """
[producers."acme/dual-a".commands]
dup = { exempt = "first" }

[producers."other/dual-b".commands]
dup = { exempt = "second" }

[producers."acme/nocatalog".commands]
outside-tool = { exempt = "not catalogued" }

[producers."acme/nocheckout".commands]
nochk = { exempt = "never cloned" }

[producers."other/helper".commands]
helper = { help = { source = "a.rs", test = "b.rs" } }
helper-exempt = { exempt = "companion" }

[not_applicable]
"acme/site" = "web application"
"other/marketing" = "static site"
"""
)

CATALOG_TEMPLATE = """version = 4

[workspace]
root = "{work}"
personal_owner = "acme"

[repos.acme]
tool = ["tool", "rust"]
dual-a = ["tool"]
nocheckout = ["tool"]
src = ["library", "rust"]
site = ["app"]
shell = ["config"]
old = ["IGNORE", "tool"]
pending = []
retired = ["tool"]

[repos.other]
dual-b = ["tool"]
helper = ["tool"]
marketing = ["app"]
unlisted = ["system"]

[archived]
"acme/retired" = true
{extra}"""


@dataclass(frozen=True, slots=True)
class Scenario:
    name: str
    args: tuple[str, ...]
    setup: Callable[[World], None] = lambda world: None
    loose: bool = False
    path: tuple[str, ...] = ()


@dataclass
class World:
    root: Path
    env_extra: dict[str, str] = field(default_factory=dict)

    def __post_init__(self) -> None:
        self.home = self.root / "home"
        self.work = self.root / "work"
        self.fleet = self.root / "fleet"
        self.policy_dir = self.fleet / "policy"
        self.bin = self.home / ".local" / "bin"
        for directory in (self.home, self.work, self.policy_dir, self.bin):
            directory.mkdir(parents=True, exist_ok=True)
        self.catalog = self.fleet / "catalog.toml"
        self.policy_file = self.policy_dir / "owned-tools.toml"
        (self.root / "gitconfig").write_text("[user]\n\tname = T\n\temail = t@example.invalid\n", encoding="utf-8")
        self.write_catalog()
        self.write_policy(POLICY_BASE)

    def write_catalog(self, extra: str = "", template: str = CATALOG_TEMPLATE) -> None:
        self.catalog.write_text(template.format(work=self.work, extra=extra), encoding="utf-8")

    def write_policy(self, text: str) -> None:
        self.policy_file.write_text(text, encoding="utf-8")

    def env(self, extra_path: tuple[str, ...] = ()) -> dict[str, str]:
        git = shutil.which("git")
        assert git is not None
        directories = [*extra_path, str(Path(git).parent), "/usr/bin", "/bin"]
        values = {
            "HOME": str(self.home),
            "PATH": ":".join(directories),
            "REPOMOD_ROOT": str(self.work),
            "REPOMOD_CATALOG": str(self.catalog),
            "GIT_CONFIG_GLOBAL": str(self.root / "gitconfig"),
            "GIT_CONFIG_NOSYSTEM": "1",
            "GIT_TERMINAL_PROMPT": "0",
            "GIT_AUTHOR_DATE": "2026-01-01T00:00:00Z",
            "GIT_COMMITTER_DATE": "2026-01-01T00:00:00Z",
            "LANG": "C.UTF-8",
        }
        values.update(self.env_extra)
        return values

    def git(self, *arguments: str, cwd: Path) -> str:
        result = subprocess.run(
            ["git", *arguments],
            cwd=cwd,
            env={**os.environ, **self.env()},
            capture_output=True,
            text=True,
            check=True,
        )
        return result.stdout.strip()

    def checkout(self, name: str, origin: str | None = None, files: dict[str, str] | None = None) -> Path:
        directory = self.work / name
        directory.mkdir(parents=True, exist_ok=True)
        self.git("init", "--initial-branch=main", cwd=directory)
        if origin is not None:
            self.git("remote", "add", "origin", origin, cwd=directory)
        for relative, text in (files or {"README.md": "x\n"}).items():
            (directory / relative).parent.mkdir(parents=True, exist_ok=True)
            (directory / relative).write_text(text, encoding="utf-8")
            if relative.startswith("bin/"):
                (directory / relative).chmod(0o755)
        self.git("add", "-A", cwd=directory)
        self.git("commit", "-m", "initial", cwd=directory)
        return directory

    def executable(self, directory: Path, name: str, text: str = "#!/bin/sh\n") -> Path:
        directory.mkdir(parents=True, exist_ok=True)
        path = directory / name
        path.write_text(text, encoding="utf-8")
        path.chmod(0o755)
        return path

    def manifest(self, entries: dict[Path, str], schema: object = 1) -> Path:
        document = {
            "schema": schema,
            "entries": {
                str(path): {"kind": kind, "fingerprint": owned_tools.manifest_fingerprint(path, kind)}
                for path, kind in entries.items()
            },
        }
        target = self.home / ".local/state/sync/dl-owned.verified.json"
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text(json.dumps(document), encoding="utf-8")
        return target

    def record(self, name: str, text: str) -> Path:
        path = self.home / ".local/state/dl" / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text, encoding="utf-8")
        return path


def tool_checkout(world: World, origin: str = "https://github.com/acme/tool.git") -> Path:
    return world.checkout("tool", origin, {"README.md": "x\n", "bin/tool": "#!/bin/sh\necho one\n"})


def other_checkout(world: World, origin: str = "https://github.com/other/helper.git") -> Path:
    directory = world.work / "other" / "helper"
    directory.mkdir(parents=True)
    world.git("init", "--initial-branch=main", cwd=directory)
    world.git("remote", "add", "origin", origin, cwd=directory)
    (directory / "README.md").write_text("x\n", encoding="utf-8")
    world.git("add", "-A", cwd=directory)
    world.git("commit", "-m", "initial", cwd=directory)
    return directory


def link_tool(world: World, name: str = "tool", target: str = "bin/tool") -> Path:
    launcher = world.bin / name
    launcher.symlink_to(world.work / "tool" / target)
    return launcher


def record_digest(path: Path) -> str:
    import hashlib

    return hashlib.sha256(path.read_bytes()).hexdigest()


def _which(
    name: str, command: str, setup: Callable[[World], None], *, loose: bool = False, path: tuple[str, ...] = ("{bin}",)
) -> list[Scenario]:
    return [
        Scenario(f"which-{name}", ("tools", "which", command), setup, loose, path),
        Scenario(f"which-{name}-json", ("tools", "which", command, "--json"), setup, loose, path),
    ]


def _nothing(world: World) -> None:
    pass


def _outside_command(world: World) -> None:
    world.executable(world.root / "elsewhere", "outside-tool")


def _tool_only(world: World) -> None:
    tool_checkout(world)


def _origin(url: str | None) -> Callable[[World], None]:
    def setup(world: World) -> None:
        directory = world.checkout("tool", url, {"README.md": "x\n", "bin/tool": "#!/bin/sh\n"})
        if url is None:
            assert directory.exists()

    return setup


def _two_origins(world: World) -> None:
    directory = tool_checkout(world)
    world.git("remote", "set-url", "--add", "origin", "https://github.com/acme/tool-two.git", cwd=directory)


def _plain_directory(world: World) -> None:
    (world.work / "tool").mkdir()


def _git_symlink(world: World) -> None:
    elsewhere = world.root / "elsewhere"
    elsewhere.mkdir()
    (world.work / "tool").mkdir()
    (world.work / "tool" / ".git").symlink_to(elsewhere)


def _checkout_symlink(world: World) -> None:
    elsewhere = world.checkout("elsewhere", "https://github.com/acme/tool.git")
    (world.work / "tool").symlink_to(elsewhere)


def _clean_link(world: World) -> None:
    tool_checkout(world)
    link_tool(world)


def _dirty_link(world: World) -> None:
    directory = tool_checkout(world)
    link_tool(world)
    (directory / "bin" / "tool").write_text("#!/bin/sh\necho two\n", encoding="utf-8")


def _untracked_link(world: World) -> None:
    directory = tool_checkout(world)
    world.executable(directory / "bin", "extra")
    link_tool(world, target="bin/extra")


def _foreign_link(world: World) -> None:
    tool_checkout(world, "https://github.com/acme/tool.git")
    foreign = world.checkout("foreign", "https://github.com/else/where.git", {"bin/tool": "#!/bin/sh\n"})
    (world.bin / "tool").symlink_to(foreign / "bin" / "tool")


def _no_origin_link(world: World) -> None:
    tool_checkout(world)
    bare = world.checkout("bare", None, {"bin/tool": "#!/bin/sh\n"})
    (world.bin / "tool").symlink_to(bare / "bin" / "tool")


def _manifest_file(world: World, *, record: str | None = None, stale: bool = False) -> Path:
    tool_checkout(world)
    launcher = world.executable(world.bin, "tool", "#!/bin/sh\necho installed\n")
    manifest = world.manifest({launcher: "F"})
    if record is not None:
        world.record("tool", record)
    if stale:
        launcher.write_text("#!/bin/sh\necho changed\n", encoding="utf-8")
    return manifest


def _manifest_valid(world: World) -> None:
    _manifest_file(world, record=f"release-{'a' * 40}\n")


def _manifest_valid_inline(world: World) -> None:
    _manifest_file(world, record=f"x:release-{'b' * 40}:y\n")


def _manifest_no_revision(world: World) -> None:
    _manifest_file(world)


def _manifest_bad_revision(world: World) -> None:
    _manifest_file(world, record="release-short\n")


def _manifest_stale(world: World) -> None:
    _manifest_file(world, stale=True)


def _manifest_absent(world: World) -> None:
    tool_checkout(world)
    world.executable(world.bin, "tool")


def _manifest_other_entry(world: World) -> None:
    tool_checkout(world)
    world.executable(world.bin, "tool")
    other = world.executable(world.home / "other", "else")
    world.manifest({other: "F"})


def _manifest_symlink(world: World) -> None:
    _manifest_file(world)
    manifest = world.home / ".local/state/sync/dl-owned.verified.json"
    real = manifest.with_name("real.json")
    manifest.rename(real)
    manifest.symlink_to(real)


def _manifest_schema(world: World) -> None:
    tool_checkout(world)
    launcher = world.executable(world.bin, "tool")
    world.manifest({launcher: "F"}, schema=2)


def _manifest_invalid_entry(world: World) -> None:
    tool_checkout(world)
    launcher = world.executable(world.bin, "tool")
    target = world.home / ".local/state/sync/dl-owned.verified.json"
    target.parent.mkdir(parents=True, exist_ok=True)
    target.write_text(json.dumps({"schema": 1, "entries": {str(launcher): {"kind": "F"}}}), encoding="utf-8")


def _manifest_not_object(world: World) -> None:
    tool_checkout(world)
    world.executable(world.bin, "tool")
    target = world.home / ".local/state/sync/dl-owned.verified.json"
    target.parent.mkdir(parents=True, exist_ok=True)
    target.write_text("[1]", encoding="utf-8")


def _manifest_broken_json(world: World) -> None:
    tool_checkout(world)
    world.executable(world.bin, "tool")
    target = world.home / ".local/state/sync/dl-owned.verified.json"
    target.parent.mkdir(parents=True, exist_ok=True)
    target.write_text("{not json", encoding="utf-8")


def _covered_directory(world: World, *, changed: bool = False, uncovered: bool = False) -> None:
    tool_checkout(world)
    bundle = world.home / ".local/share/tool-bundle"
    world.executable(bundle / "bin", "tool", "#!/bin/sh\necho bundled\n")
    (bundle / "lib").mkdir()
    (bundle / "lib" / "data").write_text("data\n", encoding="utf-8")
    (bundle / "lib" / "link").symlink_to("data")
    launcher = world.bin / "tool"
    launcher.symlink_to(bundle / "bin" / "tool")
    entries: dict[Path, str] = {launcher: "F"}
    if not uncovered:
        entries[bundle] = "D"
    world.manifest(entries)
    world.record("tool", f"release-{'c' * 40}\n")
    if changed:
        (bundle / "lib" / "data").write_text("changed\n", encoding="utf-8")


def _covered_ok(world: World) -> None:
    _covered_directory(world)


def _covered_changed(world: World) -> None:
    _covered_directory(world, changed=True)


def _covered_missing(world: World) -> None:
    _covered_directory(world, uncovered=True)


def _record_setup(text: str | None, *, command_digest: bool = True, mismatch: bool = False) -> Callable[[World], None]:
    def setup(world: World) -> None:
        tool_checkout(world)
        program = world.executable(world.bin, "tool-record", "#!/bin/sh\nrecord\n")
        if text is None:
            return
        digest = record_digest(program) if not mismatch else "0" * 64
        line = f"{digest}  tool-record\n" if command_digest else f"{digest}  other\n"
        path = world.home / ".local/state/dl/tool-record"
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text.format(line=line, tag=f"release-{'d' * 40}"), encoding="utf-8")

    return setup


def _upstream_install(world: World) -> None:
    tool_checkout(world)
    launcher = world.executable(world.bin, "tool-up")
    world.manifest({launcher: "F"})


def _shadowed(world: World) -> None:
    tool_checkout(world)
    link_tool(world)
    world.executable(world.root / "shadow", "tool")


def _unmanaged_only(world: World) -> None:
    tool_checkout(world)
    world.executable(world.root / "elsewhere-bin", "tool")


def _alt_launcher(world: World) -> None:
    tool_checkout(world)
    launcher = world.executable(world.home / ".alt/bin", "tool-alt")
    world.manifest({launcher: "F"})


def _noise_candidates(world: World) -> None:
    tool_checkout(world)
    link_tool(world)
    plain = world.root / "noise"
    plain.mkdir()
    (plain / "tool").write_text("not executable\n", encoding="utf-8")
    directory = world.root / "dirs" / "tool"
    directory.mkdir(parents=True)
    dangling = world.root / "dangling"
    dangling.mkdir()
    (dangling / "tool").symlink_to(world.root / "nowhere")


def _xdg_state(world: World) -> None:
    tool_checkout(world)
    launcher = world.executable(world.bin, "tool")
    world.manifest({launcher: "F"})
    state = world.root / "state"
    (state / "dl").mkdir(parents=True)
    (state / "dl" / "tool").write_text(f"release-{'e' * 40}\n", encoding="utf-8")
    world.env_extra["XDG_STATE_HOME"] = str(state)


def _helper(world: World) -> None:
    other_checkout(world)
    launcher = world.executable(world.bin, "helper")
    world.manifest({launcher: "F"})


def _archived_producer(world: World) -> None:
    world.write_catalog(
        template=CATALOG_TEMPLATE.replace('"acme/retired" = true', '"acme/retired" = true\n"acme/nocheckout" = true')
    )


def _ignored_producer(world: World) -> None:
    world.write_catalog(template=CATALOG_TEMPLATE.replace('nocheckout = ["tool"]', 'nocheckout = ["IGNORE", "tool"]'))


def _pending_producer(world: World) -> None:
    world.write_catalog(template=CATALOG_TEMPLATE.replace('nocheckout = ["tool"]', "nocheckout = []"))


def _which_scenarios() -> list[Scenario]:
    result: list[Scenario] = []
    result += _which("unknown", "nosuch", _nothing)
    result += _which("ambiguous", "dup", _nothing)
    result += _which("uncatalogued", "outside-tool", _outside_command, path=("{bin}", "{root}/elsewhere"))
    result += _which("missing-checkout", "nochk", _nothing)
    result += _which("not-installed", "tool", _tool_only)
    result += _which("origin-mismatch", "tool", _origin("https://github.com/acme/else.git"))
    result += _which("origin-ssh", "tool", _origin("git@github.com:acme/tool.git"))
    result += _which("origin-ssh-url", "tool", _origin("ssh://git@github.com/Acme/Tool"))
    result += _which("origin-userinfo", "tool", _origin("https://user@github.com/acme/tool"))
    result += _which("origin-port", "tool", _origin("https://github.com:443/acme/tool"))
    result += _which("origin-query", "tool", _origin("https://github.com/acme/tool?x=1"))
    result += _which("origin-http", "tool", _origin("http://github.com/acme/tool"))
    result += _which("origin-other-host", "tool", _origin("https://example.com/acme/tool"))
    result += _which("origin-none", "tool", _origin(None))
    result += _which("origin-two-urls", "tool", _two_origins)
    result += _which("not-a-checkout", "tool", _plain_directory)
    result += _which("git-symlink", "tool", _git_symlink)
    result += _which("checkout-symlink", "tool", _checkout_symlink)
    result += _which("other-owner-checkout", "helper", _helper)
    result += _which("source-link-clean", "tool", _clean_link)
    result += _which("source-link-modified", "tool", _dirty_link)
    result += _which("source-link-untracked", "tool", _untracked_link)
    result += _which("source-link-foreign-origin", "tool", _foreign_link)
    result += _which("source-link-no-origin", "tool", _no_origin_link)
    result += _which("manifest-valid", "tool", _manifest_valid)
    result += _which("manifest-inline-record", "tool", _manifest_valid_inline)
    result += _which("manifest-no-revision", "tool", _manifest_no_revision)
    result += _which("manifest-bad-revision", "tool", _manifest_bad_revision)
    result += _which("manifest-stale", "tool", _manifest_stale)
    result += _which("manifest-absent", "tool", _manifest_absent)
    result += _which("manifest-other-entry", "tool", _manifest_other_entry)
    result += _which("manifest-symlink", "tool", _manifest_symlink)
    result += _which("manifest-schema", "tool", _manifest_schema)
    result += _which("manifest-invalid-entry", "tool", _manifest_invalid_entry)
    result += _which("manifest-not-object", "tool", _manifest_not_object)
    result += _which("manifest-broken-json", "tool", _manifest_broken_json, loose=True)
    result += _which("manifest-covered-directory", "tool", _covered_ok)
    result += _which("manifest-covered-changed", "tool", _covered_changed)
    result += _which("manifest-covered-missing", "tool", _covered_missing)
    result += _which("record-valid", "tool-record", _record_setup("{tag}\n{line}"))
    result += _which("record-no-tag", "tool-record", _record_setup("not a tag\n{line}"))
    result += _which("record-crlf", "tool-record", _record_setup("{tag}\r\n{line}"))
    result += _which("record-mismatch", "tool-record", _record_setup("{tag}\n{line}", mismatch=True))
    result += _which("record-other-command", "tool-record", _record_setup("{tag}\n{line}", command_digest=False))
    result += _which("record-absent", "tool-record", _record_setup(None))
    result += _which("record-empty", "tool-record", _record_setup(""))
    result += _which("upstream-install", "tool-up", _upstream_install)
    result += _which("shadowed", "tool", _shadowed, path=("{root}/shadow", "{bin}"))
    result += _which("unmanaged-only", "tool", _unmanaged_only, path=("{root}/elsewhere-bin",))
    result += _which("alt-launcher-dir", "tool-alt", _alt_launcher, path=("{home}/.alt/bin",))
    result += _which(
        "noise-candidates",
        "tool",
        _noise_candidates,
        path=("{root}/noise", "{root}/dirs", "{root}/dangling", "{bin}", "{bin}/", "", "{home}/./.local/bin"),
    )
    result += _which("xdg-state", "tool", _xdg_state)
    result += _which("archived-producer", "nochk", _archived_producer)
    result += _which("ignored-producer", "nochk", _ignored_producer)
    result += _which("pending-producer", "nochk", _pending_producer)
    return result


INSTALLER = """
REPO = "acme/media-build"
OTHER = "someone/else"

def install_release(prog):
    owners = {
        **{name: "acme" for name in ("tool", "short")},
        "renamed": "acme",
    }
    repo = {"short": "short-rs"}.get(prog, prog)
    url = f"https://github.com/{owners[prog]}/{repo}/releases"

def install_lz():
    fetch("https://github.com/acme/lz/releases.atom")
    fetch("https://github.com/upstream/fd/releases/latest")
"""

INSTALLER_MIXED = '''
"""Docstring naming acme/doc-only and https://github.com/acme/in-doc/blob."""
# comment mentioning acme/comment-only
NAMES = ("acme/site", "acme/installed", 'other/helper', b"acme/bytes-only")
URL = ("https://github.com/acme/"
       "joined/releases")
RAW = r"acme/raw\\n"
ESC = "acme/\\x65scaped"
CONT = "acme/line\\
cont"
FORMAT = f"acme/{NAMES[0]}" f"acme/glued"
NESTED = f"{'acme/in-expr'}"

@decorate({"deco": "acme"})
def decorated(name="x", extra={"dflt": "other"}):
    mapping = {"deco": "x", "dflt": "y"}
    return {k: "acme" for k in ("comp-a", "comp-b")}

async def not_tracked():
    return {"later": "acme"}

class Holder:
    def method(self):
        return {"meth": "other"}, {"meth2": "acme"}
'''

USR_POLICY = (
    '[producers."acme/usr"]\ninstaller = "tools/installer.py"\nbin = ["bin"]\n\n'
    '[producers."acme/usr".commands]\nusr-cmd = { exempt = "runner" }\n\n'
)


def _installer(
    text: str | bytes | None, *, directory: bool = False, usr_in_catalog: bool = True, extra_policy: str = ""
) -> Callable[[World], None]:
    def setup(world: World) -> None:
        world.write_policy(POLICY_BASE.replace("[not_applicable]", USR_POLICY + extra_policy + "[not_applicable]"))
        if usr_in_catalog:
            world.write_catalog(
                template=CATALOG_TEMPLATE.replace(
                    'src = ["library", "rust"]',
                    'src = ["library", "rust"]\nusr = ["config"]\nmedia-build = ["tool"]\n'
                    'lz = ["IGNORE", "tool"]\nrenamed = ["tool"]\ninstalled = ["tool"]\n'
                    'short-rs = ["library"]',
                )
            )
        installer = world.work / "usr" / "tools" / "installer.py"
        if directory:
            installer.mkdir(parents=True)
        elif text is not None:
            installer.parent.mkdir(parents=True)
            if isinstance(text, bytes):
                installer.write_bytes(text)
            else:
                installer.write_text(text, encoding="utf-8")
        else:
            installer.parent.mkdir(parents=True)

    return setup


def _usr_symlink(world: World) -> None:
    _installer(INSTALLER)(world)
    real = world.root / "real-usr"
    (world.work / "usr").rename(real)
    (world.work / "usr").symlink_to(real)


def _coverage_scenarios() -> list[Scenario]:
    def variant(name: str, setup: Callable[[World], None], *, loose: bool = False) -> list[Scenario]:
        return [
            Scenario(f"coverage-{name}", ("tools", "coverage"), setup, loose),
            Scenario(f"coverage-{name}-json", ("tools", "coverage", "--json"), setup, loose),
        ]

    def edit_policy(old: str, new: str) -> Callable[[World], None]:
        def setup(world: World) -> None:
            world.write_policy(POLICY_BASE.replace(old, new))

        return setup

    def blanket(world: World) -> None:
        world.write_catalog(
            template=CATALOG_TEMPLATE
            + '\n[overrides."acme/tool"]\nignore = ["owned-tool-support"]\nignore_reason = "skip"\n'
        )

    def blanket_ignored(world: World) -> None:
        world.write_catalog(
            template=CATALOG_TEMPLATE
            + '\n[overrides."acme/old"]\nignore = ["owned-tool-support"]\nignore_reason = "skip"\n'
        )
        world.write_policy(POLICY_BASE + '\n[producers."acme/old".commands]\nolder = { exempt = "x" }\n')

    def no_gaps(world: World) -> None:
        world.write_policy(POLICY_BASE.replace('tool-gap = { gap = "help is generated upstream" }\n', ""))

    def all_good(world: World) -> None:
        world.write_policy(
            POLICY_HEAD
            + '\n[producers."acme/tool".commands]\ntool = { exempt = "x" }\n\n'
            + '[producers."acme/dual-a".commands]\ndual = { exempt = "x" }\n\n'
            + '[producers."acme/nocheckout".commands]\nn = { exempt = "x" }\n\n'
            + '[producers."other/dual-b".commands]\ndualb = { exempt = "x" }\n\n'
            + '[producers."other/helper".commands]\nh = { exempt = "x" }\n\n'
            + '[not_applicable]\n"acme/site" = "web"\n"acme/shell" = "config"\n'
            + '"other/marketing" = "web"\n"other/unlisted" = "system"\n'
        )

    def mixed_case(world: World) -> None:
        world.write_policy(
            POLICY_HEAD
            + '\n[producers."Acme/Tool".commands]\nthing = { exempt = "x" }\n\n[not_applicable]\n'
            + '"ACME/site" = "web"\n"acme/Shell" = "z"\n'
        )

    def order(world: World) -> None:
        world.write_policy(
            POLICY_HEAD
            + '\n[producers."acme/tool".commands]\n"b.x" = { gap = "g1" }\n'
            + '"b-y" = { exempt = "e" }\na = { help = { source = "s", test = "t" } }\n'
            + 'z = { gap = "g2" }\n\n[not_applicable]\n"other/marketing" = "m"\n"acme/site" = "s"\n'
        )

    def dup_not_applicable(world: World) -> None:
        world.write_policy(
            POLICY_BASE.replace("[not_applicable]", '[not_applicable]\n"acme/tool-x" = "x"\n"acme/tool" = "x"')
        )

    result: list[Scenario] = []
    result += variant("base", _nothing)
    result += variant("no-gaps", no_gaps)
    result += variant("all-covered", all_good)
    result += variant("mixed-case", mixed_case)
    result += variant("ordering", order)
    result += variant("blanket-override", blanket)
    result += variant("blanket-ignored-producer", blanket_ignored)
    result += variant("archived-producer", _archived_producer)
    result += variant("ignored-producer", _ignored_producer)
    result += variant("pending-producer", _pending_producer)
    result += variant("producer-also-exempt", dup_not_applicable)
    result += variant("installer", _installer(INSTALLER))
    result += variant("installer-mixed", _installer(INSTALLER_MIXED))
    result += variant("installer-empty", _installer(""))
    result += variant("installer-absent", _installer(None))
    result += variant("installer-directory", _installer(None, directory=True))
    result += variant("installer-uncatalogued", _installer(INSTALLER, usr_in_catalog=False))
    result += variant("installer-symlinked-checkout", _usr_symlink)
    result += variant(
        "installer-not-utf8",
        _installer(
            b"\xff\xfe = 1",
        ),
        loose=True,
    )
    return result


def _policy_errors() -> list[Scenario]:
    base = POLICY_BASE

    def mutate(old: str, new: str) -> Callable[[World], None]:
        def setup(world: World) -> None:
            assert old in base, old
            world.write_policy(base.replace(old, new, 1))

        return setup

    def raw(text: str) -> Callable[[World], None]:
        def setup(world: World) -> None:
            world.write_policy(text)

        return setup

    def symlinked(world: World) -> None:
        real = world.policy_dir / "real.toml"
        real.write_text(POLICY_BASE, encoding="utf-8")
        world.policy_file.unlink()
        world.policy_file.symlink_to(real)

    def absent(world: World) -> None:
        world.policy_file.unlink()

    cases: list[tuple[str, Callable[[World], None], bool]] = [
        ("symlink", symlinked, False),
        ("absent", absent, True),
        ("syntax", raw("version = = 1\n"), True),
        (
            "missing-key",
            raw(POLICY_HEAD.replace('maintainer = "Acme Maintainer"\n', "") + "[producers]\n[not_applicable]\n"),
            False,
        ),
        ("extra-key", raw(POLICY_BASE + "\nextra = 1\n"), False),
        ("version", mutate("version = 1", "version = 2"), False),
        ("owners-empty", mutate('owners = ["acme", "other"]', "owners = []"), False),
        ("owners-types", mutate('owners = ["acme", "other"]', "owners = [1]"), False),
        ("owners-scalar", mutate('owners = ["acme", "other"]', 'owners = "acme"'), False),
        ("producers-table", raw(POLICY_HEAD.replace("[producers]", "") + "producers = 1\n[not_applicable]\n"), False),
        (
            "producer-key",
            mutate(
                '[producers."acme/dual-a".commands]',
                '[producers."acme/dual-a".commands]\n[producers."acme".commands]\n'
                'x = { exempt = "x" }\n[producers."acme/dual-a".commands.dummy]',
            ),
            False,
        ),
        (
            "producer-outside",
            mutate('[producers."other/helper".commands]', '[producers."stranger/helper".commands]'),
            False,
        ),
        ("producer-keys", mutate('upstream = "up/tool"', 'upstream = "up/tool"\nbogus = 1'), False),
        (
            "producer-no-commands",
            mutate(
                '[producers."acme/nocheckout".commands]\nnochk = { exempt = "never cloned" }',
                '[producers."acme/nocheckout"]\nupstream = "a/b"',
            ),
            False,
        ),
        (
            "commands-empty",
            mutate(
                '[producers."acme/nocheckout".commands]\nnochk = { exempt = "never cloned" }',
                '[producers."acme/nocheckout".commands]',
            ),
            False,
        ),
        ("sources-scalar", mutate('sources = ["acme/tool-fork", "other/tool-fork"]', 'sources = "x"'), False),
        ("sources-entry", mutate('sources = ["acme/tool-fork", "other/tool-fork"]', 'sources = ["nofork"]'), False),
        ("bin-scalar", mutate('upstream = "up/tool"', 'upstream = "up/tool"\nbin = "x"'), False),
        ("bin-entry", mutate('upstream = "up/tool"', 'upstream = "up/tool"\nbin = ["../x"]'), False),
        (
            "installer-absolute",
            mutate('upstream = "up/tool"', 'upstream = "up/tool"\ninstaller = "/etc/passwd"'),
            False,
        ),
        ("upstream-bad", mutate('upstream = "up/tool"', 'upstream = "uptool"'), False),
        ("upstream-multiline", mutate('upstream = "up/tool"', 'upstream = """up\n/tool"""'), False),
        ("command-name", mutate("tool-alt =", '"bad name" ='), False),
        (
            "command-keys",
            mutate(
                'tool-alt = { exempt = "companion", launcher_dir = ".alt/bin" }',
                'tool-alt = { exempt = "companion", bogus = 1 }',
            ),
            False,
        ),
        (
            "command-none",
            mutate(
                'tool-alt = { exempt = "companion", launcher_dir = ".alt/bin" }',
                'tool-alt = { launcher_dir = ".alt/bin" }',
            ),
            False,
        ),
        (
            "command-two",
            mutate(
                'tool-alt = { exempt = "companion", launcher_dir = ".alt/bin" }',
                'tool-alt = { exempt = "companion", gap = "x" }',
            ),
            False,
        ),
        (
            "command-not-table",
            mutate('tool-alt = { exempt = "companion", launcher_dir = ".alt/bin" }', 'tool-alt = "x"'),
            False,
        ),
        (
            "help-keys",
            mutate(
                'tool = { help = { source = "src/help.rs", test = "tests/help.rs" } }',
                'tool = { help = { source = "src/help.rs" } }',
            ),
            False,
        ),
        (
            "help-not-table",
            mutate('tool = { help = { source = "src/help.rs", test = "tests/help.rs" } }', 'tool = { help = "x" }'),
            False,
        ),
        (
            "help-path",
            mutate(
                'tool = { help = { source = "src/help.rs", test = "tests/help.rs" } }',
                'tool = { help = { source = "./src/help.rs", test = "tests/help.rs" } }',
            ),
            False,
        ),
        ("record-absolute", mutate('record = ".local/state/dl/tool-record"', 'record = "/abs"'), False),
        ("launcher-dotdot", mutate('launcher_dir = ".alt/bin"', 'launcher_dir = "a/../b"'), False),
        ("launcher-trailing", mutate('launcher_dir = ".alt/bin"', 'launcher_dir = ".alt/bin/"'), False),
        ("gap-empty", mutate('gap = "help is generated upstream"', 'gap = " "'), False),
        ("installed-from-bad", mutate('installed_from = "up/tool"', 'installed_from = "up"'), False),
        (
            "exempt-table",
            mutate(
                '[not_applicable]\n"acme/site" = "web application"\n"other/marketing" = "static site"',
                '[not_applicable]\n"acme/site" = 3',
            ),
            False,
        ),
        ("exempt-key", mutate('"acme/site" = "web application"', '"acmesite" = "web application"'), False),
        ("exempt-overlap", mutate("[not_applicable]", '[not_applicable]\n"acme/tool" = "overlap"'), False),
        ("maintainer-blank", mutate('maintainer = "Acme Maintainer"', 'maintainer = ""'), False),
        ("procedure-type", mutate('procedure = "https://example.test/procedure"', "procedure = 1"), False),
        (
            "manifest-path",
            mutate('install_manifest = ".local/state/sync/dl-owned.verified.json"', 'install_manifest = "../x"'),
            False,
        ),
    ]
    result: list[Scenario] = []
    for name, setup, loose in cases:
        result.append(Scenario(f"policy-error-{name}-coverage", ("tools", "coverage"), setup, loose))
        result.append(Scenario(f"policy-error-{name}-which", ("tools", "which", "tool", "--json"), setup, loose))
    return result


def _catalog_errors() -> list[Scenario]:
    def raw(text: str) -> Callable[[World], None]:
        def setup(world: World) -> None:
            world.catalog.write_text(text.format(work=world.work), encoding="utf-8")

        return setup

    def absent(world: World) -> None:
        world.catalog.unlink()

    header = 'version = 4\n[workspace]\nroot = "{work}"\npersonal_owner = "acme"\n'
    cases = [
        ("absent", absent, True),
        ("syntax", raw("version = = 4"), True),
        ("version", raw("version = 9\n"), False),
        ("no-workspace", raw('version = 4\n[repos.acme]\ntool = ["tool"]\n'), False),
        ("unknown-tag", raw(header + '[repos.acme]\ntool = ["tool", "bogus"]\n'), False),
        ("no-primary", raw(header + '[repos.acme]\ntool = ["rust"]\n'), False),
        ("duplicate-tag", raw(header + '[repos.acme]\ntool = ["tool", "tool"]\n'), False),
        ("no-repos", raw(header), False),
        (
            "relative-root",
            raw(
                'version = 4\n[workspace]\nroot = "relative"\npersonal_owner = "acme"\n[repos.acme]\ntool = ["tool"]\n'
            ),
            False,
        ),
    ]
    result: list[Scenario] = []
    for name, setup, loose in cases:
        result.append(Scenario(f"catalog-error-{name}-coverage", ("tools", "coverage"), setup, loose))
        result.append(Scenario(f"catalog-error-{name}-which", ("tools", "which", "tool"), setup, loose))
    return result


def scenarios() -> list[Scenario]:
    return [*_which_scenarios(), *_coverage_scenarios(), *_policy_errors(), *_catalog_errors()]


_DETAIL = re.compile(r"(cannot read [^\n]*?: ).*")


def mask(text: str) -> str:
    return _DETAIL.sub(r"\1<detail>", text)


def matches(expected: Mapping[str, object], actual: Mapping[str, object], loose: bool) -> bool:
    if not loose:
        return expected == actual
    if expected["exit"] != actual["exit"] or mask(str(expected["stdout"])) != mask(str(actual["stdout"])):
        return False
    first, second = mask(str(expected["stderr"])), mask(str(actual["stderr"]))
    return first == second or (first.startswith("repomod:") and second.startswith("repomod:"))


def expand(world: World, scenario: Scenario) -> tuple[str, ...]:
    values = {"root": str(world.root), "home": str(world.home), "bin": str(world.bin)}
    return tuple(entry.format(**values) for entry in scenario.path)
