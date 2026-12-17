from __future__ import annotations

import datetime
import json
import shutil
import subprocess
import sys
from pathlib import Path

import pytest

from repomod import cli, paths, xsh_runtime
from repomod.dependencies.graph import load_inventory
from repomod.upgrades.manifest import load_manifest

CLI = paths.ROOT / "xsh" / "upgrades" / "cli.xsh"


@pytest.fixture
def xsh() -> str:
    executable = shutil.which("xsh")
    if executable is None:
        pytest.skip("install the pinned XSH release and add xsh to PATH")
    return executable


def run_xsh(xsh: str, args: list[str]) -> subprocess.CompletedProcess[str]:
    return subprocess.run([xsh, CLI, *args], cwd=paths.ROOT, capture_output=True, text=True, timeout=60, check=False)


@pytest.mark.parametrize("command", [
    "validate --json", "graph --json", "plan --json", "explain --producer acme/a --consumer acme/b",
    "baseline --status status.json", "check --plan plan.json --evidence result.json",
])
def test_installed_upgrades_dispatch(
    command: str, tmp_path: Path, monkeypatch: pytest.MonkeyPatch, capfd: pytest.CaptureFixture[str],
) -> None:
    launcher = tmp_path / "xsh"
    launcher.write_text('#!/bin/sh\nprintf "%s\\n" "$@"\nexit 7\n')
    launcher.chmod(0o755)
    monkeypatch.setattr(xsh_runtime, "executable", lambda: launcher)
    monkeypatch.delenv("REPOMOD_ENGINE", raising=False)
    monkeypatch.setattr(sys, "argv", ["repomod", "upgrades", *command.split()])
    assert cli.main() == 7
    arguments = capfd.readouterr().out.splitlines()
    assert arguments[:2] == [str(CLI), command.split()[0]]
    if command.startswith("baseline"):
        assert arguments[2:] == ["--status=status.json"]
    else:
        assert f"--manifest={paths.FLEET / 'upgrades.toml'}" in arguments
        assert f"--inventory={paths.INVENTORY}" in arguments
    monkeypatch.setenv("REPOMOD_ENGINE", "python")
    assert cli.main() == 2
    assert capfd.readouterr().err == "repomod: upgrades runs only in XSH: unset REPOMOD_ENGINE\n"


def test_installed_upgrades_with_toml_hold_dates(
    xsh: str, tmp_path: Path, inputs: Path, monkeypatch: pytest.MonkeyPatch,
) -> None:
    manifest = inputs / "upgrades.toml"
    manifest.write_text(manifest.read_text() + (
        '[[holds]]\nrepository = "acme/a"\nreason = "pending review"\nreassess = "review"\nexpires = 2099-01-31\n'
    ))
    policy = load_manifest(manifest)
    assert policy.holds[0].expires == datetime.date(2099, 1, 31)
    actual = run_xsh(xsh, ["plan", *options(inputs), "--target", "acme/a=1.2.3", "--platform", "linux"])
    assert actual.returncode == 1, actual.stderr
    assert json.loads(actual.stdout)["targets"][0]["node"] == "acme/a"
    marker = tmp_path / "ran-xsh"
    launcher = tmp_path / "xsh"
    launcher.write_text(f'#!/bin/sh\nprintf "%s" "$2" > "{marker}"\nexec "{xsh}" "$@"\n')
    launcher.chmod(0o755)
    monkeypatch.delenv("REPOMOD_ENGINE", raising=False)
    entrypoint = (
        "import sys; from pathlib import Path; from repomod import cli, paths, xsh_runtime; "
        "launcher = Path(sys.argv.pop(1)); xsh_runtime.executable = lambda: launcher; "
        "paths.CATALOG = Path(sys.argv.pop(1)); paths.INVENTORY = Path(sys.argv.pop(1)); "
        "raise SystemExit(cli.main())"
    )
    installed = subprocess.run(
        [sys.executable, "-c", entrypoint, launcher, inputs / "catalog.toml", inputs / "inventory",
         "upgrades", "validate", "--json", "--manifest", manifest], cwd=paths.ROOT,
        capture_output=True, text=True, timeout=60, check=False,
    )
    assert installed.returncode == 0, installed.stderr
    assert marker.read_text() == "validate"


@pytest.mark.parametrize("expires", ["123", "2027-01-31T12:00:00Z"])
def test_invalid_hold_expiry(xsh: str, inputs: Path, expires: str) -> None:
    path = inputs / "upgrades.toml"
    path.write_text(path.read_text() + (
        '[[holds]]\nrepository = "acme/a"\nreason = "pending review"\nreassess = "review"\n'
        f"expires = {expires}\n"
    ))
    with pytest.raises(ValueError, match=r"holds\[0\].expires: must be a TOML date"):
        load_manifest(path)
    actual = run_xsh(xsh, ["validate", *options(inputs)])
    assert actual.returncode == 1
    assert "holds[0].expires: must be a TOML date" in actual.stderr


def test_expired_hold(xsh: str, inputs: Path) -> None:
    path = inputs / "upgrades.toml"
    path.write_text(path.read_text() + (
        '[[holds]]\nrepository = "acme/a"\nreason = "pending review"\nreassess = "review"\nexpires = 2000-01-01\n'
    ))
    actual = run_xsh(xsh, ["validate", *options(inputs)])
    assert actual.returncode == 1
    diagnostics = json.loads(actual.stdout)["diagnostics"]
    assert {"level": "error", "where": "holds[0]", "message": "expired on 2000-01-01; reassess: review"} in diagnostics


@pytest.mark.parametrize("operation", ["plan", "validate", "graph"])
def test_production_commands(xsh: str, operation: str, tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setenv("REPOMOD_ROOT", str(tmp_path))
    actual = run_xsh(xsh, [operation, "--json", "--catalog", str(paths.CATALOG)])
    assert actual.returncode == 0, actual.stderr
    result = json.loads(actual.stdout)
    if operation == "validate":
        assert result["ok"]
    elif operation == "graph":
        assert result["nodes"]
        assert result["edges"]
    else:
        assert result["id"]
        assert result["targets"] == []


def test_missing_manifest(xsh: str, tmp_path: Path) -> None:
    missing = tmp_path / "absent.toml"
    args = ["validate", "--json", "--manifest", str(missing)]
    actual = run_xsh(xsh, args)
    assert actual.returncode == 1
    assert actual.stdout == ""
    assert actual.stderr == f"error: {missing}: manifest not found\n"


@pytest.fixture
def inputs(tmp_path: Path) -> Path:
    catalog = tmp_path / "catalog.toml"
    catalog.write_text(
        f'version = 4\n[workspace]\nroot = "{tmp_path / "work"}"\npersonal_owner = "acme"\n'
        '[repos.acme]\na = ["tool"]\nb = ["tool"]\nc = ["tool"]\n',
    )
    policy_dir = tmp_path / "policy"
    policy_dir.mkdir()
    (policy_dir / "owned-tools.toml").write_text('owners = ["acme"]\n')
    manifest = tmp_path / "upgrades.toml"
    manifest.write_text(
        'version = 1\n'
        '[[edges]]\nprovider = "acme/a"\nconsumer = "acme/b"\nkind = "build"\nreason = "build input"\n'
        'evidence = {path = "Makefile", contains = "a"}\n'
        '[[edges]]\nprovider = "acme/b"\nconsumer = "acme/c"\nkind = "runtime"\nreason = "runtime input"\n'
        'evidence = {path = "Makefile", contains = "b"}\n',
    )
    inventory = tmp_path / "inventory"
    (inventory / "repos" / "acme").mkdir(parents=True)
    (inventory / "index.json").write_text(json.dumps({
        "schema": 1, "repositories": {"acme/a": {"commit": None, "state": "complete", "inputs_fingerprint": "a"}},
    }))
    (inventory / "repos" / "acme" / "a.json").write_text(json.dumps({
        "schema": 1, "repository": "acme/a", "tags": ["tool"], "inputs": [], "inputs_fingerprint": "a",
        "components": [{
            "purl": "pkg:github/acme/c", "name": "acme/c", "display_name": "acme/c", "ecosystem": "github",
        }],
        "instances": [{
            "id": "c", "component": "pkg:github/acme/c", "purl": "pkg:github/acme/c", "context": "",
            "first_party": False, "source_kind": "git",
        }],
        "edges": [{
            "from": ".:repo", "to": "c", "relation": "direct", "scope": "build", "optional": False,
            "condition": "target == apple", "source_kind": "git", "resolution": "resolved",
            "evidence": [{"path": "Makefile", "locator": "pin"}],
        }],
    }))
    return tmp_path


@pytest.mark.parametrize(
    ("platform", "repos", "selected"),
    [("apple", [], True), ("linux", [], True), ("linux", ["ACME/B"], False), ("linux", ["ACME/A"], True)],
)
def test_synthetic_plan(xsh: str, inputs: Path, platform: str, repos: list[str], selected: bool) -> None:
    target = "acme/a=1.2.3"
    actual = run_xsh(xsh, [
        "plan", *options(inputs), "--target", target, "--platform", platform,
        *(arg for repo in repos for arg in ("--repo", repo)),
    ])
    assert actual.returncode == int(selected), actual.stderr
    result = json.loads(actual.stdout)
    assert [item["node"] for item in result["targets"]] == (["acme/a"] if selected else [])
    assert bool(result["actions"]) == selected


def test_plan_text(xsh: str, inputs: Path) -> None:
    machine = run_xsh(xsh, ["plan", *options(inputs), "--target", "acme/a=1.2.3", "--platform", "linux"])
    expected = json.loads(machine.stdout)
    actual = run_xsh(xsh, [
        "plan", *[argument for argument in options(inputs) if argument != "--json"],
        "--target", "acme/a=1.2.3", "--platform", "linux",
    ])
    assert actual.returncode == 1, actual.stderr
    assert actual.stdout.splitlines()[0] == (
        f"plan {expected['id']}: 1 targets, {len(expected['actions'])} actions, concurrency {expected['concurrency']}"
    )
    assert "  wave 0 blocked  upgrade:acme/a @ 1.2.3" in actual.stdout.splitlines()


def test_unknown_node(xsh: str, inputs: Path) -> None:
    actual = run_xsh(xsh, [
        "plan", *options(inputs), "--target", "acme/missing=1.2.3",
    ])
    assert actual.returncode == 1
    assert "target acme/missing is not a graph node" in actual.stderr
    assert not actual.stdout


def options(inputs: Path) -> list[str]:
    return [
        "--manifest", str(inputs / "upgrades.toml"), "--inventory", str(inputs / "inventory"),
        "--catalog", str(inputs / "catalog.toml"), "--json",
    ]


def test_nested_percent_escapes_in_inventory(xsh: str, inputs: Path) -> None:
    path = inputs / "inventory" / "repos" / "acme" / "a.json"
    document = json.loads(path.read_text())
    document["instances"][0]["purl"] += "?check%73um=sha256%253Aa%2Bb%252Bc%20d"
    path.write_text(json.dumps(document))
    actual = run_xsh(xsh, ["graph", *options(inputs)])
    assert actual.returncode == 0, actual.stderr
    actual_edge = next(edge for edge in json.loads(actual.stdout)["edges"] if edge["status"] == "observed")
    assert actual_edge["digests"] == ["a+b+c d"]


def test_malformed_inventory_record(xsh: str, inputs: Path) -> None:
    path = inputs / "inventory" / "repos" / "acme" / "a.json"
    document = json.loads(path.read_text())
    document["instances"][0]["version"] = 123
    path.write_text(json.dumps(document))
    with pytest.raises(ValueError, match="version is malformed"):
        load_inventory(inputs / "inventory")
    actual = run_xsh(xsh, ["plan", *options(inputs)])
    assert actual.returncode == 1
    assert not actual.stdout
    assert actual.stderr


@pytest.mark.parametrize("consumer", ["acme/c", "acme/absent"])
def test_explain(xsh: str, inputs: Path, consumer: str) -> None:
    related = consumer == "acme/c"
    actual = run_xsh(xsh, ["explain", *options(inputs), "--producer", "acme/a", "--consumer", consumer])
    assert actual.returncode == int(not related), actual.stderr
    result = json.loads(actual.stdout)
    assert result["related"] is related
    assert bool(result["paths"]) is related


@pytest.mark.parametrize("with_rows", [False, True])
def test_baseline(xsh: str, tmp_path: Path, with_rows: bool) -> None:
    status = tmp_path / "status.json"
    rows = [] if not with_rows else [
        {"repository": "acme/a", "default_sha": "abc", "ci_sha": "abc", "ci_state": "passed"},
        {
            "repository": "acme/b", "default_sha": "abc", "ci_sha": "def", "ci_state": "failed",
            "open_prs": [
                {"number": 9, "mergeable": "CONFLICTING"}, {"number": 2, "mergeable": "CONFLICTING"},
            ],
            "upstream": {"parent": "other/repo", "behind_by": 4},
        },
    ]
    status.write_text(json.dumps(rows))
    actual = run_xsh(xsh, ["baseline", "--status", str(status)])
    assert actual.returncode == 0, actual.stderr
    repositories = json.loads(actual.stdout)["repositories"]
    assert sorted(repositories) == (["acme/a", "acme/b"] if with_rows else [])


@pytest.mark.parametrize("variant", ["empty", "skipped-milestone", "stale-input", "assessed"])
def test_evidence(xsh: str, inputs: Path, tmp_path: Path, variant: str) -> None:
    plan_file = tmp_path / "plan.json"
    evidence_file = tmp_path / "evidence.json"
    planned = run_xsh(xsh, ["plan", *options(inputs), "--target", "acme/a=abc", "--platform", "linux"])
    plan = json.loads(planned.stdout)
    records: list[dict[str, object]] = []
    if variant == "skipped-milestone":
        records.append({"action": "upgrade:acme/a", "milestone": "source-prepared", "result": "passed"})
    if variant == "assessed":
        records.append({
            "action": "upgrade:acme/a", "milestone": "researched", "result": "passed",
            "assessment": {
                "current": "before", "proposed": "abc", "sources": ["release notes"],
                "changes": [{"summary": "update", "disposition": "adopted"}],
            },
        })
    if variant == "stale-input":
        plan["fingerprints"]["inventory"] = "stale"
    document = {"schema": 1, "plan": plan["id"], "records": records}
    plan_file.write_text(json.dumps(plan))
    evidence_file.write_text(json.dumps(document))
    actual = run_xsh(xsh, ["check", *options(inputs), "--plan", str(plan_file), "--evidence", str(evidence_file)])
    ok = variant in {"empty", "assessed"}
    assert actual.returncode == int(not ok), actual.stderr
    assert json.loads(actual.stdout)["ok"] is ok
