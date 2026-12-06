from __future__ import annotations

import tomllib
from pathlib import Path
from typing import Any
from unittest import mock

import pytest

from repomod.rules import laputa_rustix
from repomod.rules.laputa_rustix import _check, _fix
from repomod.types import RepoId, Repository


def repository(*tags: str) -> Repository:
    return Repository(RepoId("acme", "demo"), tuple(tags))


def write(root: Path, body: str, name: str = "Cargo.toml") -> None:
    (root / name).write_text(body, encoding="utf-8")


def write_member(root: Path, body: str) -> Path:
    member = root / "crates" / "demo"
    member.mkdir(parents=True)
    write(member, body)
    return member / "Cargo.toml"


def member_layout(root: Path, body: str) -> None:
    write(root, '[workspace]\nresolver = "2"\nmembers = ["crates/demo"]\n')
    write_member(root, body)


def test_flags_bare_string_dependency(tmp_path: Path) -> None:
    root = tmp_path / "demo"
    root.mkdir()
    write(root, '[package]\nname = "demo"\nversion = "0.1.0"\n\n[dependencies]\nrustix = "1"\n')
    findings = _check(root, repository("tool", "rust"))
    assert [(f.rule, f.line, f.column) for f in findings] == [("laputa-rustix", 6, 1)]
    assert findings[0].fixable


def test_flags_inline_table_dependency(tmp_path: Path) -> None:
    root = tmp_path / "demo"
    root.mkdir()
    write(
        root,
        '[package]\nname = "demo"\nversion = "0.1.0"\n\n[dependencies]\n'
        'rustix = { version = "1", features = ["fs"] }\n',
    )
    findings = _check(root, repository("tool", "rust"))
    assert [(f.line, f.column) for f in findings] == [(6, 1)]


def test_flags_workspace_and_target_dependencies(tmp_path: Path) -> None:
    root = tmp_path / "demo"
    root.mkdir()
    write(
        root,
        '[workspace]\nmembers = ["a", "b"]\n\n[workspace.dependencies]\nrustix = "1"\n'
        '[target.\'cfg(unix)\'.dependencies]\nrustix = { version = "1" }\n',
    )
    findings = _check(root, repository("tool", "rust"))
    assert sorted(f.line or 0 for f in findings) == [5, 7]


def test_skips_git_dependencies_and_local_path_overrides(tmp_path: Path) -> None:
    root = tmp_path / "demo"
    root.mkdir()
    write(
        root,
        '[package]\nname = "demo"\nversion = "0.1.0"\n\n[dependencies]\n'
        'rustix = { git = "https://example.com/rustix" }\n'
        'path-rustix = { path = "../rustix" }\n'
        'via-path = { path = "vendor/rustix", version = "1" }\n',
    )
    assert _check(root, repository("tool", "rust")) == []


def test_skips_already_migrated_and_other_package_renames(tmp_path: Path) -> None:
    root = tmp_path / "demo"
    root.mkdir()
    write(
        root,
        '[package]\nname = "demo"\nversion = "0.1.0"\n\n[dependencies]\n'
        'rustix = { version = "1", package = "laputa-rustix" }\n'
        'upstream = { version = "1", package = "rustix" }\n',
    )
    assert _check(root, repository("tool", "rust")) == []


def test_fixtures_and_vendor_trees_are_not_scanned(tmp_path: Path) -> None:
    root = tmp_path / "demo"
    root.mkdir()
    fixtures = root / "tests" / "repomod" / "fixtures" / "snapshot"
    fixtures.mkdir(parents=True)
    write(fixtures, '[package]\nname = "upstream"\n\n[dependencies]\nrustix = "1.1.4"\n')
    vendor = root / "third_party" / "vendored"
    vendor.mkdir(parents=True)
    write(vendor, '[package]\nname = "vendored"\n\n[dependencies]\nrustix = "1"\n')
    assert _check(root, repository("tool", "rust")) == []


def test_member_crate_is_scanned_and_fixed(tmp_path: Path) -> None:
    root = tmp_path / "demo"
    root.mkdir()
    write(root, '[workspace]\nmembers = ["crates/demo"]\n')
    write_member(
        root,
        '[package]\nname = "demo"\nversion = "0.1.0"\n\n[dependencies]\nrustix = "1"\n',
    )
    findings = _check(root, repository("tool", "rust"))
    assert [f.file for f in findings] == ["crates/demo/Cargo.toml"]


def test_multiline_features_list_is_rewritten(tmp_path: Path) -> None:
    root = tmp_path / "demo"
    root.mkdir()
    write(
        root,
        '[package]\nname = "demo"\nversion = "0.1.0"\n\n[dependencies]\n'
        'rustix = { version = "1.1.4", features = [\n'
        '    "event",\n'
        '    "fs",\n'
        '] }\n',
    )
    with mock.patch.object(laputa_rustix, "_refresh_locks"):
        plan = _fix(root, repository("tool", "rust"))
    body = plan["Cargo.toml"]
    assert body == (
        '[package]\nname = "demo"\nversion = "0.1.0"\n\n[dependencies]\n'
        'rustix = { package = "laputa-rustix", registry = "mycrates", version = "1.1.4", features = [\n'
        '    "event",\n'
        '    "fs",\n'
        '] }\n'
    )


def test_fix_rewrites_bare_and_inline_specs(tmp_path: Path) -> None:
    root = tmp_path / "demo"
    root.mkdir()
    write(
        root,
        '[package]\nname = "demo"\nversion = "0.1.0"\n\n[dependencies]\n'
        'rustix = "1"\n'
        'serde = "1"\n'
        'tokio = { version = "1", features = ["rt"] }\n'
        'rustix_fs = { version = "1", package = "laputa-rustix" }\n',
    )
    with mock.patch.object(laputa_rustix, "_refresh_locks"):
        plan = _fix(root, repository("tool", "rust"))
    assert set(plan) == {"Cargo.toml", ".cargo/config.toml"}
    assert plan["Cargo.toml"] == (
        '[package]\nname = "demo"\nversion = "0.1.0"\n\n[dependencies]\n'
        'rustix = { package = "laputa-rustix", registry = "mycrates", version = "1" }\n'
        'serde = "1"\n'
        'tokio = { version = "1", features = ["rt"] }\n'
        'rustix_fs = { version = "1", package = "laputa-rustix" }\n'
    )
    assert plan[".cargo/config.toml"] == (
        '[source.crates-io]\n'
        'replace-with = "stuff"\n'
        '\n'
        '[source.stuff]\n'
        'registry = "sparse+https://crates.17166969.xyz/current/crates-io/"\n'
        '\n'
        '[registries.mycrates]\n'
        'index = "sparse+https://crates.17166969.xyz/current/registry/"\n'
    )


def test_fix_is_idempotent(tmp_path: Path) -> None:
    root = tmp_path / "demo"
    root.mkdir()
    write(root, '[package]\nname = "demo"\nversion = "0.1.0"\n\n[dependencies]\nrustix = "1"\n')
    with mock.patch.object(laputa_rustix, "_refresh_locks"):
        first = _fix(root, repository("tool", "rust"))
    for key, value in first.items():
        path = root / key
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(value, encoding="utf-8")
    with mock.patch.object(laputa_rustix, "_refresh_locks"):
        second = _fix(root, repository("tool", "rust"))
    assert second == {}


def test_unparseable_spec_reports_operational(tmp_path: Path) -> None:
    root = tmp_path / "demo"
    root.mkdir()
    write(root, '[package]\nname = "demo"\nversion = "0.1.0"\n\n[dependencies]\nrustix = 1\n')
    findings = _check(root, repository("tool", "rust"))
    assert [f.kind for f in findings] == ["operational"]
    assert all(not f.fixable for f in findings)


def test_symlinked_manifest_reports_operational(tmp_path: Path) -> None:
    root = tmp_path / "demo"
    root.mkdir()
    write(tmp_path, '[package]\nname = "demo"\nversion = "0.1.0"\n\n[dependencies]\nrustix = "1"\n', "real.toml")
    (root / "Cargo.toml").symlink_to(tmp_path / "real.toml")
    findings = _check(root, repository("tool", "rust"))
    assert [f.kind for f in findings] == ["operational"]


def test_invalid_toml_reports_operational(tmp_path: Path) -> None:
    root = tmp_path / "demo"
    root.mkdir()
    write(root, "[dependencies\nrustix = ")
    findings = _check(root, repository("tool", "rust"))
    assert [f.kind for f in findings] == ["operational"]


def test_fixer_refreshes_lockfile(tmp_path: Path) -> None:
    root = tmp_path / "demo"
    root.mkdir()
    write(root, '[package]\nname = "demo"\nversion = "0.1.0"\n\n[dependencies]\nrustix = "1"\n')
    (root / "Cargo.lock").write_text(
        'version = 4\n[[package]]\nname = "demo"\nversion = "0.1.0"\n',
        encoding="utf-8",
    )

    def fake_run(cmd, **kwargs):
        class Result:
            returncode = 0
            stderr = ""
            stdout = ""

        project = Path(kwargs["cwd"])
        text = (project / "Cargo.lock").read_text(encoding="utf-8")
        (project / "Cargo.lock").write_text(text.replace("version = 4", "version = 4"), encoding="utf-8")
        return Result()

    with mock.patch.object(laputa_rustix.subprocess, "run", fake_run):
        plan = _fix(root, repository("tool", "rust"))
    assert set(plan) == {"Cargo.toml", "Cargo.lock", ".cargo/config.toml"}


def test_fixer_reports_lock_refresh_failure(tmp_path: Path) -> None:
    root = tmp_path / "demo"
    root.mkdir()
    write(root, '[package]\nname = "demo"\nversion = "0.1.0"\n\n[dependencies]\nrustix = "1"\n')
    (root / "Cargo.lock").write_text("version = 4\n", encoding="utf-8")

    def fake_run(cmd, **kwargs):
        class Result:
            returncode = 101
            stderr = "error: no matching package named `laputa-rustix` found"
            stdout = ""

        return Result()

    with (
        mock.patch.object(laputa_rustix.subprocess, "run", fake_run),
        pytest.raises(RuntimeError, match="laputa-rustix"),
    ):
        _fix(root, repository("tool", "rust"))


def test_rule_is_registered() -> None:
    from repomod.rules import rules

    registered = {rule.id for rule in rules()}
    assert "laputa-rustix" in registered
    rule = next(rule for rule in rules() if rule.id == "laputa-rustix")
    assert rule.fix is not None
    assert rule.allowed_paths == ("Cargo.toml", "*/Cargo.toml", "Cargo.lock", "*/Cargo.lock", ".cargo/config.toml")


def test_fix_appends_alias_to_existing_config_preserving_it(tmp_path: Path) -> None:
    root = tmp_path / "demo"
    root.mkdir()
    (root / ".cargo").mkdir()
    (root / ".cargo" / "config.toml").write_text(
        '[target.x86_64-unknown-linux-musl]\nrustflags = ["-Clink-arg=-fuse-ld=mold"]\n',
        encoding="utf-8",
    )
    write(root, '[package]\nname = "demo"\nversion = "0.1.0"\n\n[dependencies]\nrustix = "1"\n')

    with mock.patch.object(laputa_rustix, "_refresh_locks"):
        plan = _fix(root, repository("tool", "rust"))

    config = plan[".cargo/config.toml"]
    assert config.startswith('[target.x86_64-unknown-linux-musl]\nrustflags')
    assert config.count("[registries.mycrates]") == 1
    assert 'index = "sparse+https://crates.17166969.xyz/current/registry/"' in config


def test_fix_keeps_an_existing_mycrates_alias(tmp_path: Path) -> None:
    root = tmp_path / "demo"
    root.mkdir()
    (root / ".cargo").mkdir()
    config_body = (
        '[registries.mycrates]\n'
        'index = "sparse+https://crates.17166969.xyz/current/registry/"\n'
    )
    (root / ".cargo" / "config.toml").write_text(config_body, encoding="utf-8")
    write(root, '[package]\nname = "demo"\nversion = "0.1.0"\n\n[dependencies]\nrustix = "1"\n')

    with mock.patch.object(laputa_rustix, "_refresh_locks"):
        plan = _fix(root, repository("tool", "rust"))

    assert ".cargo/config.toml" not in plan


def test_fix_fails_loudly_on_a_conflicting_mycrates_index(tmp_path: Path) -> None:
    root = tmp_path / "demo"
    root.mkdir()
    (root / ".cargo").mkdir()
    (root / ".cargo" / "config.toml").write_text(
        '[registries.mycrates]\nindex = "sparse+https://example.invalid/registry/"\n',
        encoding="utf-8",
    )
    write(root, '[package]\nname = "demo"\nversion = "0.1.0"\n\n[dependencies]\nrustix = "1"\n')

    with mock.patch.object(laputa_rustix, "_refresh_locks"), pytest.raises(RuntimeError, match="mycrates"):
        _fix(root, repository("tool", "rust"))


def test_fix_fails_loudly_on_invalid_config_toml(tmp_path: Path) -> None:
    root = tmp_path / "demo"
    root.mkdir()
    (root / ".cargo").mkdir()
    (root / ".cargo" / "config.toml").write_text("[registries\n", encoding="utf-8")
    write(root, '[package]\nname = "demo"\nversion = "0.1.0"\n\n[dependencies]\nrustix = "1"\n')

    with mock.patch.object(laputa_rustix, "_refresh_locks"), pytest.raises(RuntimeError, match="invalid TOML"):
        _fix(root, repository("tool", "rust"))



_MANIFEST = '[package]\nname = "demo"\nversion = "0.1.0"\n\n[dependencies]\nrustix = "1"\n'
_MIRROR = 'registry = "sparse+https://crates.17166969.xyz/current/crates-io/"\n'
_MYCRATES = '[registries.mycrates]\nindex = "sparse+https://crates.17166969.xyz/current/registry/"\n'


def planned_config(tmp_path: Path, config: str, name: str = "config.toml") -> str | None:
    root = tmp_path / "demo"
    root.mkdir()
    (root / ".cargo").mkdir()
    (root / ".cargo" / name).write_text(config, encoding="utf-8")
    write(root, _MANIFEST)
    with mock.patch.object(laputa_rustix, "_refresh_locks"):
        plan = _fix(root, repository("tool", "rust"))
    composed = plan.get(".cargo/config.toml")
    if composed is not None:
        tomllib.loads(composed)
    return composed


def test_fix_keeps_an_existing_crates_io_replacement(tmp_path: Path) -> None:
    # The shape of ish's .cargo/config.toml, which made the fixer write a second [source.crates-io].
    config = '[source.crates-io]\nreplace-with = "stuff"\n\n[source.stuff]\n' + _MIRROR.removesuffix("\n")
    assert planned_config(tmp_path, config) == config + "\n\n" + _MYCRATES


def test_fix_keeps_a_replacement_with_another_source(tmp_path: Path) -> None:
    config = (
        '[target.\'cfg(target_os = "macos")\']\nrunner = "run.sh"\n\n'
        '[source.crates-io]\nreplace-with = "mycrates-mirror"\n\n'
        '[source.mycrates-mirror]\n' + _MIRROR
    )
    composed = planned_config(tmp_path, config)
    assert composed == config + "\n" + _MYCRATES
    assert tomllib.loads(composed)["source"]["crates-io"] == {"replace-with": "mycrates-mirror"}
    assert "stuff" not in tomllib.loads(composed)["source"]


def test_fix_keeps_a_crates_io_table_written_as_keys_of_source(tmp_path: Path) -> None:
    config = (
        '[source]\ncrates-io = { replace-with = "vendored" }\nvendored = { directory = "vendor" }\n\n'
        '[registries.other]\nindex = "sparse+https://example.invalid/index/"\n'
    )
    composed = planned_config(tmp_path, config)
    assert composed == config + "\n" + _MYCRATES
    document = tomllib.loads(composed)
    assert document["source"] == {"crates-io": {"replace-with": "vendored"}, "vendored": {"directory": "vendor"}}
    assert set(document["registries"]) == {"other", "mycrates"}


def test_fix_adds_the_replacement_when_crates_io_is_absent(tmp_path: Path) -> None:
    config = '[target.x86_64-unknown-linux-musl]\nrustflags = ["-Clink-arg=-fuse-ld=mold"]\n'
    composed = planned_config(tmp_path, config)
    assert composed == (
        config + '\n[source.crates-io]\nreplace-with = "stuff"\n\n[source.stuff]\n' + _MIRROR + "\n" + _MYCRATES
    )


def test_fix_reuses_an_approved_stuff_source_when_crates_io_is_absent(tmp_path: Path) -> None:
    config = "[source.stuff]\n" + _MIRROR
    composed = planned_config(tmp_path, config)
    assert composed == config + '\n[source.crates-io]\nreplace-with = "stuff"\n\n' + _MYCRATES


def test_fix_fails_on_a_conflicting_stuff_source_without_crates_io(tmp_path: Path) -> None:
    with pytest.raises(RuntimeError, match=r"source\.stuff"):
        planned_config(tmp_path, '[source.stuff]\nregistry = "sparse+https://example.invalid/"\n')


def test_fix_fails_when_the_alias_cannot_be_appended(tmp_path: Path) -> None:
    config = 'registries = { other = { index = "sparse+https://example.invalid/index/" } }\n'
    with pytest.raises(RuntimeError, match="edit it manually"):
        planned_config(tmp_path, config)


def test_fix_refuses_the_legacy_config_name(tmp_path: Path) -> None:
    with pytest.raises(RuntimeError, match="legacy name"):
        planned_config(tmp_path, '[source.crates-io]\nreplace-with = "stuff"\n', "config")


def test_lock_refresh_sees_a_valid_composed_config(tmp_path: Path) -> None:
    root = tmp_path / "demo"
    root.mkdir()
    (root / ".cargo").mkdir()
    (root / ".cargo" / "config.toml").write_text(
        '[source.crates-io]\nreplace-with = "stuff"\n\n[source.stuff]\n' + _MIRROR, encoding="utf-8"
    )
    write(root, _MANIFEST)
    (root / "Cargo.lock").write_text("version = 4\n", encoding="utf-8")
    seen: list[dict[str, Any]] = []

    def fake_run(cmd, **kwargs):
        class Result:
            returncode = 0
            stderr = ""
            stdout = ""

        work = Path(kwargs["cwd"])
        seen.append(tomllib.loads((work / ".cargo" / "config.toml").read_text(encoding="utf-8")))
        return Result()

    with mock.patch.object(laputa_rustix.subprocess, "run", fake_run):
        plan = _fix(root, repository("tool", "rust"))
    assert set(plan) == {"Cargo.toml", "Cargo.lock", ".cargo/config.toml"}
    assert [document["source"]["crates-io"] for document in seen] == [{"replace-with": "stuff"}]


def test_fix_leaves_a_fork_resolving_crates_io_upstream(tmp_path: Path) -> None:
    root = tmp_path / "demo"
    root.mkdir()
    (root / ".cargo").mkdir()
    config = '[build]\nrustflags = ["--cfg=tokio_unstable"]\n'
    (root / ".cargo" / "config.toml").write_text(config, encoding="utf-8")
    write(root, _MANIFEST)
    with mock.patch.object(laputa_rustix, "_refresh_locks"):
        plan = _fix(root, repository("library", "rust", "fork"))
    assert plan[".cargo/config.toml"] == config + "\n" + _MYCRATES


def test_fix_writes_only_the_alias_for_a_fork_without_config(tmp_path: Path) -> None:
    root = tmp_path / "demo"
    root.mkdir()
    write(root, _MANIFEST)
    with mock.patch.object(laputa_rustix, "_refresh_locks"):
        plan = _fix(root, repository("library", "rust", "fork"))
    assert plan[".cargo/config.toml"] == _MYCRATES
