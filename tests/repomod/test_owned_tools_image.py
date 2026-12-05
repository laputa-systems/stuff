from __future__ import annotations

import json
import re
import tomllib
from pathlib import Path

import pytest

from repomod import owned_tools_image, paths
from repomod.rules import tools_lock

LOCK_PATH = owned_tools_image.LOCK_PATH
BOOTSTRAP_DIR = owned_tools_image.BOOTSTRAP_DIR
IMAGE_POLICY_PATH = owned_tools_image.IMAGE_POLICY_PATH
DOCKERFILE_PATH = owned_tools_image.DOCKERFILE_PATH
MUSL_TOOLCHAIN_PATH = paths.POLICY / "musl-toolchain.toml"


def _dockerfile() -> str:
    return owned_tools_image.dockerfile_text()


def _stages(dockerfile: str) -> list[list[str]]:
    stages: list[list[str]] = []
    for line in dockerfile.splitlines():
        if line.startswith("FROM "):
            stages.append([line])
        elif stages and line.strip():
            stages[-1].append(line)
    return stages


def test_shipped_lock_matches_policy() -> None:
    assert LOCK_PATH.read_text(encoding="utf-8") == owned_tools_image.render_lock()


def test_shipped_lock_is_schema_one_with_image_tools() -> None:
    document = json.loads(LOCK_PATH.read_text(encoding="utf-8"))
    assert document["schema"] == 1
    assert sorted(document["tools"]) == owned_tools_image.lock_tools()
    approved = tools_lock._load_policy()
    for tool in document["tools"]:
        assert document["tools"][tool] == approved[tool]


def test_shipped_bootstrap_copies_match_vendored_shims() -> None:
    sources = owned_tools_image.bootstrap_sources()
    shipped = {
        path.name: path.read_text(encoding="utf-8")
        for path in sorted(BOOTSTRAP_DIR.iterdir())
        if path.is_file()
    }
    assert shipped == sources


def test_bootstrap_dir_has_no_stray_files() -> None:
    assert {path.name for path in BOOTSTRAP_DIR.iterdir()} == set(
        owned_tools_image.bootstrap_sources()
    )


def test_drift_reports_lock_and_bootstrap_changes(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    monkeypatch.setattr(owned_tools_image, "LOCK_PATH", tmp_path / "tools.lock.json")
    monkeypatch.setattr(owned_tools_image, "BOOTSTRAP_DIR", tmp_path / "bootstrap")
    (tmp_path / "tools.lock.json").write_text("{}\n", encoding="utf-8")
    (tmp_path / "bootstrap").mkdir()
    problems = owned_tools_image.drift()
    assert any("tools.lock.json" in problem for problem in problems)
    assert any("buildlib-run" in problem for problem in problems)
    assert any("python.lock" in problem for problem in problems)


def test_image_policy_records_repository_tools_and_digest() -> None:
    policy = owned_tools_image.image_policy()
    assert policy["version"] == 1
    assert policy["reference"] == "oci.17166969.xyz/owned-tools"
    digest = policy["digest"]
    assert digest == "" or re.fullmatch(r"sha256:[0-9a-f]{64}", str(digest))
    assert policy["tools"] == owned_tools_image.image_tools()


def test_shipped_package_map_covers_only_image_tools() -> None:
    packages = owned_tools_image.package_map()
    assert set(packages) == {"apk"}
    tools = set(owned_tools_image.image_tools())
    apk = packages["apk"]
    assert apk
    assert set(apk.values()) <= tools
    for package in apk:
        assert "python" not in package.casefold()
        assert not package.removeprefix("^").endswith(("-dev", "-doc"))
    for expected in ("cmake", "git", "ripgrep", "fd", "jaq", "meson",
                     "ninja-build", "samurai", "clang", "lld", "llvm",
                     "mold", "ffmpeg"):
        assert expected in apk
    assert apk["ffmpeg"] == "ffmpeg-runtime"
    assert apk["git"] == "git"
    assert apk["ccache"] == apk["sccache"] == "kache"
    assert apk["ripgrep"] == "rg"
    assert apk["meson"] == apk["ninja"] == apk["ninja-build"] == apk["samurai"] == "gluon"
    assert apk["clang"] == apk["lld"] == apk["llvm"] == "llvm"
    assert apk["openssh-client"] == apk["openssh-client-default"] == apk["openssh-keygen"] == "ssh"
    for server_package in ("openssh", "openssh-server", "openssh-sftp-server"):
        assert server_package not in apk


def _policy_dir(tmp_path: Path, monkeypatch: pytest.MonkeyPatch, packages: str) -> None:
    policy = tmp_path / "policy"
    policy.mkdir()
    (policy / "tools-lock.toml").write_text("version = 1\n\n[tools]\n", encoding="utf-8")
    (policy / "owned-tools-image.toml").write_text(
        'version = 1\nreference = "oci.example/owned-tools"\n'
        'digest = "sha256:' + "0" * 64 + '"\ntools = []\n\n' + packages,
        encoding="utf-8",
    )
    monkeypatch.setattr(paths, "POLICY", policy)


def test_package_map_rejects_unknown_tool(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    _policy_dir(tmp_path, monkeypatch, '[packages.apk]\ngit = "not-a-tool"\n')
    with pytest.raises(ValueError, match="not an owned-tools image tool"):
        owned_tools_image.package_map()


def test_package_map_rejects_bad_pattern(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    _policy_dir(tmp_path, monkeypatch, '[packages.apk]\n"^clang[(" = "llvm"\n')
    with pytest.raises(ValueError, match="not a valid package pattern"):
        owned_tools_image.package_map()


def test_package_map_rejects_unknown_manager(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    _policy_dir(tmp_path, monkeypatch, '[packages.pkg]\ngit = "git"\n')
    with pytest.raises(ValueError, match="unknown manager"):
        owned_tools_image.package_map()


def test_package_map_rejects_duplicate_manager(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    _policy_dir(
        tmp_path, monkeypatch,
        '[packages."apt-get"]\n\n[packages.apt]\n',
    )
    with pytest.raises(ValueError, match="more than once"):
        owned_tools_image.package_map()


def test_dockerfile_base_matches_musl_policy() -> None:
    toolchain = tomllib.loads(MUSL_TOOLCHAIN_PATH.read_text(encoding="utf-8"))
    stable = toolchain["channels"]["stable"]
    dockerfile = _dockerfile()
    assert f"FROM {stable['image']}@{stable['index_digest']} AS fetch" in dockerfile


def test_published_tree_is_the_tree_the_stack_smoke_passed() -> None:
    image = tomllib.loads(MUSL_TOOLCHAIN_PATH.read_text(encoding="utf-8"))["image"]
    dockerfile = _dockerfile()
    preamble = dockerfile.split("\nFROM ", 1)[0].splitlines()
    assert [line for line in preamble if not line.startswith("#")] == ["ARG TOOLS_TREE=fetch"]
    stages = _stages(dockerfile)
    assert ["FROM ${TOOLS_TREE} AS tree"] in stages
    smoke = next(stage for stage in stages if stage[0].endswith(" AS stack-smoke"))
    assert smoke[0] == f"FROM {image['reference']}@{image['digest']} AS stack-smoke"
    run = smoke.index("RUN --mount=type=bind,from=tree,source=/opt/laputa,target=/opt/laputa \\")
    assert smoke[run + 1] == "    env -i HOME=/root sh /stack-smoke.sh"
    assert smoke[run + 2:] == ["COPY --from=tree /opt/laputa /opt/laputa"]
    assert stages[-1] == ["FROM scratch", "COPY --from=stack-smoke /opt/laputa /opt/laputa"]


def test_stack_smoke_leaves_only_the_candidate_toolchain() -> None:
    smoke = next(stage for stage in _stages(_dockerfile()) if stage[0].endswith(" AS stack-smoke"))
    assert smoke[1:3] == ["RUN rm -rf /opt/llvm-musl /opt/mold \\", "    && apk del --no-network git"]
    script = (owned_tools_image.IMAGE_DIR / "stack-smoke.sh").read_text(encoding="utf-8")
    assert "for tool in git clang mold ld.mold llvm-ar llvm-readelf kache jaq; do" in script


def test_dockerfile_installs_policy_tools() -> None:
    tools = " ".join(owned_tools_image.image_tools())
    assert f"for tool in {tools}; do \\" in _dockerfile()


def test_dockerfile_apk_pins_match_musl_policy() -> None:
    toolchain = tomllib.loads(MUSL_TOOLCHAIN_PATH.read_text(encoding="utf-8"))
    packages = toolchain["channels"]["stable"]["packages"]
    dockerfile = _dockerfile()
    pinned = dict(re.findall(r"^\s+([a-z0-9-]+)=([0-9][^\s\\]*)\s*\\?$", dockerfile, re.MULTILINE))
    assert set(pinned) == {"curl", "ca-certificates", "tar", "xz"}
    for package, version in pinned.items():
        for arch in ("aarch64", "x86_64"):
            assert packages[arch][package] == version, (package, arch)


def test_lock_carries_install_companions_beside_image_tools() -> None:
    tools = owned_tools_image.image_tools()
    locked = owned_tools_image.lock_tools()
    assert "kache" in tools
    assert "kache-engine" not in tools
    assert "kache-engine" in locked
    assert set(tools) < set(locked)
    approved = tools_lock._load_policy()
    assert approved["kache"]["tag"] == approved["kache-engine"]["tag"]


def test_lock_tools_rejects_companion_without_musl_assets(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    approved = tools_lock._load_policy()
    without_engine = {name: entry for name, entry in approved.items() if name != "kache-engine"}
    monkeypatch.setattr(tools_lock, "_load_policy", lambda: without_engine)
    with pytest.raises(ValueError, match="kache-engine has no approved musl asset"):
        owned_tools_image.lock_tools()


def test_image_smoke_checks_kache_pairing_and_https_git() -> None:
    dockerfile = _dockerfile()
    for check in (
        "/opt/laputa/bin/kache --version",
        "/opt/laputa/bin/kache-engine --version",
        '"$(readlink -f /opt/laputa/bin/kache-engine)" = /opt/laputa/kache/kache-engine',
        "/opt/laputa/bin/git ls-remote https://",
    ):
        assert check in dockerfile


def test_image_ships_ssh_client_and_oxish_server_with_smoke_checks() -> None:
    assert {"ssh", "oxish"} <= set(owned_tools_image.image_tools())
    dockerfile = _dockerfile()
    for check in (
        "/opt/laputa/bin/ssh -V",
        "/opt/laputa/bin/ssh-keygen -q -t ed25519",
        "/opt/laputa/bin/oxish-server --help",
        "/opt/laputa/bin/oxish-keygen --help",
    ):
        assert check in dockerfile
