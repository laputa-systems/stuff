import importlib.util
import os
import tarfile
from pathlib import Path

script = Path(__file__).with_name("archive-cargo-component.py")
spec = importlib.util.spec_from_file_location("component_archive", script)
assert spec is not None
assert spec.loader is not None
archiver = importlib.util.module_from_spec(spec)
spec.loader.exec_module(archiver)


def test_archive_normalizes_metadata_and_preserves_tree(tmp_path: Path, monkeypatch) -> None:
    component = tmp_path / "cargo-nightly-aarch64-apple-darwin"
    binary = component / "cargo" / "bin" / "cargo"
    binary.parent.mkdir(parents=True)
    binary.write_bytes(b"executable")
    binary.chmod(0o755)
    (binary.parent / "alias").symlink_to("cargo")
    first = tmp_path / "first.tar"
    second = tmp_path / "second.tar"
    monkeypatch.setattr("sys.argv", ["archive-cargo-component", str(component), str(first)])
    archiver.main()
    os.utime(binary, (1_000_000, 1_000_000))
    monkeypatch.setattr("sys.argv", ["archive-cargo-component", str(component), str(second)])
    archiver.main()
    assert first.read_bytes() == second.read_bytes()
    with tarfile.open(first) as archive:
        entries = archive.getmembers()
        assert all((entry.uid, entry.gid, entry.mtime) == (0, 0, 0) for entry in entries)
        assert archive.getmember(f"{component.name}/cargo/bin/cargo").mode == 0o755
        assert archive.getmember(f"{component.name}/cargo/bin/alias").linkname == "cargo"
