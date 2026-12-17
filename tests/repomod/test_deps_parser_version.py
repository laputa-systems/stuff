from __future__ import annotations

import hashlib
import json
from pathlib import Path

import pytest
from fix_helpers import git

from repomod.catalog import load_catalog
from repomod.dependencies import commands, snapshot

ADAPTER_OUTPUT = {
    11: "54818ec1b2b7e75da47747498a1054fdceb3ab1dc63b5bb5785d79816c6aef16",
}
COMMAND_OUTPUT = {
    11: "68129012fbf3a609d86afdaa634627ca43ba69f61deb80ab398734821dba4393",
}

FILES = {
    "Cargo.toml": (
        '[package]\nname = "demo"\nversion = "0.1.0"\nedition = "2024"\n\n'
        '[dependencies]\nserde = "1"\n'
    ),
    "Cargo.lock": (
        "version = 4\n\n"
        '[[package]]\nname = "demo"\nversion = "0.1.0"\ndependencies = ["serde"]\n\n'
        '[[package]]\nname = "serde"\nversion = "1.0.228"\n'
        'source = "registry+https://github.com/rust-lang/crates.io-index"\n'
        'checksum = "' + "0" * 64 + '"\n'
    ),
    "pyproject.toml": '[project]\nname = "tool"\nversion = "0.1.0"\ndependencies = ["requests>=2.32"]\n',
    "package.json": '{"name": "web", "private": true, "devDependencies": {"typescript": "5.9.3"}}\n',
    ".github/workflows/ci.yml": (
        "on: push\njobs:\n  test:\n    runs-on: ubuntu-26.04-arm\n    steps:\n"
        "      - uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1\n"
        "      - run: cargo test --locked && rsync -a out/ dist/\n"
    ),
    "Dockerfile": "FROM alpine:3.24.2\nRUN apk add --no-cache curl && curl -fsS https://example.invalid/x | tee x\n",
    "Makefile": (
        "release:\n"
        '\tRUSTFLAGS="$(if $(findstring -linux-musl,$(TARGET)),'
        '-C link-arg=-fuse-ld=mold,$(RUSTFLAGS))" cargo build\n'
        "check:\n"
        "\t@{ echo 'x' >&2; exit 1; }; if [ -n \"$(VAR)\" ]; then \\\n"
        "\t\tprintf '%s\\n' \"$(VAR)\"; fi\n"
    ),
    "scripts/build.sh": (
        "#!/bin/sh\n"
        "if command -v shasum >/dev/null 2>&1; then\n"
        "    hash() { shasum -a 256 \"$1\" | cut -d ' ' -f 1; }\n"
        "fi\n"
        "cat <<EOF\nignored text\nEOF\n"
        "make release | tee build.log\n"
    ),
}


def _extraction_digest(tmp_path: Path) -> str:
    root = tmp_path / "fleet"
    checkout = root / "demo"
    for relative, content in FILES.items():
        path = checkout / relative
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(content, encoding="utf-8")
    git("init", "--initial-branch=main", str(checkout))
    git("add", "-A", cwd=checkout)
    git("commit", "-m", "fixture", cwd=checkout)
    git("remote", "add", "origin", "https://github.com/acme/demo.git", cwd=checkout)
    git("update-ref", "refs/remotes/origin/main", "HEAD", cwd=checkout)
    git("symbolic-ref", "refs/remotes/origin/HEAD", "refs/remotes/origin/main", cwd=checkout)
    catalog_path = tmp_path / "catalog.toml"
    catalog_path.write_text(
        'version = 1\n\n[workspace]\nroot = "~/repos"\npersonal_owner = "acme"\n\n'
        '[repos."acme"]\ndemo = ["tool"]\n',
        encoding="utf-8",
    )
    catalog = load_catalog(catalog_path, {"HOME": str(tmp_path), "REPOMOD_ROOT": str(root)})
    data = snapshot.inspect_repository(catalog, catalog.repositories[0]).data
    record = snapshot.repository_dict(data)
    del record["inputs_fingerprint"]
    payload = json.dumps(record, sort_keys=True, separators=(",", ":"), ensure_ascii=False)
    return hashlib.sha256(payload.encode("utf-8")).hexdigest()


def _require_recorded(digests: dict[int, str], actual: str) -> None:
    recorded = digests.get(snapshot.PARSER_VERSION)
    assert recorded == actual, (
        f"extraction output for the fixture is {actual}, but parser version "
        f"{snapshot.PARSER_VERSION} records {recorded}. When extraction output changes, bump "
        "PARSER_VERSION in repomod/dependencies/snapshot.py and record the new digest under the "
        "new version; never rewrite a recorded version's digest."
    )


def test_adapter_output_changes_only_with_a_parser_version_bump(
    tmp_path: Path, git_environment: None, monkeypatch: pytest.MonkeyPatch
) -> None:
    monkeypatch.setattr(commands, "extract", lambda files: ((), (), {}))

    _require_recorded(ADAPTER_OUTPUT, _extraction_digest(tmp_path))


def _pinned_ast_grep() -> bool:
    try:
        commands.require_ast_grep()
    except commands.CommandToolError:
        return False
    return True


@pytest.mark.skipif(not _pinned_ast_grep(), reason="the pinned ast-grep is not installed")
def test_command_output_changes_only_with_a_parser_version_bump(
    tmp_path: Path, git_environment: None
) -> None:
    from test_deps_snapshot import _native

    _require_recorded(COMMAND_OUTPUT, _extraction_digest(tmp_path))
    output = _native(tmp_path, "snapshot")
    assert output.returncode == 0, output.stderr
    record = json.loads((tmp_path / "fleet/dependencies/v1/repos/acme/demo.json").read_bytes())
    del record["inputs_fingerprint"]
    payload = json.dumps(record, sort_keys=True, separators=(",", ":"), ensure_ascii=False)
    _require_recorded(COMMAND_OUTPUT, hashlib.sha256(payload.encode("utf-8")).hexdigest())


def test_recorded_versions_end_at_the_current_parser_version() -> None:
    assert max(ADAPTER_OUTPUT) == max(COMMAND_OUTPUT) == snapshot.PARSER_VERSION
