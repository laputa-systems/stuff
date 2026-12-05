import importlib.util
import json
import sys
import textwrap
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location("owned_tools_script", ROOT / "scripts/owned-tools.py")
assert spec
assert spec.loader
module = importlib.util.module_from_spec(spec)
spec.loader.exec_module(module)


def _program(directory: Path, name: str, version_line: str) -> Path:
    directory.mkdir(parents=True, exist_ok=True)
    program = directory / name
    program.write_text(f"#!/bin/sh\necho '{version_line}'\n")
    program.chmod(0o755)
    return program


def _installed(tmp_path: Path, version_line: str = "Python 3.15.1") :
    program_dir = tmp_path / "cache/cpython/digest/python/bin"
    _program(program_dir, "python3", version_line)
    return module.Installed("cpython", "release-abc", "3.15.1", program_dir, ("python3",))


def test_prove_records_the_selected_programs(tmp_path):
    item = _installed(tmp_path)
    _program(tmp_path / "system", "python3", "Python 3.15.1")
    receipt = module.prove([item], f"{item.program_dir}:{tmp_path / 'system'}")
    assert receipt == {
        "schema": 1,
        "tools": {
            "cpython": {
                "programs": {"python3": str(item.program_dir / "python3")},
                "tag": "release-abc",
                "version": "3.15.1",
            }
        },
    }


def test_prove_rejects_a_copy_ahead_of_the_locked_one(tmp_path):
    item = _installed(tmp_path)
    _program(tmp_path / "system", "python3", "Python 3.15.1")
    with pytest.raises(module.SelectionError, match=r"resolves to .*system/python3, not the locked"):
        module.prove([item], f"{tmp_path / 'system'}:{item.program_dir}")


def test_prove_rejects_a_program_missing_from_path(tmp_path):
    item = _installed(tmp_path)
    with pytest.raises(module.SelectionError, match="python3 is not on PATH"):
        module.prove([item], str(tmp_path / "elsewhere"))


@pytest.mark.parametrize("line", ["Python 3.15.10", "Python 3.15.0", "Python 13.15.1"])
def test_prove_rejects_another_version(tmp_path, line):
    item = _installed(tmp_path, line)
    with pytest.raises(module.SelectionError, match=r"want 3\.15\.1"):
        module.prove([item], str(item.program_dir))


def test_prove_skips_the_version_of_an_unversioned_tool(tmp_path):
    program_dir = tmp_path / "cache/kache/digest"
    _program(program_dir, "kache", "kache")
    _program(program_dir, "kache-engine", "engine")
    item = module.Installed("kache", "release-k", "", program_dir, ("kache", "kache-engine"))
    receipt = module.prove([item], str(program_dir))
    assert sorted(receipt["tools"]["kache"]["programs"]) == ["kache", "kache-engine"]


def _selected(tmp_path: Path):
    item = _installed(tmp_path)
    return module.prove([item], str(item.program_dir))


def test_check_receipt_accepts_the_same_selection(tmp_path):
    selected = _selected(tmp_path)
    module.check_receipt(json.loads(json.dumps(selected)), selected)


@pytest.mark.parametrize(
    ("change", "message"),
    [
        (lambda tools: tools.pop("cpython"), "does not record it"),
        (lambda tools: tools["cpython"].update(tag="release-old"), "records tag 'release-old'"),
        (
            lambda tools: tools["cpython"]["programs"].update(python3="/usr/bin/python3"),
            "records python3 at /usr/bin/python3",
        ),
    ],
)
def test_check_receipt_rejects_a_different_selection(tmp_path, change, message):
    selected = _selected(tmp_path)
    receipt = json.loads(json.dumps(selected))
    change(receipt["tools"])
    with pytest.raises(module.SelectionError, match=message):
        module.check_receipt(receipt, selected)


def test_check_receipt_rejects_another_schema(tmp_path):
    with pytest.raises(module.SelectionError, match="schema 1"):
        module.check_receipt({"schema": 2, "tools": {}}, _selected(tmp_path))


def test_shell_lines_quote_the_directories_and_set_cis_uv_settings():
    lines = module.shell_lines([Path("/a b/bin"), Path("/c")])
    assert lines.splitlines() == [
        "export PATH='/a b/bin:/c':\"$PATH\"",
        "export UV_PYTHON_DOWNLOADS=never",
        "export UV_PYTHON_PREFERENCE=only-system",
    ]


def test_ci_env_matches_the_ci_workflow():
    workflow = (ROOT / ".github/workflows/ci.yml").read_text()
    for name, value in module.CI_ENV.items():
        assert f"  {name}: {value}\n" in workflow


def test_default_tools_take_the_hosts_tools_and_fold_kache_engine():
    names = ["cpython", "kache", "kache-engine", "llvm"]
    assert module.default_tools(names, lambda name: name != "llvm") == ["cpython", "kache"]
    assert module.default_tools(["kache-engine"], lambda name: True) == ["kache-engine"]


STUB = textwrap.dedent(
    '''
    from dataclasses import dataclass
    from pathlib import Path


    class ToolError(Exception):
        pass


    @dataclass(frozen=True)
    class Entry:
        tag: str
        version: str
        assets: dict


    @dataclass(frozen=True)
    class Spec:
        programs: tuple


    class Lock:
        def __init__(self, entries):
            self.entries = entries

        def entry(self, name):
            if name not in self.entries:
                raise ToolError(f"no entry for tool {name!r}")
            return self.entries[name]


    PROGRAMS = {"cpython": ("python3",), "llvm": ("clang",)}
    VERSIONS = {"cpython": "3.15.1", "llvm": "23.1.5"}


    def load_lock(path):
        assets = {"cpython": {"host": {}}, "llvm": {"other": {}}}
        return Lock({name: Entry(f"release-{name}", VERSIONS[name], assets[name]) for name in PROGRAMS})


    def spec_for(name):
        return Spec(PROGRAMS[name])


    def _dir(cache, name):
        return Path(cache) / name / "digest" / "bin"


    def install(lock, name, cache):
        directory = _dir(cache, name)
        directory.mkdir(parents=True, exist_ok=True)
        for program in PROGRAMS[name]:
            path = directory / program
            path.write_text(f"#!/bin/sh\\necho '{program} {VERSIONS[name]}'\\n")
            path.chmod(0o755)
        return directory


    def cached(lock, name, cache):
        directory = _dir(cache, name)
        if not directory.is_dir():
            raise ToolError(f"{name}: locked tool is not installed; run buildlib tools install")
        return directory
    '''
)


@pytest.fixture
def buildlib(tmp_path, monkeypatch):
    package = tmp_path / "stub/buildlib"
    package.mkdir(parents=True)
    (package / "__init__.py").write_text("")
    (package / "tools.py").write_text(STUB)
    (package / "locks.py").write_text("class LockError(Exception): ...\nclass FetchError(Exception): ...\n")
    (package / "targets.py").write_text(
        "class UnsupportedTargetError(Exception): ...\n"
        "class Target:\n    triple = 'host'\n"
        "def native_target():\n    return Target()\n"
    )
    monkeypatch.syspath_prepend(str(tmp_path / "stub"))
    for name in [name for name in sys.modules if name == "buildlib" or name.startswith("buildlib.")]:
        monkeypatch.delitem(sys.modules, name)
    yield tmp_path / "cache"
    for name in [name for name in sys.modules if name == "buildlib" or name.startswith("buildlib.")]:
        del sys.modules[name]


def test_install_selects_the_hosts_tools_and_prints_shell_lines(buildlib, tmp_path, monkeypatch, capsys):
    monkeypatch.setenv("PATH", "/usr/bin")
    receipt = tmp_path / "out/selected.json"
    assert module.main(["install", "--cache", str(buildlib), "--receipt", str(receipt)]) == 0
    out = capsys.readouterr().out
    assert out.splitlines()[0] == f"export PATH={buildlib}/cpython/digest/bin:\"$PATH\""
    recorded = json.loads(receipt.read_text())
    assert list(recorded["tools"]) == ["cpython"]
    assert recorded["tools"]["cpython"]["programs"] == {"python3": f"{buildlib}/cpython/digest/bin/python3"}


def test_prove_checks_the_buildlib_receipt(buildlib, tmp_path, monkeypatch, capsys):
    monkeypatch.setenv("PATH", "/usr/bin")
    assert module.main(["install", "cpython", "--cache", str(buildlib)]) == 0
    monkeypatch.setenv("PATH", f"{buildlib}/cpython/digest/bin:/usr/bin")
    receipt = tmp_path / "selected.json"
    old = {"programs": {}, "tag": "release-old", "version": "3.15.1"}
    receipt.write_text(json.dumps({"schema": 1, "tools": {"cpython": old}}))
    capsys.readouterr()
    assert module.main(["prove", "cpython", "--cache", str(buildlib), "--buildlib-receipt", str(receipt)]) == 1
    assert "records tag 'release-old'" in capsys.readouterr().err
    receipt.unlink()
    assert module.main(["prove", "cpython", "--cache", str(buildlib), "--buildlib-receipt", str(receipt)]) == 1
    assert "buildlib setup wrote no receipt" in capsys.readouterr().err
    assert module.main(["prove", "cpython", "--cache", str(buildlib)]) == 0
    assert json.loads(capsys.readouterr().out)["tools"]["cpython"]["tag"] == "release-cpython"


def test_prove_fails_for_a_tool_that_is_not_installed(buildlib, capsys):
    assert module.main(["prove", "llvm", "--cache", str(buildlib)]) == 1
    assert "llvm: locked tool is not installed" in capsys.readouterr().err


def test_bare_invocation_prints_help_and_examples_parse(capsys):
    assert module.main([]) == 0
    out = capsys.readouterr().out
    assert "install" in out
    assert "prove" in out
    parser = module._parser()
    for example in module.EXAMPLES.values():
        command = example.split("owned-tools.py ", 1)[1].rstrip(')"\\')
        argv = command.replace('"$RUNNER_TEMP/laputa-tools"', "/tmp/cache").split()
        parser.parse_args(argv)


def test_usage_errors_exit_2():
    with pytest.raises(SystemExit) as error:
        module.main(["prove"])
    assert error.value.code == 2
