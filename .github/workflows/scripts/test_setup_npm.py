import importlib.util
import tempfile
from pathlib import Path

spec = importlib.util.spec_from_file_location("setup_npm", Path(__file__).with_name("setup-npm.py"))
setup = importlib.util.module_from_spec(spec)
spec.loader.exec_module(setup)


def main() -> None:
    version, integrity = setup.pins(setup.DOCKERFILE.read_text())
    assert version.count(".") == 2, version
    assert integrity.startswith("sha512-"), integrity
    try:
        setup.pins("ARG NPM_VERSION=1.2.3\n")
    except ValueError:
        pass
    else:
        raise AssertionError("accepted a Dockerfile without an npm integrity")
    with tempfile.TemporaryDirectory() as directory:
        root = Path(directory)
        launcher = setup.write_launcher(root / "npm", root / "bin")
        assert launcher.read_text() == f'#!/bin/sh\nexec node "{root}/npm/bin/npm-cli.js" "$@"\n'
        assert launcher.stat().st_mode & 0o111


if __name__ == "__main__":
    main()
