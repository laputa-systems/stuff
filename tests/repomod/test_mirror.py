from __future__ import annotations

import json
import subprocess
import tomllib
from collections.abc import Sequence
from pathlib import Path

import pytest

from repomod import audit, mirror
from repomod.dependencies.model import Ecosystem
from repomod.mirror import Package
from repomod.rules import audit_upgrades
from repomod.rules.registry_sources import RegistryPolicy
from repomod.types import Catalog, RepoId, Repository

CARGO = "sparse+https://crates.example/current/crates-io/"
NPM = "https://npm.example/current/"
PYPI = "https://pypi.example/current/simple/"
POLICY = RegistryPolicy(
    True,
    CARGO,
    "sparse+https://crates.example/current/registry/",
    NPM,
    PYPI,
    (),
    "https://mirror.example/current/",
    "https://mirror.example/current/alpine/",
)
TOOLS = {"uv": "0.13.7", "ruff": "0.17.4", "ty": "0.0.99"}

CARGO_LOCK = """version = 4

[[package]]
name = "demo"
version = "0.1.0"

[[package]]
name = "rustybench"
version = "{rustybench}"
source = "registry+https://github.com/rust-lang/crates.io-index"
checksum = "{checksum}"

[[package]]
name = "laputa-ptytest"
version = "0.3.0"
source = "sparse+https://crates.example/current/registry/"
checksum = "bb"

[[package]]
name = "forked"
version = "1.0.0"
source = "git+https://github.com/acme/forked?rev=abc#abc"
"""

UV_LOCK = """version = 1

[[package]]
name = "demo"
version = "1.0.0"
source = {{ editable = "." }}

[[package]]
name = "ty"
version = "0.0.99"
source = {{ registry = "{index}" }}

[[package]]
name = "Requests"
version = "{requests}"
source = {{ registry = "{index}" }}
"""


@pytest.fixture(autouse=True)
def isolated(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(audit, "_audit_cache_path", lambda: tmp_path / "audit.json")
    monkeypatch.setattr(audit, "_http_json", lambda url, headers=None: None)
    monkeypatch.setattr(audit, "_crates_fetch", lambda url: None)
    monkeypatch.setattr(mirror, "load_approved_python_tool_versions", lambda: TOOLS)
    monkeypatch.setattr("repomod.rules.audit_upgrades.shutil.which", lambda tool: f"/usr/bin/{tool}")


def _repository(
    name: str = "demo", *tags: str, private: bool = False, ignored_rules: frozenset[str] = frozenset()
) -> Repository:
    return Repository(RepoId("acme", name), ("rust", "python", *tags), ignored_rules=ignored_rules, private=private)


def _checkout(tmp_path: Path, name: str = "demo") -> Path:
    root = tmp_path / "repos" / name
    (root / ".cargo").mkdir(parents=True)
    (root / ".cargo" / "config.toml").write_text(
        '[source.crates-io]\nreplace-with = "stuff"\n\n'
        f'[source.stuff]\nregistry = "{CARGO}"\n\n'
        '[registries.stuff-native]\nindex = "sparse+https://crates.example/current/registry/"\n',
        encoding="utf-8",
    )
    (root / "Cargo.toml").write_text(
        '[package]\nname = "demo"\nversion = "0.1.0"\n\n[dependencies]\nrustybench = "0.4"\n', encoding="utf-8"
    )
    (root / "Cargo.lock").write_text(CARGO_LOCK.format(rustybench="0.4.0", checksum="aa"), encoding="utf-8")
    (root / "pyproject.toml").write_text(
        '[project]\nname = "demo"\nversion = "1.0.0"\ndependencies = ["requests>=2"]\n\n'
        f'[[tool.uv.index]]\nurl = "{PYPI}"\ndefault = true\n',
        encoding="utf-8",
    )
    (root / "uv.lock").write_text(UV_LOCK.format(index=PYPI, requests="2.32.0"), encoding="utf-8")
    return root


def _catalog(tmp_path: Path, *repositories: Repository) -> Catalog:
    return Catalog(tmp_path / "catalog.toml", tmp_path / "repos", "acme", repositories)


def _upstream_relock(monkeypatch: pytest.MonkeyPatch, calls: list[list[str]]) -> None:
    """Fake upgraders that bump rustybench to 0.5.0 and requests to 2.33.0, as upstream would.

    Git still runs, so a fixture checkout under Git keeps its ignore rules.
    """
    real_run = subprocess.run

    def run(
        argv: list[str], *, cwd: Path | None = None, **_: object
    ) -> subprocess.CompletedProcess[str] | subprocess.CompletedProcess[bytes]:
        if argv[0] == "git":
            return real_run(argv, cwd=cwd, capture_output=True, timeout=120, check=False)
        assert cwd is not None
        work = Path(cwd)
        calls.append(argv)
        if argv[0] == "cargo":
            config = work / ".cargo" / "config.toml"
            assert not config.exists() or "[source" not in config.read_text()
            assert 'rustybench = "0.5"' in (work / "Cargo.toml").read_text()
            (work / "Cargo.lock").write_text(CARGO_LOCK.format(rustybench="0.5.0", checksum="cc"))
        elif argv[0] == "uv":
            (work / "uv.lock").write_text(UV_LOCK.format(index="https://pypi.org/simple", requests="2.33.0"))
        return subprocess.CompletedProcess(argv, 0, "", "")

    monkeypatch.setattr("repomod.rules.audit_upgrades.subprocess.run", run)
    monkeypatch.setattr(
        "repomod.rules.audit_upgrades.resolve_latest",
        lambda items, **kwargs: {("crates", "rustybench"): "0.5.0" if kwargs.get("sources") is None else "0.4.0"},
    )


class Stuff:
    """Records `stuff publish` calls and serves what they publish."""

    def __init__(self, served: dict[Ecosystem, dict[str, frozenset[str]]], failing: Sequence[str] = ()) -> None:
        self.served = served
        self.failing = tuple(failing)
        self.calls: list[list[str]] = []

    def read(self, _: RegistryPolicy) -> dict[Ecosystem, dict[str, frozenset[str]]]:
        return self.served

    def run(self, argv: Sequence[str]) -> subprocess.CompletedProcess[str]:
        self.calls.append(list(argv))
        if any(fragment in " ".join(argv) for fragment in self.failing):
            return subprocess.CompletedProcess(list(argv), 4, "", "integrity: checksum mismatch\n")
        ecosystem = Ecosystem(argv[2])
        if ecosystem is Ecosystem.PYPI:
            packages = [Package(ecosystem, *spec.split("==")) for spec in argv[3:]]
        else:
            locks = [Path(argv[index + 1]) for index, value in enumerate(argv) if value == "--lockfile"]
            packages = [package for lock in locks for package in mirror._parse_lockfile(lock, POLICY)]
        for package in packages:
            name, version = mirror._key(package)
            table = self.served.setdefault(ecosystem, {})
            table[name] = table.get(name, frozenset()) | {version}
        return subprocess.CompletedProcess(list(argv), 0, "", "")


def _served() -> dict[Ecosystem, dict[str, frozenset[str]]]:
    return {
        Ecosystem.CARGO: {"rustybench": frozenset({"0.4.0"})},
        Ecosystem.NPM: {},
        Ecosystem.PYPI: {
            "requests": frozenset({"2.32.0"}),
            "ty": frozenset({"0.0.99"}),
            "uv": frozenset({"0.13.7"}),
            "ruff": frozenset({"0.17.4"}),
        },
    }


def _no_wait(missing, read):
    served = read()
    return {package for package in missing if not mirror.is_served(package, served)}


def test_cargo_lock_keeps_only_crates_io_packages() -> None:
    packages = mirror.parse_cargo_lock(CARGO_LOCK.format(rustybench="0.4.0", checksum="aa"))
    assert packages == {Package(Ecosystem.CARGO, "rustybench", "0.4.0")}


def test_uv_lock_keeps_only_registry_packages() -> None:
    packages = mirror.parse_uv_lock(UV_LOCK.format(index=PYPI, requests="2.32.0"))
    assert packages == {Package(Ecosystem.PYPI, "ty", "0.0.99"), Package(Ecosystem.PYPI, "requests", "2.32.0")}


def test_pnpm_lock_keeps_registry_tarballs_and_skips_other_sources() -> None:
    text = f"""lockfileVersion: '9.0'
packages:
  '@scope/pkg@1.2.3':
    resolution: {{integrity: sha512-a}}
  plain@4.0.0:
    resolution: {{integrity: sha512-b, tarball: {NPM}plain/-/plain-4.0.0.tgz}}
  fromgit@1.0.0:
    resolution: {{integrity: sha512-c, tarball: https://codeload.github.com/acme/fromgit/tar.gz/abc}}
  local@0.0.1:
    resolution: {{directory: ../local, type: directory}}
"""
    assert mirror.parse_pnpm_lock(text, (NPM,)) == {
        Package(Ecosystem.NPM, "@scope/pkg", "1.2.3"),
        Package(Ecosystem.NPM, "plain", "4.0.0"),
    }


def test_mirror_publishes_upgrade_targets_missing_on_stuff_and_clears_stale_latest(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    root = _checkout(tmp_path)
    repository = _repository()
    relocks: list[list[str]] = []
    _upstream_relock(monkeypatch, relocks)
    with audit.audit_cache() as cache:
        cache["latest"] = {
            f"crates:{CARGO}:rustybench:0.4.0": {"version": "0.4.0", "fetched_at": 1e12},
            "crates:rustybench:0.4.0": {"version": "0.5.0", "fetched_at": 1e12},
        }
        cache["npm_releases"] = {
            f"{NPM}:left-pad": {"releases": {}, "fetched_at": 1e12},
            "public:left-pad": {"releases": {}, "fetched_at": 1e12},
        }
    stuff = Stuff(_served())
    report = mirror.mirror(
        _catalog(tmp_path, repository),
        [repository],
        dry_run=False,
        runner=stuff.run,
        policy=POLICY,
        read=stuff.read,
        wait=_no_wait,
    )
    assert report.failures == []
    assert report.published == {
        Package(Ecosystem.CARGO, "rustybench", "0.5.0"),
        Package(Ecosystem.PYPI, "requests", "2.33.0"),
    }
    assert [call[:3] for call in relocks] == [["uv", "lock", "--upgrade"], ["cargo", "update"]]
    assert relocks[0][3:] == [
        "--default-index",
        "https://pypi.org/simple",
        "--index",
        "https://pypi.17166969.xyz/current/simple/",
        "--index-strategy",
        "unsafe-best-match",
    ]
    cargo_calls = [call for call in stuff.calls if call[2] == "cargo"]
    assert len(cargo_calls) == 1
    assert cargo_calls[0][3] == "--lockfile"
    assert Path(cargo_calls[0][4]).parent.name == "demo"
    assert [call for call in stuff.calls if call[2] == "pypi"] == [["stuff", "publish", "pypi", "requests==2.33.0"]]
    assert 'rustybench = "0.4"' in (root / "Cargo.toml").read_text()
    with audit.audit_cache() as cache:
        assert list(cache["latest"]) == ["crates:rustybench:0.4.0"]
        assert list(cache["npm_releases"]) == ["public:left-pad"]


def test_mirror_does_nothing_when_stuff_serves_everything(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    _checkout(tmp_path)
    repository = _repository()
    _upstream_relock(monkeypatch, [])
    served = _served()
    served[Ecosystem.CARGO]["rustybench"] = frozenset({"0.4.0", "0.5.0"})
    served[Ecosystem.PYPI]["requests"] = frozenset({"2.32.0", "2.33.0"})
    stuff = Stuff(served)
    report = mirror.mirror(
        _catalog(tmp_path, repository), [repository], dry_run=False, runner=stuff.run, policy=POLICY, read=stuff.read
    )
    assert (report.published, report.failures, stuff.calls) == (set(), [], [])


def test_dry_run_lists_missing_versions_without_publishing(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    _checkout(tmp_path)
    repository = _repository()
    _upstream_relock(monkeypatch, [])
    stuff = Stuff(_served())
    plans: list[mirror.Plan] = []
    mirror.mirror(
        _catalog(tmp_path, repository),
        [repository],
        dry_run=True,
        runner=stuff.run,
        policy=POLICY,
        read=stuff.read,
        on_plan=plans.append,
    )
    assert stuff.calls == []
    assert mirror.summary(plans[0]) == [
        "cargo: 1 missing on stuff",
        "  rustybench 0.5.0",
        "pypi: 1 missing on stuff",
        "  requests 2.33.0",
    ]


def test_held_versions_are_reported_with_their_reason_and_never_published(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    _checkout(tmp_path)
    repository = _repository()
    _upstream_relock(monkeypatch, [])
    holds = tmp_path / "mirror-holds.toml"
    holds.write_text(
        '[[pypi]]\nname = "Requests"\nversion = "2.33.0"\nreason = "no cp315 wheel upstream (TICKET-1)"\n',
        encoding="utf-8",
    )
    stuff = Stuff(_served())
    plans: list[mirror.Plan] = []
    report = mirror.mirror(
        _catalog(tmp_path, repository),
        [repository],
        dry_run=False,
        runner=stuff.run,
        policy=POLICY,
        read=stuff.read,
        wait=_no_wait,
        on_plan=plans.append,
        holds=mirror.load_mirror_holds(holds),
    )
    assert mirror.summary(plans[0]) == [
        "cargo: 1 missing on stuff",
        "  rustybench 0.5.0",
        "pypi: 1 held, not published",
        "  requests 2.33.0: no cp315 wheel upstream (TICKET-1)",
    ]
    assert [call[2] for call in stuff.calls] == ["cargo"]
    assert (report.unserved, report.failures) == (set(), [])


@pytest.mark.parametrize(
    "source",
    [
        '[[pypi]]\nname = "a"\nversion = "1.0"\n',
        '[[pypi]]\nname = "a"\nversion = "1.0"\nreason = " "\n',
        '[[pypi]]\nname = "a"\nversion = "1.0"\nreason = "r"\nticket = "T-1"\n',
        '[[golang]]\nname = "a"\nversion = "1.0"\nreason = "r"\n',
        (
            '[[pypi]]\nname = "A_b"\nversion = "1.0"\nreason = "r"\n\n'
            '[[pypi]]\nname = "a-b"\nversion = "1.0"\nreason = "s"\n'
        ),
    ],
)
def test_a_hold_without_exactly_a_name_version_and_reason_is_refused(tmp_path: Path, source: str) -> None:
    holds = tmp_path / "mirror-holds.toml"
    holds.write_text(source, encoding="utf-8")
    with pytest.raises(ValueError, match=r"mirror-holds\.toml"):
        mirror.load_mirror_holds(holds)


def test_the_fleet_mirror_holds_load() -> None:
    assert all(ecosystem is Ecosystem.PYPI for ecosystem, _, _ in mirror.load_mirror_holds())


def test_failed_batch_is_retried_per_lockfile_to_name_the_broken_one(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    for name in ("one", "two"):
        _checkout(tmp_path, name)
    repositories = [_repository("one"), _repository("two")]
    _upstream_relock(monkeypatch, [])
    stuff = Stuff(_served())
    monkeypatch.setattr(mirror, "_project_id", lambda repository, *_: f"acme-{repository.id.name}")
    plan = mirror.plan(_catalog(tmp_path, *repositories), repositories, POLICY, _served(), tmp_path / "scratch")
    stuff.failing = tuple(
        str(lock.path) for lock in plan.lockfiles if "/two" in str(lock.path) and lock.ecosystem is Ecosystem.CARGO
    )
    failures = mirror.publish(plan, stuff.run)
    cargo_calls = [call for call in stuff.calls if call[2] == "cargo"]
    assert len(cargo_calls) == 1 + 2
    assert len(cargo_calls[0]) == 3 + 2 * 2
    assert failures == ["cargo acme-two: integrity: checksum mismatch"]


def test_private_forked_and_ignoring_repositories_are_not_mirrored() -> None:
    kept = _repository("kept")
    assert mirror.eligible(
        [
            kept,
            _repository("private", private=True),
            _repository("fork", "fork"),
            _repository("ignoring", ignored_rules=frozenset({"audit-upgrades"})),
        ]
    ) == [kept]


def test_repository_on_another_registry_is_not_mirrored(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    root = _checkout(tmp_path)
    (root / ".cargo" / "config.toml").write_text(
        '[source.crates-io]\nreplace-with = "work"\n\n[source.work]\nregistry = "sparse+https://work.example/"\n'
    )
    (root / "pyproject.toml").write_text(
        '[project]\nname = "demo"\nversion = "1.0.0"\n\n'
        '[[tool.uv.index]]\nurl = "https://work.example/simple/"\ndefault = true\n',
        encoding="utf-8",
    )
    repository = _repository()
    _upstream_relock(monkeypatch, [])
    plan = mirror.plan(_catalog(tmp_path, repository), [repository], POLICY, _served(), tmp_path / "scratch")
    assert (plan.lockfiles, plan.missing, plan.failures) == ([], set(), [])


def test_a_repository_still_on_public_registries_is_mirrored_before_it_moves_to_stuff(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    root = _checkout(tmp_path)
    (root / ".cargo" / "config.toml").unlink()
    repository = _repository()
    _upstream_relock(monkeypatch, [])
    plan = mirror.plan(_catalog(tmp_path, repository), [repository], POLICY, _served(), tmp_path / "scratch")
    assert Package(Ecosystem.CARGO, "rustybench", "0.5.0") in plan.missing
    exempt = _repository(ignored_rules=frozenset({"registry-sources"}))
    plan = mirror.plan(_catalog(tmp_path, exempt), [exempt], POLICY, _served(), tmp_path / "scratch-exempt")
    assert {package.ecosystem for package in plan.missing} == {Ecosystem.PYPI}


def test_approved_python_tools_are_mirrored_with_python_lockfiles(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    _checkout(tmp_path)
    repository = _repository()
    _upstream_relock(monkeypatch, [])
    served = _served()
    del served[Ecosystem.PYPI]["ruff"]
    plan = mirror.plan(_catalog(tmp_path, repository), [repository], POLICY, served, tmp_path / "scratch")
    assert Package(Ecosystem.PYPI, "ruff", "0.17.4") in plan.missing


def test_a_failing_repository_is_reported_and_the_rest_still_plan(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    _checkout(tmp_path, "good")
    repositories = [_repository("good"), _repository("gone")]
    _upstream_relock(monkeypatch, [])
    plan = mirror.plan(_catalog(tmp_path, *repositories), repositories, POLICY, _served(), tmp_path / "scratch")
    assert plan.failures == ["acme/gone: checkout is missing; run repomod sync"]
    assert Package(Ecosystem.CARGO, "rustybench", "0.5.0") in plan.missing


def test_wait_until_served_polls_until_the_catalog_lists_every_package() -> None:
    package = Package(Ecosystem.CARGO, "rustybench", "0.5.0")
    reads = iter([{}, {}, {Ecosystem.CARGO: {"rustybench": frozenset({"0.5.0"})}}])
    now = [0.0]
    pending = mirror.wait_until_served(
        [package],
        lambda: next(reads),
        timeout=100,
        interval=10,
        clock=lambda: now[0],
        sleep=lambda s: now.__setitem__(0, now[0] + s),
    )
    assert pending == set()
    assert now[0] == 20


def test_wait_until_served_gives_up_at_the_deadline() -> None:
    package = Package(Ecosystem.NPM, "left", "1.0.0")
    now = [0.0]
    pending = mirror.wait_until_served(
        [package], dict, timeout=30, interval=10, clock=lambda: now[0], sleep=lambda s: now.__setitem__(0, now[0] + s)
    )
    assert pending == {package}


@pytest.mark.parametrize(
    ("rules", "no_mirror", "mirrored"),
    [
        (["audit-upgrades"], False, True),
        (["python-standard"], False, True),
        (["audit-upgrades"], True, False),
        (["gha-syntax"], False, False),
    ],
)
def test_fix_mirrors_before_upgrading_unless_told_not_to(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, rules: list[str], no_mirror: bool, mirrored: bool
) -> None:
    import argparse

    from repomod.cmd import fix as fix_command
    from repomod.fix import FixOutcome
    from repomod.github import RemoteRepository

    repository = _repository()
    catalog = _catalog(tmp_path, repository)
    calls: list[tuple[str, ...]] = []
    monkeypatch.setattr("repomod.cmd.common.default_catalog", lambda: catalog)
    monkeypatch.setattr(
        "repomod.github.remote_metadata",
        lambda repositories: {
            str(repo.id): RemoteRepository(str(repo.id), "main", "a" * 40, False) for repo in repositories
        },
    )
    monkeypatch.setattr(fix_command.checkout_sync, "sync_checkouts", lambda *args, **kwargs: False)
    monkeypatch.setattr("repomod.fix.unpublished_policy", lambda root: ("origin/main", ()))
    monkeypatch.setattr(
        "repomod.fix.fix_repository", lambda catalog, repository, *args: FixOutcome(str(repository.id))
    )

    def fake_mirror(catalog, repositories, **kwargs):
        calls.append(tuple(str(repo.id) for repo in repositories))
        return mirror.Report(failures=["cargo acme-demo: integrity: checksum mismatch"])

    monkeypatch.setattr(mirror, "mirror", fake_mirror)
    args = argparse.Namespace(
        repo=["acme/demo"], tag=[], rule=rules, workers=1, no_mirror=no_mirror, no_auto_merge=False,
        max_pull_requests=8,
    )
    status = fix_command._fix(args)
    assert calls == ([("acme/demo",)] if mirrored else [])
    assert status == (1 if mirrored else 0)


def test_pnpm_lock_reads_every_yaml_document() -> None:
    text = """---
lockfileVersion: '9.0'
importers: {}
---
lockfileVersion: '9.0'
packages:
  extra@2.0.0:
    resolution: {integrity: sha512-x}
"""
    assert mirror.parse_pnpm_lock(text, (NPM,)) == {Package(Ecosystem.NPM, "extra", "2.0.0")}


def test_pnpm_tarball_url_entry_counts_as_the_version_it_carries() -> None:
    url = f"{NPM}-/tarballs/{'ab' * 64}.tgz"
    text = f"""lockfileVersion: '9.0'
packages:
  open-orange@{url}:
    resolution: {{integrity: sha512-x, tarball: {url}}}
    version: 1.0.2-laputa.2
"""
    assert mirror.parse_pnpm_lock(text, (NPM,)) == {Package(Ecosystem.NPM, "open-orange", "1.0.2-laputa.2")}


def test_a_failed_upstream_relock_still_mirrors_the_current_lockfiles(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    _checkout(tmp_path)
    repository = _repository()

    def broken(*args, **kwargs):
        raise RuntimeError("cannot preserve Cargo manifest layout: Cargo.toml")

    monkeypatch.setattr("repomod.rules.audit_upgrades.upgrade_in_sandbox", broken)
    served = _served()
    served[Ecosystem.CARGO] = {}
    plan = mirror.plan(_catalog(tmp_path, repository), [repository], POLICY, served, tmp_path / "scratch")
    assert plan.failures == ["acme/demo: upstream relock failed: cannot preserve Cargo manifest layout: Cargo.toml"]
    assert plan.missing == {Package(Ecosystem.CARGO, "rustybench", "0.4.0")}


def test_pnpm_packages_for_platforms_stuff_does_not_mirror_are_skipped() -> None:
    text = """lockfileVersion: '9.0'
packages:
  '@pnpm/exe.android-arm64@12.18.0':
    resolution: {integrity: sha512-a}
    cpu: [arm64]
    os: [android]
  '@pnpm/exe.linux-s390x@12.18.0':
    resolution: {integrity: sha512-b}
    cpu: [s390x]
    os: [linux]
  not-windows@1.0.0:
    resolution: {integrity: sha512-c}
    os: ['!win32']
  only-not-unix@1.0.0:
    resolution: {integrity: sha512-d}
    os: ['!darwin', '!linux']
  '@pnpm/exe.darwin-arm64@12.18.0':
    resolution: {integrity: sha512-e}
    cpu: [arm64]
    os: [darwin]
"""
    assert mirror.parse_pnpm_lock(text, (NPM,)) == {
        Package(Ecosystem.NPM, "not-windows", "1.0.0"),
        Package(Ecosystem.NPM, "@pnpm/exe.darwin-arm64", "12.18.0"),
    }


def test_nested_fixture_lockfiles_are_mirrored(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    root = _checkout(tmp_path)
    fixture = root / "scenarios" / "e2e" / "source"
    fixture.mkdir(parents=True)
    (fixture / "Cargo.lock").write_text(CARGO_LOCK.format(rustybench="0.3.0", checksum="dd"), encoding="utf-8")
    (root / "target" / "package").mkdir(parents=True)
    (root / "target" / "package" / "Cargo.lock").write_text(
        CARGO_LOCK.format(rustybench="0.1.0", checksum="ee"), encoding="utf-8"
    )
    repository = _repository()
    _upstream_relock(monkeypatch, [])
    plan = mirror.plan(_catalog(tmp_path, repository), [repository], POLICY, _served(), tmp_path / "scratch")
    assert Package(Ecosystem.CARGO, "rustybench", "0.3.0") in plan.missing
    assert Package(Ecosystem.CARGO, "rustybench", "0.1.0") not in plan.missing


def test_extracted_package_caches_are_not_mirrored(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    root = _checkout(tmp_path)
    cached = root / "rust-cpython" / ".cargo-home" / "registry" / "src" / "host" / "base64-0.23.1"
    cached.mkdir(parents=True)
    (cached / "Cargo.lock").write_text(CARGO_LOCK.format(rustybench="0.2.0", checksum="ff"), encoding="utf-8")
    repository = _repository()
    _upstream_relock(monkeypatch, [])
    plan = mirror.plan(_catalog(tmp_path, repository), [repository], POLICY, _served(), tmp_path / "scratch")
    assert Package(Ecosystem.CARGO, "rustybench", "0.2.0") not in plan.missing
    assert Package(Ecosystem.CARGO, "rustybench", "0.5.0") in plan.missing


def test_git_ignored_scratch_lockfiles_are_not_mirrored(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    root = _checkout(tmp_path)
    subprocess.run(["git", "init", "-q", str(root)], check=True)
    (root / ".gitignore").write_text("/work/\n", encoding="utf-8")
    scratch = root / "work" / "source" / "serc"
    scratch.mkdir(parents=True)
    (scratch / "uv.lock").write_text(UV_LOCK.format(index=PYPI, requests="2.99.0"), encoding="utf-8")
    fixture = root / "scenarios" / "e2e"
    fixture.mkdir(parents=True)
    (fixture / "uv.lock").write_text(UV_LOCK.format(index=PYPI, requests="2.98.0"), encoding="utf-8")
    repository = _repository()
    _upstream_relock(monkeypatch, [])
    plan = mirror.plan(_catalog(tmp_path, repository), [repository], POLICY, _served(), tmp_path / "scratch")
    assert Package(Ecosystem.PYPI, "requests", "2.99.0") not in plan.missing
    assert Package(Ecosystem.PYPI, "requests", "2.98.0") in plan.missing
    assert Package(Ecosystem.PYPI, "requests", "2.33.0") in plan.missing


def _pnpm_checkout(tmp_path: Path, name: str, manager: str | None) -> Repository:
    root = tmp_path / "repos" / name
    root.mkdir(parents=True)
    manifest = {"name": name, "devDependencies": {"effect": "4.0.6"}}
    if manager is not None:
        manifest["packageManager"] = manager
    (root / "package.json").write_text(json.dumps(manifest), encoding="utf-8")
    (root / ".npmrc").write_text(f"registry={NPM}\n", encoding="utf-8")
    (root / "pnpm-lock.yaml").write_text(
        "lockfileVersion: '9.0'\npackages:\n  effect@4.0.6:\n    resolution: {integrity: sha512-effect}\n",
        encoding="utf-8",
    )
    return Repository(RepoId("acme", name), ("typescript",))


def _pnpm_exe_lock(version: str) -> str:
    return f"""lockfileVersion: '9.0'
packages:
  '@pnpm/exe@{version}':
    resolution: {{integrity: sha512-exe}}
    hasBin: true
  '@pnpm/exe.darwin-arm64@{version}':
    resolution: {{integrity: sha512-darwin}}
    cpu: [arm64]
    os: [darwin]
  '@pnpm/exe.android-arm64@{version}':
    resolution: {{integrity: sha512-android}}
    cpu: [arm64]
    os: [android]
"""


def _fake_pnpm(monkeypatch: pytest.MonkeyPatch, resolved: list[str], *, fail: bool = False) -> None:
    """Fake pnpm: `install --lockfile-only` resolves @pnpm/exe from upstream; the relock changes nothing."""

    def run(argv: list[str], *, cwd: Path, **_: object) -> subprocess.CompletedProcess[str]:
        if argv[:3] == ["pnpm", "install", "--lockfile-only"]:
            assert f"--registry={audit_upgrades.UPSTREAM_NPM_REGISTRY}" in argv
            version = json.loads((Path(cwd) / "package.json").read_text())["dependencies"]["@pnpm/exe"]
            resolved.append(version)
            if fail:
                return subprocess.CompletedProcess(argv, 1, "", "ERR_PNPM_NO_MATCHING_VERSION\n")
            (Path(cwd) / "pnpm-lock.yaml").write_text(_pnpm_exe_lock(version))
        return subprocess.CompletedProcess(argv, 0, "", "")

    monkeypatch.setattr("repomod.rules.audit_upgrades.subprocess.run", run)


def _npm_served(**versions: frozenset[str]) -> dict[Ecosystem, dict[str, frozenset[str]]]:
    served = _served()
    served[Ecosystem.NPM] = {"effect": frozenset({"4.0.6"}), **versions}
    return served


def test_a_pinned_pnpm_release_is_missing_until_stuff_serves_its_exe_package(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    repository = _pnpm_checkout(tmp_path, "tansu", "pnpm@12.21.0+sha512.abcdef")
    resolved: list[str] = []
    _fake_pnpm(monkeypatch, resolved)
    stuff = Stuff(_npm_served())
    plans: list[mirror.Plan] = []
    report = mirror.mirror(
        _catalog(tmp_path, repository),
        [repository],
        dry_run=True,
        runner=stuff.run,
        policy=POLICY,
        read=stuff.read,
        on_plan=plans.append,
    )
    assert report.failures == []
    assert resolved == ["12.21.0"]
    assert mirror.summary(plans[0]) == [
        "npm: 2 missing on stuff",
        "  @pnpm/exe 12.21.0",
        "  @pnpm/exe.darwin-arm64 12.21.0",
    ]

    stuff.served[Ecosystem.NPM]["@pnpm/exe"] = frozenset({"12.21.0"})
    stuff.served[Ecosystem.NPM]["@pnpm/exe.darwin-arm64"] = frozenset({"12.21.0"})
    served_plan = mirror.plan(_catalog(tmp_path, repository), [repository], POLICY, stuff.served, tmp_path / "again")
    assert served_plan.missing == set()


def test_mirror_publishes_the_pinned_pnpm_exe_lockfile(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    repository = _pnpm_checkout(tmp_path, "tansu", "pnpm@12.21.0")
    _fake_pnpm(monkeypatch, [])
    stuff = Stuff(_npm_served())
    report = mirror.mirror(
        _catalog(tmp_path, repository),
        [repository],
        dry_run=False,
        runner=stuff.run,
        policy=POLICY,
        read=stuff.read,
        wait=_no_wait,
    )
    assert len(stuff.calls) == 1
    publish, lockfile = stuff.calls[0][:4], stuff.calls[0][4:]
    assert publish == ["stuff", "publish", "npm", "--lockfile"]
    assert lockfile[0].endswith("pnpm-exe-12.21.0/pnpm-lock.yaml")
    assert lockfile[1:] == ["--project", "pnpm-exe-12.21.0"]
    assert report.unserved == set()
    assert Package(Ecosystem.NPM, "@pnpm/exe", "12.21.0") in report.published


def test_each_pinned_pnpm_release_is_resolved_once_across_repositories(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    repositories = [
        _pnpm_checkout(tmp_path, "one", "pnpm@12.21.0"),
        _pnpm_checkout(tmp_path, "two", "pnpm@12.21.0"),
        _pnpm_checkout(tmp_path, "three", "pnpm@12.20.0"),
        _pnpm_checkout(tmp_path, "unpinned", None),
        _pnpm_checkout(tmp_path, "yarn", "yarn@4.0.0"),
    ]
    resolved: list[str] = []
    _fake_pnpm(monkeypatch, resolved)
    plan = mirror.plan(_catalog(tmp_path, *repositories), repositories, POLICY, _npm_served(), tmp_path / "scratch")
    assert sorted(resolved) == ["12.20.0", "12.21.0"]
    assert {package.version for package in plan.missing if package.name == "@pnpm/exe"} == {"12.20.0", "12.21.0"}


def test_a_pnpm_pin_that_cannot_be_resolved_is_reported_and_the_rest_still_plan(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    repository = _pnpm_checkout(tmp_path, "tansu", "pnpm@12.21.0")
    _fake_pnpm(monkeypatch, [], fail=True)
    served = _npm_served()
    served[Ecosystem.NPM].pop("effect")
    plan = mirror.plan(_catalog(tmp_path, repository), [repository], POLICY, served, tmp_path / "scratch")
    assert len(plan.failures) == 1
    assert plan.failures[0].startswith("acme/tansu: @pnpm/exe@12.21.0 (packageManager pin): ")
    assert "ERR_PNPM_NO_MATCHING_VERSION" in plan.failures[0]
    assert plan.missing == {Package(Ecosystem.NPM, "effect", "4.0.6")}


def _closure_relock(monkeypatch: pytest.MonkeyPatch, manifests: list[str]) -> None:
    """Fake `cargo generate-lockfile` resolving laputa-ptytest 0.5.1 and the rustix it needs."""

    def run(argv: list[str], *, cwd: Path, **_: object) -> subprocess.CompletedProcess[str]:
        assert argv == ["cargo", "generate-lockfile"]
        manifests.append((Path(cwd) / "Cargo.toml").read_text(encoding="utf-8"))
        (Path(cwd) / "Cargo.lock").write_text(
            'version = 4\n\n[[package]]\nname = "repomod-mirror-crates"\nversion = "0.0.0"\n\n'
            '[[package]]\nname = "laputa-ptytest"\nversion = "0.5.1"\n'
            'source = "registry+https://github.com/rust-lang/crates.io-index"\nchecksum = "aa"\n\n'
            '[[package]]\nname = "rustix"\nversion = "1.1.6"\n'
            'source = "registry+https://github.com/rust-lang/crates.io-index"\nchecksum = "bb"\n',
            encoding="utf-8",
        )
        return subprocess.CompletedProcess(argv, 0, "", "")

    monkeypatch.setattr("repomod.rules.audit_upgrades.subprocess.run", run)


def test_mirror_crates_publishes_a_release_no_lockfile_resolves_yet(monkeypatch: pytest.MonkeyPatch) -> None:
    manifests: list[str] = []
    _closure_relock(monkeypatch, manifests)
    served = _served()
    served[Ecosystem.CARGO]["rustix"] = frozenset({"1.1.6"})
    stuff = Stuff(served)
    release = Package(Ecosystem.CARGO, "laputa-ptytest", "0.5.1")

    report = mirror.mirror_crates([release], runner=stuff.run, policy=POLICY, read=stuff.read, wait=_no_wait, holds={})

    assert (report.published, report.unserved, report.failures) == ({release}, set(), [])
    assert '"laputa-ptytest" = "=0.5.1"' in manifests[0]
    [call] = stuff.calls
    assert call[:4] == ["stuff", "publish", "cargo", "--lockfile"]
    assert mirror.is_served(Package(Ecosystem.CARGO, "rustix", "1.1.6"), stuff.served)


def test_mirror_crates_leaves_a_served_release_alone(monkeypatch: pytest.MonkeyPatch) -> None:
    manifests: list[str] = []
    _closure_relock(monkeypatch, manifests)
    stuff = Stuff(_served())
    served = Package(Ecosystem.CARGO, "rustybench", "0.4.0")

    report = mirror.mirror_crates([served], runner=stuff.run, policy=POLICY, read=stuff.read, wait=_no_wait, holds={})

    assert (report.published, report.failures, stuff.calls, manifests) == (set(), [], [], [])


def test_mirror_crates_reports_a_held_release_without_publishing_it(monkeypatch: pytest.MonkeyPatch) -> None:
    _closure_relock(monkeypatch, [])
    served = _served()
    served[Ecosystem.CARGO]["rustix"] = frozenset({"1.1.6"})
    stuff = Stuff(served)
    release = Package(Ecosystem.CARGO, "laputa-ptytest", "0.5.1")

    report = mirror.mirror_crates(
        [release],
        runner=stuff.run,
        policy=POLICY,
        read=stuff.read,
        wait=_no_wait,
        holds={(Ecosystem.CARGO, *mirror._key(release)): "breaks the pty harness"},
    )

    assert report.failures == ["cargo:laputa-ptytest@0.5.1 held, not published: breaks the pty harness"]
    assert (report.published, stuff.calls) == (set(), [])


def test_forget_latest_by_name_drops_only_those_packages_on_those_registries() -> None:
    native = POLICY.cargo_native
    with audit.audit_cache() as cache:
        cache["latest"] = {
            f"crates:{CARGO}:laputa-ptytest:0.4.0": {"version": "0.4.0", "fetched_at": 1e12},
            f"crates:{native}:laputa-ptytest:0.4.0": {"version": "0.4.0", "fetched_at": 1e12},
            f"crates:{CARGO}:laputa-ptytest-support:0.4.0": {"version": "0.4.0", "fetched_at": 1e12},
            f"crates:{CARGO}:rustybench:0.4.0": {"version": "0.4.0", "fetched_at": 1e12},
            "crates:laputa-ptytest:0.4.0": {"version": "0.5.1", "fetched_at": 1e12},
        }

    assert audit.forget_latest((CARGO, native), names=["Laputa-Ptytest"]) == 2

    with audit.audit_cache() as cache:
        assert sorted(cache["latest"]) == [
            "crates:laputa-ptytest:0.4.0",
            f"crates:{CARGO}:laputa-ptytest-support:0.4.0",
            f"crates:{CARGO}:rustybench:0.4.0",
        ]


UNCHECKSUMMED = """
[[package]]
name = "autocfg"
version = "1.5.1"
source = "registry+https://github.com/rust-lang/crates.io-index"

[[package]]
name = "itoa"
version = "1.0.0"
source = "registry+https://github.com/rust-lang/crates.io-index"
checksum = "dd"
"""

CHECKSUMMED_AUTOCFG = """
[[package]]
name = "autocfg"
version = "1.5.1"
source = "registry+https://github.com/rust-lang/crates.io-index"
checksum = "ee"
"""


def _strict_stuff(stuff: Stuff):
    """Behave like `stuff publish cargo --lockfile`, which exits 4 on a crates.io package without a checksum."""

    def run(argv: Sequence[str]) -> subprocess.CompletedProcess[str]:
        for index, value in enumerate(argv):
            if value != "--lockfile":
                continue
            for package in tomllib.loads(Path(argv[index + 1]).read_text(encoding="utf-8")).get("package", []):
                if "crates.io" in package.get("source", "") and "checksum" not in package:
                    stuff.calls.append(list(argv))
                    detail = f"package {package['name']} missing checksum\n"
                    return subprocess.CompletedProcess(list(argv), 4, "", detail)
        return stuff.run(argv)

    return run


def _two_cargo_repositories(tmp_path: Path, monkeypatch: pytest.MonkeyPatch, first: str, second: str) -> tuple[
    Catalog, list[Repository], Path
]:
    for name, extra in (("one", first), ("two", second)):
        root = _checkout(tmp_path, name)
        (root / "Cargo.lock").write_text(
            (root / "Cargo.lock").read_text(encoding="utf-8") + extra, encoding="utf-8"
        )
    repositories = [_repository("one"), _repository("two")]
    monkeypatch.setattr(audit_upgrades, "upgrade_in_sandbox", lambda *_, **__: False)
    monkeypatch.setattr(mirror, "_project_id", lambda repository, *_: f"acme-{repository.id.name}")
    return _catalog(tmp_path, *repositories), repositories, tmp_path / "repos" / "two" / "Cargo.lock"


def _published_cargo_lockfiles(stuff: Stuff) -> list[Path]:
    (call,) = [call for call in stuff.calls if call[2] == "cargo"]
    return [Path(call[index + 1]) for index, value in enumerate(call) if value == "--lockfile"]


def test_lockfile_entries_without_a_checksum_are_left_out_and_never_force_the_serial_path(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    catalog, repositories, broken = _two_cargo_repositories(
        tmp_path,
        monkeypatch,
        '\n[[package]]\nname = "libc"\nversion = "0.2.0"\n'
        'source = "registry+https://github.com/rust-lang/crates.io-index"\nchecksum = "ff"\n',
        UNCHECKSUMMED,
    )
    original = broken.read_text(encoding="utf-8")
    plan = mirror.plan(catalog, repositories, POLICY, _served(), tmp_path / "scratch")
    assert plan.failures == []
    assert plan.missing == {Package(Ecosystem.CARGO, "libc", "0.2.0"), Package(Ecosystem.CARGO, "itoa", "1.0.0")}
    assert (
        "  acme-two: 1 without a Cargo.lock checksum, not published: autocfg 1.5.1" in mirror.summary(plan)
    )
    stuff = Stuff(_served())
    assert mirror.publish(plan, _strict_stuff(stuff)) == []
    assert len([call for call in stuff.calls if call[2] == "cargo"]) == 1
    verified = next(path for path in _published_cargo_lockfiles(stuff) if path.is_relative_to(tmp_path / "scratch"))
    kept = tomllib.loads(verified.read_text(encoding="utf-8"))["package"]
    assert {(package["name"], package["version"], package["checksum"]) for package in kept} == {
        ("itoa", "1.0.0", "dd"),
        ("rustybench", "0.4.0", "aa"),
    }
    assert broken.read_text(encoding="utf-8") == original


def test_a_package_without_a_checksum_in_one_lockfile_is_still_published_from_one_that_pins_it(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    catalog, repositories, _ = _two_cargo_repositories(tmp_path, monkeypatch, CHECKSUMMED_AUTOCFG, UNCHECKSUMMED)
    plan = mirror.plan(catalog, repositories, POLICY, _served(), tmp_path / "scratch")
    assert Package(Ecosystem.CARGO, "autocfg", "1.5.1") in plan.missing
    stuff = Stuff(_served())
    assert mirror.publish(plan, _strict_stuff(stuff)) == []
    assert len([call for call in stuff.calls if call[2] == "cargo"]) == 1
    assert mirror.is_served(Package(Ecosystem.CARGO, "autocfg", "1.5.1"), stuff.served)


def _comparator(root: Path, requires_python: str | None) -> Path:
    """A nested uv project locking urllib3 2.5.0, with the given top-level requires-python."""
    comparator = root / "campaign" / "comparators" / "omlx"
    comparator.mkdir(parents=True)
    header = "version = 1\n" + (f'requires-python = "{requires_python}"\n' if requires_python is not None else "")
    body = f'\n[[package]]\nname = "urllib3"\nversion = "2.5.0"\nsource = {{ registry = "{PYPI}" }}\n'
    (comparator / "uv.lock").write_text(header + body, encoding="utf-8")
    return comparator


URLLIB3 = Package(Ecosystem.PYPI, "urllib3", "2.5.0")


@pytest.mark.parametrize("requires_python", [">=3.13", ">=3.15", ">=3.11, <3.16", ">3.15", None])
def test_a_uv_lock_admitting_python_3_15_or_naming_no_requires_python_is_mirrored(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, requires_python: str | None
) -> None:
    _comparator(_checkout(tmp_path), requires_python)
    repository = _repository()
    _upstream_relock(monkeypatch, [])
    plan = mirror.plan(_catalog(tmp_path, repository), [repository], POLICY, _served(), tmp_path / "scratch")
    assert URLLIB3 in plan.missing
    assert plan.skipped == []
    assert not any("skipped" in line for line in mirror.summary(plan))


@pytest.mark.parametrize("requires_python", ["==3.13.*", "<3.15", ">=3.10, <3.15", ">=3.16"])
def test_a_uv_lock_whose_requires_python_excludes_python_3_15_is_skipped_and_reported(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, requires_python: str
) -> None:
    _comparator(_checkout(tmp_path), requires_python)
    repository = _repository()
    _upstream_relock(monkeypatch, [])
    plan = mirror.plan(_catalog(tmp_path, repository), [repository], POLICY, _served(), tmp_path / "scratch")
    assert URLLIB3 not in plan.missing
    assert Package(Ecosystem.PYPI, "requests", "2.33.0") in plan.missing
    assert plan.skipped == [mirror.SkippedLockfile("acme/demo", "campaign/comparators/omlx/uv.lock", requires_python)]
    assert plan.failures == []
    assert mirror.summary(plan)[-2:] == [
        "pypi: 1 uv.lock skipped, requires-python excludes Python 3.15",
        f"  acme/demo: campaign/comparators/omlx/uv.lock ({requires_python})",
    ]


def test_a_skipped_uv_lock_is_reported_even_when_nothing_is_missing(tmp_path: Path) -> None:
    plan = mirror.Plan(skipped=[mirror.SkippedLockfile("acme/demo", "uv.lock", "==3.13.*")])
    assert mirror.summary(plan) == [
        "stuff already serves every locked and upgradable version",
        "pypi: 1 uv.lock skipped, requires-python excludes Python 3.15",
        "  acme/demo: uv.lock (==3.13.*)",
    ]


@pytest.mark.parametrize(
    ("requires_python", "message"), [('">=3.x"', "not a valid specifier set"), ("315", "must be a string")]
)
def test_a_uv_lock_with_a_malformed_requires_python_fails_its_repository_instead_of_being_skipped(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, requires_python: str, message: str
) -> None:
    comparator = _comparator(_checkout(tmp_path), None)
    lock = comparator / "uv.lock"
    lock.write_text(lock.read_text().replace("version = 1\n", f"version = 1\nrequires-python = {requires_python}\n", 1))
    repository = _repository()
    _upstream_relock(monkeypatch, [])
    plan = mirror.plan(_catalog(tmp_path, repository), [repository], POLICY, _served(), tmp_path / "scratch")
    assert plan.skipped == []
    assert URLLIB3 not in plan.missing
    assert len(plan.failures) == 1
    assert plan.failures[0].startswith("acme/demo: campaign/comparators/omlx/uv.lock: requires-python")
    assert message in plan.failures[0]
