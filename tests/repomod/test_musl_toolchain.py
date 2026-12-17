from __future__ import annotations

import re
from pathlib import Path

import pytest

from repomod.rules import musl_toolchain as musl

STABLE_INDEX = "sha256:" + "1" * 64
STABLE_AMD64 = "sha256:" + "2" * 64
STABLE_ARM64 = "sha256:" + "3" * 64


def lock_source(
    stable_musl: str = "1.2.6-r3",
    stable_index: str = STABLE_INDEX,
    stable_amd64: str = STABLE_AMD64,
    stable_arm64: str = STABLE_ARM64,
) -> str:
    return f"""version = 1

[upstream]
version = "1.2.6"
released = "2026-03-20"

[channels.stable]
branch = "3.24"
image = "alpine:3.24.2"
index_digest = "{stable_index}"
release = "3.24.2"

[channels.stable.manifests]
amd64 = "{stable_amd64}"
arm64 = "{stable_arm64}"

[channels.stable.packages.x86_64]
bash = "5.3.9-r1"
musl = "{stable_musl}"
musl-dev = "{stable_musl}"

[channels.stable.packages.aarch64]
bash = "5.3.9-r1"
musl = "{stable_musl}"
musl-dev = "{stable_musl}"

[toolchain]
llvm_version = "23.1.0-rc2"
llvm_release = "6eb5fb9"
mold_version = "3.0.0"
mold_release = "cfb4aab"
rustup_version = "1.29.1"
musl_sha256 = "d585fd3b613c66151fc3249e8ed44f77020cb5e6c1e635a616d3f9f82460512a"

[toolchain.archives.llvm.x86_64]
url = "https://example.invalid/llvm-x86_64.tar.xz"
sha256 = "{'a' * 64}"

[toolchain.archives.llvm.aarch64]
url = "https://example.invalid/llvm-aarch64.tar.xz"
sha256 = "{'b' * 64}"

[toolchain.archives.mold.x86_64]
url = "https://example.invalid/mold-x86_64.tar.gz"
sha256 = "{'c' * 64}"

[toolchain.archives.mold.aarch64]
url = "https://example.invalid/mold-aarch64.tar.gz"
sha256 = "{'d' * 64}"

[toolchain.archives.rustup.x86_64]
url = "https://example.invalid/rustup-init-x86_64"
sha256 = "{'e' * 64}"

[toolchain.archives.rustup.aarch64]
url = "https://example.invalid/rustup-init-aarch64"
sha256 = "{'f' * 64}"

[adapters."laputa-systems/zzz"]
kind = "zzz"
zig_version = "0.16.0"
zig_archive_sha256 = "{'0' * 64}"
"""


def write_lock(tmp_path: Path, source: str | None = None) -> Path:
    path = tmp_path / "musl-toolchain.toml"
    path.write_text(lock_source() if source is None else source, encoding="utf-8")
    return path


def test_seed_lock_loads_and_round_trips() -> None:
    lock = musl.load_musl_toolchain()

    assert lock.upstream_version == "1.2.6"
    assert set(lock.channels) == {"stable"}
    assert lock.channels["stable"].packages["x86_64"]["musl"] == "1.2.6-r3"
    assert lock.adapters["laputa-systems/zzz"].zig_version == "0.17.1"
    assert lock.image is not None
    assert lock.image.reference == "ghcr.io/joshuarli/musl-toolchain"
    assert lock.image.digest == "sha256:c0219cb1f54adf5f28879ca646b21363ef2a0aefcd0b5d08654712ef061454c6"
    assert musl._parse_musl_toolchain(musl.render_musl_toolchain(lock)) == lock


def test_fixture_lock_renders_identically(tmp_path: Path) -> None:
    path = write_lock(tmp_path)

    lock = musl.load_musl_toolchain(path)

    assert musl.render_musl_toolchain(lock) == path.read_text(encoding="utf-8")


@pytest.mark.parametrize(
    ("digest", "message"),
    [
        ("sha256:" + "g" * 64, "must be a sha256: digest"),
        ("sha256:" + "1" * 63, "must be a sha256: digest"),
        ("sha256:" + "1" * 65, "must be a sha256: digest"),
    ],
)
def test_lock_rejects_a_malformed_digest(
    tmp_path: Path, digest: str, message: str
) -> None:
    path = write_lock(tmp_path, lock_source(stable_index=digest))

    with pytest.raises(ValueError, match=message):
        musl.load_musl_toolchain(path)


def test_lock_rejects_a_malformed_manifest_digest(tmp_path: Path) -> None:
    path = write_lock(tmp_path, lock_source(stable_arm64="sha256:not-a-digest"))

    with pytest.raises(ValueError, match=r"channels\.stable\.manifests\.arm64"):
        musl.load_musl_toolchain(path)


def test_lock_rejects_mismatched_musl_versions(tmp_path: Path) -> None:
    source = lock_source().replace(
        '[channels.stable.packages.x86_64]\nbash = "5.3.9-r1"\nmusl = "1.2.6-r3"\nmusl-dev = "1.2.6-r3"',
        '[channels.stable.packages.x86_64]\nbash = "5.3.9-r1"\nmusl = "1.2.6-r3"\nmusl-dev = "1.2.6-r4"',
    )
    path = write_lock(tmp_path, source)

    with pytest.raises(ValueError, match=r"pins musl 1\.2\.6-r3 but musl-dev 1\.2\.6-r4"):
        musl.load_musl_toolchain(path)


def test_lock_rejects_upstream_mismatch(tmp_path: Path) -> None:
    path = write_lock(tmp_path, lock_source(stable_musl="1.2.5-r3"))

    with pytest.raises(ValueError, match=r"does not match upstream musl 1\.2\.6"):
        musl.load_musl_toolchain(path)


def test_lock_rejects_an_edge_channel(tmp_path: Path) -> None:
    stable = re.search(r"\[channels\.stable\]\n.*?(?=\[toolchain\]\n)", lock_source(), re.DOTALL)
    assert stable is not None
    edge = stable.group(0).replace("channels.stable", "channels.edge").replace('branch = "3.24"', 'branch = "edge"')
    path = write_lock(tmp_path, lock_source().replace("[toolchain]\n", edge + "[toolchain]\n", 1))

    with pytest.raises(ValueError, match=r"channels has unknown keys: edge"):
        musl.load_musl_toolchain(path)


def test_lock_rejects_an_adapter_channel(tmp_path: Path) -> None:
    adapter = '[adapters."acme/node-build"]\nkind = "node-build"\nworkflow = "build.yml"\nchannel = "stable"\n'
    source = lock_source() + "\n" + adapter
    path = write_lock(tmp_path, source)

    with pytest.raises(ValueError, match=r"has unknown keys: channel"):
        musl.load_musl_toolchain(path)


def test_lock_rejects_an_unsupported_adapter_kind(tmp_path: Path) -> None:
    path = write_lock(
        tmp_path,
        lock_source().replace('kind = "zzz"', 'kind = "unknown"'),
    )

    with pytest.raises(ValueError, match=r"adapters\.laputa-systems/zzz\.kind must be one of"):
        musl.load_musl_toolchain(path)


def test_lock_rejects_an_unverified_archive(tmp_path: Path) -> None:
    path = write_lock(
        tmp_path,
        lock_source().replace(f"sha256 = \"{'a' * 64}\"", 'sha256 = "not-a-checksum"'),
    )

    with pytest.raises(ValueError, match="must be a 64-hex sha256 checksum"):
        musl.load_musl_toolchain(path)


def test_lock_rejects_an_adapter_path_escape(tmp_path: Path) -> None:
    path = write_lock(
        tmp_path,
        lock_source().replace(
            'zig_version = "0.16.0"',
            'zig_version = "0.16.0"\nworkflow = "../escape.yml"',
        ),
    )

    with pytest.raises(ValueError, match="must be a repository-relative path"):
        musl.load_musl_toolchain(path)
