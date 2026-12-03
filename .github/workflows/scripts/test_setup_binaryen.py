import hashlib
import importlib.util
import io
import tarfile
import tempfile
from pathlib import Path

spec = importlib.util.spec_from_file_location("setup_binaryen", Path(__file__).with_name("setup-binaryen.py"))
setup = importlib.util.module_from_spec(spec)
spec.loader.exec_module(setup)


def main() -> None:
    buffer = io.BytesIO()
    with tarfile.open(fileobj=buffer, mode="w:gz") as tar:
        binary = b"binaryen"
        entry = tarfile.TarInfo("binaryen-version_133/bin/wasm-opt")
        entry.size = len(binary)
        tar.addfile(entry, io.BytesIO(binary))
    archive = buffer.getvalue()
    with tempfile.TemporaryDirectory() as directory:
        root = Path(directory)
        github_path = root / "path"
        setup.SHA256 = hashlib.sha256(archive).hexdigest()
        try:
            setup.install(archive + b"changed", root, github_path)
        except ValueError:
            pass
        else:
            raise AssertionError("accepted a corrupt archive")
        assert not github_path.exists()
        setup.install(archive, root, github_path)
        assert (root / "binaryen-version_133/bin/wasm-opt").read_bytes() == binary
        assert github_path.read_text() == f"{root}/binaryen-version_133/bin\n"


if __name__ == "__main__":
    main()
