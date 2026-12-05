from __future__ import annotations

import json
import re
import shutil
import subprocess
from pathlib import Path

import pytest
from fix_helpers import git

from repomod import handoff
from repomod.fix import _write_plan
from repomod.handoff import CrateSource, Handoff, Pins, Producer, ReleaseAsset
from repomod.rules import tools_lock
from repomod.types import RepoId, Repository

FIXTURES = Path(__file__).resolve().parent / "fixtures" / "handoff"
OLD = "0123456789abcdef0123456789abcdef01234567"
NEW = "89abcdef0123456789abcdef0123456789abcdef"
NATIVE = "sparse+https://crates.17166969.xyz/current/registry/"
CRATES_IO = "registry+https://github.com/rust-lang/crates.io-index"
CONSUMER = Repository(RepoId("acme", "demo"), ("rust",))
PTYTEST = Producer(
    RepoId("laputa-systems", "ptytest"),
    {"laputa-ptytest": "laputa-ptytest", "laputa-ptytest-support": "laputa-ptytest-support"},
    True,
    {},
)
CRATE_RELEASE = Handoff(
    PTYTEST,
    NEW,
    None,
    {CrateSource("laputa-ptytest", None): "0.5.1", CrateSource("laputa-ptytest-support", NATIVE): "0.5.1"},
    {},
    None,
)
GLUON_ASSETS = {
    asset.name: asset
    for asset in (
        ReleaseAsset("gluon-0.4.0-x86_64-unknown-linux-musl.tar.xz", 950000, "a2" * 32),
        ReleaseAsset("gluon-0.4.0-aarch64-unknown-linux-musl.tar.xz", 940000, "f1" * 32),
        ReleaseAsset("gluon-0.4.0-aarch64-apple-darwin.tar.xz", 850000, "c4" * 32),
        ReleaseAsset("SHA256SUMS", 400, "f2" * 32),
    )
}


@pytest.fixture(autouse=True)
def _fixture_policy(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(tools_lock.paths, "POLICY", FIXTURES / "policy")


def _gluon() -> Producer:
    return Producer(RepoId("laputa-systems", "gluon"), {"gluon-core": "gluon-core"}, False, handoff.approved_tools(
        RepoId("laputa-systems", "gluon")
    ))


def _asset_release() -> Handoff:
    return Handoff(_gluon(), NEW, GLUON_ASSETS, {}, {"gluon-core": "0.4.0"}, "b2" * 32)


def _tree(root: Path) -> dict[str, bytes]:
    return {
        path.relative_to(root).as_posix(): path.read_bytes()
        for path in sorted(root.rglob("*"))
        if path.is_file()
    }


def _consumer(tmp_path: Path, name: str) -> Path:
    root = tmp_path / name
    shutil.copytree(FIXTURES / "before" / name, root)
    return root


class FakeCargo:
    """Moves one Cargo.lock entry per `cargo update --package SPEC --precise VERSION`, as Cargo would."""

    def __init__(self, git_versions: dict[str, str], conflicts: list[str] | None = None) -> None:
        self.git_versions = git_versions
        self.conflicts = conflicts or []
        self.calls: list[list[str]] = []

    def __call__(self, argv: list[str], *, cwd: Path, **options: object) -> subprocess.CompletedProcess[str]:
        self.calls.append(list(argv))
        assert argv[:3] == ["cargo", "update", "--package"]
        if "--precise" not in argv:
            return subprocess.CompletedProcess(argv, 0, "", "")
        if self.conflicts:
            blocker = self.conflicts.pop(0)
            return subprocess.CompletedProcess(
                argv, 101, "", f"error: failed to select a version for `{blocker}`.\n"
            )
        spec, precise = argv[3], argv[5]
        source, _, package = spec.rpartition("#")
        name, _, version = package.partition("@")
        lock = Path(cwd) / "Cargo.lock"
        pattern = re.compile(
            rf'name = "{re.escape(name)}"\nversion = "{re.escape(version)}"\n'
            rf'source = "{re.escape(source)}(#[0-9a-f]+)?"'
        )
        if re.fullmatch(r"[0-9a-f]{40}", precise):
            moved_source = re.sub(r"rev=[0-9a-f]{40}", f"rev={precise}", source) + f"#{precise}"
            replacement = f'name = "{name}"\nversion = "{self.git_versions[name]}"\nsource = "{moved_source}"'
        else:
            replacement = f'name = "{name}"\nversion = "{precise}"\nsource = "{source}"'
        text, count = pattern.subn(replacement, lock.read_text(encoding="utf-8"))
        assert count == 1, spec
        lock.write_text(text, encoding="utf-8")
        return subprocess.CompletedProcess(argv, 0, "", "")


def _use_cargo(monkeypatch: pytest.MonkeyPatch, cargo: FakeCargo) -> None:
    monkeypatch.setattr("repomod.handoff.shutil.which", lambda name: f"/usr/bin/{name}")
    monkeypatch.setattr("repomod.rules.audit_upgrades.subprocess.run", cargo)


def test_crate_consumer_moves_registry_exact_workspace_target_and_git_pins(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    root = _consumer(tmp_path, "crates")
    cargo = FakeCargo({"laputa-ptytest-proc": "0.5.1"})
    _use_cargo(monkeypatch, cargo)
    rule = handoff.handoff_rule(CRATE_RELEASE)
    assert rule.fix is not None

    findings = rule.check(root, CONSUMER)
    plan = rule.fix(root, CONSUMER)
    _write_plan(root, plan, rule.allowed_paths)

    assert sorted(finding.message for finding in findings) == [
        "Cargo.lock locks laputa-ptytest 0.4.0; laputa-systems/ptytest released 0.5.1",
        "Cargo.lock locks laputa-ptytest-proc 0.4.0; laputa-systems/ptytest released 89abcdef0123",
        "Cargo.lock locks laputa-ptytest-support 0.4.0; laputa-systems/ptytest released 0.5.1",
        "Cargo.toml requires laputa-ptytest 0.4; laputa-systems/ptytest released 0.5.1",
        "crates/cli/Cargo.toml requires laputa-ptytest-support =0.4.0; laputa-systems/ptytest released 0.5.1",
        "crates/macros/Cargo.toml pins laputa-ptytest-proc at 0123456789ab; "
        "laputa-systems/ptytest released 89abcdef0123",
        "crates/macros/Cargo.toml requires laputa-ptytest 0.4.0; laputa-systems/ptytest released 0.5.1",
    ]
    assert all(finding.fixable for finding in findings)
    assert [call[3:] for call in cargo.calls] == [
        [f"{CRATES_IO}#laputa-ptytest@0.4.0", "--precise", "0.5.1"],
        [f"git+https://github.com/laputa-systems/ptytest?rev={OLD}#laputa-ptytest-proc@0.4.0", "--precise", NEW],
        [f"{NATIVE}#laputa-ptytest-support@0.4.0", "--precise", "0.5.1"],
    ]
    assert _tree(root) == _tree(FIXTURES / "after" / "crates")
    assert rule.check(root, CONSUMER) == []


def test_a_resolver_conflict_unlocks_the_blocking_crate_once(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    root = _consumer(tmp_path, "crates")
    cargo = FakeCargo({"laputa-ptytest-proc": "0.5.1"}, conflicts=["rustix"])
    _use_cargo(monkeypatch, cargo)
    rule = handoff.handoff_rule(CRATE_RELEASE)
    assert rule.fix is not None

    plan = rule.fix(root, CONSUMER)

    assert [call[3:] for call in cargo.calls[:3]] == [
        [f"{CRATES_IO}#laputa-ptytest@0.4.0", "--precise", "0.5.1"],
        ["rustix"],
        [f"{CRATES_IO}#laputa-ptytest@0.4.0", "--precise", "0.5.1"],
    ]
    assert plan["Cargo.lock"] == (FIXTURES / "after" / "crates" / "Cargo.lock").read_text(encoding="utf-8")


def test_a_conflict_that_survives_unlocking_fails_the_fix(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    root = _consumer(tmp_path, "crates")
    _use_cargo(monkeypatch, FakeCargo({}, conflicts=["rustix", "rustix"]))
    rule = handoff.handoff_rule(CRATE_RELEASE)
    assert rule.fix is not None

    with pytest.raises(RuntimeError, match="failed to select a version for `rustix`"):
        rule.fix(root, CONSUMER)


def test_asset_consumer_moves_release_assets_source_archives_and_its_tools(tmp_path: Path) -> None:
    root = _consumer(tmp_path, "assets")
    rule = handoff.handoff_rule(_asset_release())
    assert rule.fix is not None

    findings = rule.check(root, CONSUMER)
    plan = rule.fix(root, CONSUMER)
    _write_plan(root, plan, rule.allowed_paths)

    assert sorted(str(finding.file) for finding in findings) == [
        "sources.lock.json",
        "sources.lock.json",
        "sources.lock.json",
        "tools.lock.json",
    ]
    assert sorted(plan) == ["sources.lock.json", "tools.lock.json"]
    assert _tree(root) == _tree(FIXTURES / "after" / "assets")
    assert rule.check(root, CONSUMER) == []
    tools = json.loads((root / "tools.lock.json").read_text(encoding="utf-8"))["tools"]
    assert tools["rg"]["tag"] == "release-0f0f0f0f0f0f0f0f0f0f0f0f0f0f0f0f0f0f0f0f"


def test_pins_report_each_form_a_consumer_uses() -> None:
    gluon = _gluon()

    assert handoff.pins(FIXTURES / "before" / "crates", PTYTEST) == Pins(
        frozenset({CrateSource("laputa-ptytest", None), CrateSource("laputa-ptytest-support", NATIVE)}),
        frozenset({"cargo-git"}),
    )
    assert handoff.pins(FIXTURES / "before" / "assets", gluon) == Pins(
        frozenset(), frozenset({"release-asset", "source-archive", "tools-lock"})
    )
    assert not handoff.pins(FIXTURES / "before" / "assets", PTYTEST)


def test_a_fork_does_not_claim_crates_io_dependencies_that_share_its_names() -> None:
    fork = Producer(RepoId("laputa-systems", "rustls"), {"rustls": "rustls"}, False, {})

    assert not handoff.pins(FIXTURES / "before" / "crates", fork)


def test_a_malformed_tools_lock_is_an_error(tmp_path: Path) -> None:
    root = _consumer(tmp_path, "assets")
    (root / "tools.lock.json").write_text("{", encoding="utf-8")

    with pytest.raises(json.JSONDecodeError):
        handoff.pins(root, _gluon())


def test_an_unknown_registry_alias_is_an_error(tmp_path: Path) -> None:
    root = _consumer(tmp_path, "crates")
    (root / ".cargo" / "config.toml").write_text("", encoding="utf-8")

    with pytest.raises(ValueError, match="Cargo registry 'stuff-native' has no configured index"):
        handoff.pins(root, PTYTEST)


@pytest.mark.parametrize(
    ("requirement", "version", "moved"),
    [
        ("0.4", "0.5.1", "0.5"),
        ("0.4.0", "0.5.1", "0.5.1"),
        ("^0.4", "0.5.1", "^0.5"),
        ("~0.4.2", "0.5.1", "~0.5.1"),
        ("=0.4.0", "0.5.1", "=0.5.1"),
        ("1", "2.0.3", "2"),
        ("0.4", "0.5.0-rc.1", "0.5.0-rc.1"),
    ],
)
def test_a_moved_requirement_keeps_its_operator_and_precision(requirement: str, version: str, moved: str) -> None:
    assert handoff.moved_requirement(requirement, version) == moved


@pytest.mark.parametrize("requirement", [">=0.4, <0.6", "*", "0.4.*"])
def test_a_requirement_with_a_range_is_not_moved(requirement: str) -> None:
    with pytest.raises(ValueError, match="cannot move Cargo requirement"):
        handoff.moved_requirement(requirement, "0.5.1")


def _single_entry_lock(tmp_path: Path, entry: dict[str, object]) -> Path:
    root = tmp_path / "consumer"
    root.mkdir()
    (root / "sources.lock.json").write_text(json.dumps({"sources": [entry]}, indent=2) + "\n", encoding="utf-8")
    return root


@pytest.mark.parametrize(
    ("entry", "error"),
    [
        (
            {
                "url": f"https://github.com/laputa-systems/gluon/releases/download/release-{OLD}/"
                "gluon-0.3.1-x86_64-unknown-linux-musl.tar.xz",
                "sha256": "a1" * 32,
                "sha512": "a1" * 64,
            },
            "release metadata cannot verify the sha512 pin",
        ),
        (
            {
                "url": f"https://github.com/laputa-systems/gluon/releases/download/release-{OLD}/gluon-riscv64.tar.xz",
                "sha256": "a1" * 32,
            },
            "the release has no asset matching gluon-riscv64.tar.xz",
        ),
        (
            {
                "url": f"https://github.com/laputa-systems/gluon/releases/download/release-{OLD}/"
                "gluon-0.3.1-x86_64-unknown-linux-musl.tar.xz",
                "sha256": "a1" * 32,
                "version": "2026.1",
            },
            "cannot derive the new version of gluon-0.3.1-x86_64-unknown-linux-musl.tar.xz",
        ),
        (
            {
                "name": "unknown-crate",
                "url": f"https://codeload.github.com/laputa-systems/gluon/tar.gz/{OLD}",
                "sha256": "a1" * 32,
                "version": "0.3.1",
            },
            "cannot derive the version 0.3.1 of 'unknown-crate'",
        ),
    ],
)
def test_a_pin_the_release_cannot_verify_fails_instead_of_guessing(
    tmp_path: Path, entry: dict[str, object], error: str
) -> None:
    root = _single_entry_lock(tmp_path, entry)
    rule = handoff.handoff_rule(_asset_release())
    assert rule.fix is not None

    with pytest.raises(ValueError, match=re.escape(error)):
        rule.fix(root, CONSUMER)


def test_an_unpublished_release_is_reported_but_not_fixable(tmp_path: Path) -> None:
    root = _consumer(tmp_path, "assets")
    unpublished = Handoff(_gluon(), NEW, None, {}, {}, None)

    findings = handoff.handoff_rule(unpublished).check(root, CONSUMER)

    lock_findings = [finding for finding in findings if finding.file == "sources.lock.json"]
    assert len(lock_findings) == 3
    assert all(finding.message.endswith("which is not published") for finding in lock_findings)
    assert not any(finding.fixable for finding in lock_findings)


def test_a_reordered_or_reindented_lock_is_not_rewritten(tmp_path: Path) -> None:
    root = _consumer(tmp_path, "assets")
    document = json.loads((root / "sources.lock.json").read_text(encoding="utf-8"))
    (root / "sources.lock.json").write_text(json.dumps(document, indent=4) + "\n", encoding="utf-8")
    rule = handoff.handoff_rule(_asset_release())
    assert rule.fix is not None

    with pytest.raises(ValueError, match=re.escape("cannot preserve the layout of sources.lock.json")):
        rule.fix(root, CONSUMER)


def test_the_hand_off_follows_the_approved_tools_lock_release() -> None:
    gluon = handoff.approved_tools(RepoId("laputa-systems", "gluon"))

    assert list(gluon) == ["gluon"]
    assert handoff.handoff_revision("f" * 40, gluon) == NEW
    assert handoff.handoff_revision("f" * 40, {}) == "f" * 40
    several = {"a": {"tag": f"release-{OLD}"}, "b": {"tag": f"release-{NEW}"}}
    with pytest.raises(ValueError, match="approves several releases of one producer"):
        handoff.handoff_revision("f" * 40, several)
    with pytest.raises(ValueError, match=re.escape("approves v1.2.3, which is not a release-<commit> tag")):
        handoff.handoff_revision("f" * 40, {"a": {"tag": "v1.2.3"}})


def _producer_checkout(tmp_path: Path) -> tuple[Path, str]:
    root = tmp_path / "gluon"
    (root / "core").mkdir(parents=True)
    (root / "xtask").mkdir()
    git("init", "--initial-branch=main", str(root))
    (root / "Cargo.toml").write_text(
        '[workspace]\nmembers = ["core", "xtask"]\n\n[workspace.package]\nversion = "0.4.0"\n', encoding="utf-8"
    )
    (root / "core" / "Cargo.toml").write_text(
        '[package]\nname = "gluon_core"\nversion.workspace = true\n', encoding="utf-8"
    )
    (root / "xtask" / "Cargo.toml").write_text(
        '[package]\nname = "xtask"\nversion = "0.0.0"\npublish = false\n', encoding="utf-8"
    )
    git("add", ".", cwd=root)
    git("commit", "-m", "release 0.4.0", cwd=root)
    released = git("rev-parse", "HEAD", cwd=root).stdout.strip()
    (root / "Cargo.toml").write_text(
        '[workspace]\nmembers = ["core", "xtask"]\n\n[workspace.package]\nversion = "0.5.0-dev"\n', encoding="utf-8"
    )
    git("commit", "-am", "start 0.5.0", cwd=root)
    return root, released


def test_resolve_reads_package_versions_at_the_released_commit(tmp_path: Path, git_environment: None) -> None:
    root, released = _producer_checkout(tmp_path)
    producer = handoff.producer_of(root, Repository(RepoId("laputa-systems", "gluon"), ("library", "rust")), {})
    digests: list[tuple[RepoId, str]] = []

    def archive(repository: RepoId, revision: str) -> str:
        digests.append((repository, revision))
        return "b2" * 32

    def forbidden(*_: object) -> None:
        pytest.fail("only pinned forms are resolved")

    resolved = handoff.resolve(
        producer,
        released,
        [Pins(frozenset(), frozenset({"source-archive"}))],
        producer_root=root,
        published_assets=forbidden,
        latest=forbidden,
        archive_sha256=archive,
    )

    with pytest.raises(ValueError, match=f"the gluon checkout does not have commit {'f' * 40}; sync it first"):
        handoff.resolve(
            producer,
            "f" * 40,
            [Pins(frozenset(), frozenset({"source-archive"}))],
            producer_root=root,
            archive_sha256=archive,
        )
    assert dict(producer.packages) == {"gluon-core": "gluon_core"}
    assert not producer.publishes_to_crates_io
    assert dict(resolved.package_versions) == {"gluon-core": "0.4.0", "xtask": "0.0.0"}
    assert resolved.archive_sha256 == "b2" * 32
    assert digests == [(RepoId("laputa-systems", "gluon"), released)]
    assert resolved.assets is None


def test_resolve_takes_the_newest_release_from_the_registry_each_pin_uses(tmp_path: Path) -> None:
    looked_up: list[tuple[str, str]] = []

    def latest(name: str, index: str) -> str | None:
        looked_up.append((name, index))
        return {"https://index": "0.5.1"}.get(index.removeprefix("sparse+"), None if name == "missing" else "0.5.0")

    def assets(repository: RepoId, tag: str) -> tuple[ReleaseAsset, ...]:
        assert (repository, tag) == (PTYTEST.repository, f"release-{NEW}")
        return (ReleaseAsset("ptytest.tar.xz", 1, "a1" * 32),)

    resolved = handoff.resolve(
        PTYTEST,
        NEW,
        [
            Pins(frozenset({CrateSource("laputa-ptytest", None)}), frozenset({"release-asset"})),
            Pins(frozenset({CrateSource("laputa-ptytest-support", "sparse+https://index")}), frozenset()),
        ],
        producer_root=tmp_path,
        published_assets=assets,
        latest=latest,
    )

    assert dict(resolved.crate_versions) == {
        CrateSource("laputa-ptytest", None): "0.5.0",
        CrateSource("laputa-ptytest-support", "sparse+https://index"): "0.5.1",
    }
    assert sorted(looked_up) == [
        ("laputa-ptytest", handoff.CRATES_IO_INDEX),
        ("laputa-ptytest-support", "sparse+https://index"),
    ]
    assert resolved.assets == {"ptytest.tar.xz": ReleaseAsset("ptytest.tar.xz", 1, "a1" * 32)}
    with pytest.raises(ValueError, match="missing has no release on"):
        handoff.resolve(
            PTYTEST,
            NEW,
            [Pins(frozenset({CrateSource("missing", None)}), frozenset())],
            producer_root=tmp_path,
            latest=latest,
        )

