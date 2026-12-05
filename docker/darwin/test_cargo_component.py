import hashlib
import importlib
import json
import os
import subprocess
import tarfile
from pathlib import Path

import pytest

ORIGINAL_SHA256 = "e3eec6793e18cbf48369008aa87778799af14ac7afa43f30e2f07ecd8f41f9b6"
COMPONENT = "cargo-nightly-aarch64-apple-darwin"
BINARY = f"{COMPONENT}/cargo/bin/cargo"
PACKAGER = Path(__file__).resolve().parent.parent / "musl" / "package-cargo-component.sh"


@pytest.fixture
def inputs() -> tuple[Path, Path, Path]:
    names = ("STUFF_DARWIN_ORIGINAL", "STUFF_DARWIN_PROVIDERS", "STUFF_CMAKE_SOURCE")
    values = [os.environ.get(name) for name in names]
    if any(value is None for value in values):
        pytest.skip("native Cargo component inputs are not configured")
    archive, prefix, cmake = (Path(value) for value in values if value is not None)
    assert hashlib.sha256(archive.read_bytes()).hexdigest() == ORIGINAL_SHA256
    return archive, prefix, cmake


def package(
    archive: Path, prefix: Path, candidate: Path, output: Path, scratch: Path,
) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        ["sh", str(PACKAGER), str(archive), ORIGINAL_SHA256, str(candidate), str(output), str(prefix)],
        env={**os.environ, "TMPDIR": str(scratch)}, text=True, capture_output=True, timeout=180, check=False,
    )


def distribution_cargo(archive: Path, path: Path) -> None:
    with tarfile.open(archive) as source:
        file = source.extractfile(BINARY)
        assert file is not None
        path.write_bytes(file.read())
    path.chmod(0o755)


def fixture_cargo(
    original: Path, output: Path, target: str, *, dynamic_curl: bool = False,
    alternate_ssl: bool = False, missing_marker: bool = False, alternate_symbol: bool = False,
) -> None:
    version = subprocess.run([str(original), "-Vv"], text=True, capture_output=True, check=True, timeout=30).stdout
    lines = [line for line in version.splitlines() if not line.startswith(("libcurl:", "ssl:"))]
    lines.append("libcurl: 8.23.0 (ssl:rustls-ffi/0.15.7/rustls/0.23.46/graviola)")
    if alternate_ssl:
        lines.append("ssl: OpenSSL 3.0")
    body = json.dumps("\n".join(lines) + "\n")
    declaration = "extern const char *curl_version(void);" if dynamic_curl else ""
    call = "if (!curl_version()) return 1;" if dynamic_curl else ""
    source = output.with_suffix(".c")
    markers = (
        "void rustls_graviola_sha256(void) {} void rustls_graviola_sha256_new(void) {} "
        "void libssh2_graviola_backend(void) {} void libssh2_graviola_ed25519_sign(void) {}"
    )
    if missing_marker:
        markers = markers.replace("void libssh2_graviola_backend(void) {}", "")
    if alternate_symbol:
        markers += " void SSL_library_init(void) {}"
    source.write_text(
        f"#include <stdio.h>\n{declaration}\n{markers}\nint main(void) {{ {call} fputs({body}, stdout); }}\n"
    )
    command = ["clang", "-target", target, str(source), "-o", str(output)]
    if dynamic_curl:
        command.append("-lcurl")
    subprocess.run(command, check=True, timeout=30)


def archive_contents(path: Path) -> dict[str, tuple[bytes, str, int, bytes | None]]:
    result = {}
    with tarfile.open(path, "r|xz") as archive:
        for member in archive:
            assert member.name not in result
            digest = None
            if member.isfile():
                file = archive.extractfile(member)
                assert file is not None
                digest = hashlib.sha256(file.read()).digest()
            result[member.name] = (member.type, member.linkname, member.mode, digest)
    return result


def assert_only_cargo_changed(original: Path, packaged: Path, candidate: Path) -> None:
    before = archive_contents(original)
    after = archive_contents(packaged)
    assert before.keys() == after.keys()
    for name, (kind, link, mode, digest) in before.items():
        if name == BINARY:
            digest = hashlib.sha256(candidate.read_bytes()).digest()
        assert after[name] == (kind, link, mode, digest)


def install_like_cmake(archive: Path, candidate: Path, cmake: Path, tmp_path: Path, monkeypatch) -> None:
    monkeypatch.syspath_prepend(str(cmake))
    safe_extract = importlib.import_module("buildsys.inputs").safe_extract
    extracted = safe_extract(archive, tmp_path / "extracted")
    entries = list(extracted.iterdir())
    assert len(entries) == 1
    assert entries[0].is_dir()
    installation = tmp_path / "installed"
    subprocess.run(
        [str(entries[0] / "install.sh"), f"--prefix={installation}", "--disable-ldconfig"],
        cwd=entries[0], env={**os.environ, "TMPDIR": str(tmp_path)}, check=True, timeout=180,
    )
    assert (installation / "bin" / "cargo").read_bytes() == candidate.read_bytes()


def test_native_fixture_repackages_and_rejects_bad_inputs(inputs, tmp_path: Path, monkeypatch) -> None:
    original, prefix, cmake = inputs
    bootstrap = tmp_path / "distribution-cargo"
    distribution_cargo(original, bootstrap)
    candidate = tmp_path / "fixture-cargo"
    fixture_cargo(bootstrap, candidate, "arm64-apple-macos11")
    first = tmp_path / "first.tar.xz"
    second = tmp_path / "second.tar.xz"
    for output in (first, second):
        result = package(original, prefix, candidate, output, tmp_path)
        assert result.returncode == 0, result.stderr
        assert output.stat().st_mode & 0o777 == 0o644
    assert first.read_bytes() == second.read_bytes()
    assert_only_cargo_changed(original, first, candidate)
    install_like_cmake(first, candidate, cmake, tmp_path, monkeypatch)
    stripped = tmp_path / "fixture-stripped"
    stripped.write_bytes(candidate.read_bytes())
    stripped.chmod(0o755)
    subprocess.run(["strip", "-u", "-r", str(stripped)], check=True, timeout=30)
    stripped_archive = tmp_path / "stripped.tar.xz"
    result = package(original, prefix, stripped, stripped_archive, tmp_path)
    assert result.returncode == 0, result.stderr
    assert "Cargo static markers are stripped" in result.stderr
    assert_only_cargo_changed(original, stripped_archive, stripped)

    directory = tmp_path / "output-directory"
    directory.mkdir()
    result = package(original, prefix, candidate, directory, tmp_path)
    assert result.returncode != 0
    assert "Cargo component output is a directory" in result.stderr
    assert not list(directory.iterdir())

    output = tmp_path / "existing.tar.xz"
    output.write_bytes(b"keep")
    result = package(original, prefix, bootstrap, output, tmp_path)
    assert result.returncode != 0
    assert "Cargo has a non-system or provider dependency" in result.stderr
    assert output.read_bytes() == b"keep"
    result = subprocess.run(
        ["sh", str(PACKAGER), str(original), "0" * 64, str(candidate), str(output), str(prefix)],
        env={**os.environ, "TMPDIR": str(tmp_path)}, text=True, capture_output=True, timeout=180, check=False,
    )
    assert result.returncode != 0
    assert "Darwin Cargo archive checksum mismatch" in result.stderr
    assert output.read_bytes() == b"keep"
    for target, dynamic_curl in (
        ("x86_64-apple-macos11", False), ("arm64-apple-macos12", False), ("arm64-apple-macos11", True),
    ):
        bad = tmp_path / f"bad-{target}-{dynamic_curl}"
        fixture_cargo(bootstrap, bad, target, dynamic_curl=dynamic_curl)
        result = package(original, prefix, bad, output, tmp_path)
        assert result.returncode != 0
        if target.startswith("x86_64"):
            assert "Cargo does not contain arm64 code" in result.stderr
        elif dynamic_curl:
            assert "Cargo has a non-system or provider dependency" in result.stderr
        else:
            assert "Cargo does not target macOS 11" in result.stderr
        assert output.read_bytes() == b"keep"
    for name, options, expected in (
        ("alternate", {"alternate_ssl": True}, "Cargo reports an alternate crypto provider"),
        ("marker", {"missing_marker": True}, "Cargo lacks static provider marker"),
        ("openssl-symbol", {"alternate_symbol": True}, "Cargo defines an alternate crypto provider symbol"),
    ):
        bad = tmp_path / name
        fixture_cargo(bootstrap, bad, "arm64-apple-macos11", **options)
        result = package(original, prefix, bad, output, tmp_path)
        assert result.returncode != 0
        assert expected in result.stderr
        assert output.read_bytes() == b"keep"


def test_real_cargo_installs_like_cmake(inputs, tmp_path: Path, monkeypatch) -> None:
    candidate_path = os.environ.get("STUFF_DARWIN_CARGO_CANDIDATE")
    if candidate_path is None or candidate_path == "":
        pytest.skip("rebuilt Cargo is not configured")
    original, prefix, cmake = inputs
    candidate = Path(candidate_path)
    output = tmp_path / "cargo.tar.xz"
    result = package(original, prefix, candidate, output, tmp_path)
    assert result.returncode == 0, result.stderr
    again = tmp_path / "cargo-again.tar.xz"
    repeated = package(original, prefix, candidate, again, tmp_path)
    assert repeated.returncode == 0, repeated.stderr
    assert output.read_bytes() == again.read_bytes()
    assert_only_cargo_changed(original, output, candidate)
    install_like_cmake(output, candidate, cmake, tmp_path, monkeypatch)
