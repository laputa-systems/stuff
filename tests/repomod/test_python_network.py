from __future__ import annotations

from pathlib import Path

import pytest

from repomod.rules import rules
from repomod.types import Finding, RepoId, Repository


def _findings(root: Path, files: dict[str, str]) -> list[Finding]:
    for name, source in files.items():
        path = root / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(source, encoding="utf-8")
    rule = next(rule for rule in rules() if rule.id == "python-network-tests")
    return rule.check(root, Repository(RepoId("owner", "repo"), ("python",)))


def test_network_test_without_marker_is_reported(tmp_path: Path) -> None:
    findings = _findings(tmp_path, {
        "tests/test_fetch.py": (
            "import requests\n"
            "\n"
            "\n"
            "def test_fetch() -> None:\n"
            "    requests.get('https://example.com')\n"
        ),
    })
    assert [(item.file, item.line, item.severity) for item in findings] == [
        ("tests/test_fetch.py", 5, "warning"),
    ]
    assert "test_fetch calls requests.get without @pytest.mark.enable_network" in findings[0].message


@pytest.mark.parametrize(
    ("prologue", "decorator", "call", "api"),
    [
        ("import pytest\nfrom socket import socket as connection", "@pytest.mark.enable_network", "connection()",
         "socket.socket"),
        ("import pytest\nfrom urllib.request import urlopen", "@pytest.mark.enable_network",
         "urlopen('https://example.com')", "urllib.request.urlopen"),
        ("import pytest\nimport httpx as http", "@pytest.mark.enable_network",
         "http.get('https://example.com')", "httpx.get"),
        ("from pytest import mark\nimport requests as client", "@mark.enable_network",
         "client.get('https://example.com')", "requests.get"),
    ],
)
def test_network_apis_are_detected_and_a_reasoned_marker_passes(
    tmp_path: Path, prologue: str, decorator: str, call: str, api: str
) -> None:
    marked = (
        f"{prologue}\n\n\n"
        f"{decorator}  # example.com is the only live dependency\n"
        "def test_live() -> None:\n"
        f"    {call}\n"
    )
    unmarked = f"{prologue}\n\n\ndef test_live() -> None:\n    {call}\n"
    assert _findings(tmp_path, {"tests/test_live.py": marked}) == []
    findings = _findings(tmp_path, {"tests/test_live.py": unmarked})
    assert len(findings) == 1
    assert api in findings[0].message
    assert "@pytest.mark.enable_network" in findings[0].message


def test_marker_without_a_nearby_reason_is_reported(tmp_path: Path) -> None:
    findings = _findings(tmp_path, {
        "tests/test_live.py": (
            "import pytest\nimport requests\n\n\n"
            "@pytest.mark.enable_network\n"
            "def test_get() -> None:\n"
            "    requests.get('https://example.com')\n"
        ),
    })
    assert len(findings) == 1
    assert "has no nearby reason comment" in findings[0].message


def test_module_and_class_markers_pass_with_reasons(tmp_path: Path) -> None:
    assert _findings(tmp_path, {
        "tests/test_module.py": (
            "import pytest\nimport requests\n\n"
            "# the suite reads the live registry\n"
            "pytestmark = pytest.mark.enable_network\n\n\n"
            "def test_get() -> None:\n"
            "    requests.get('https://example.com')\n"
        ),
        "tests/test_class.py": (
            "import pytest\nimport socket\n\n\n"
            "@pytest.mark.enable_network  # binds a loopback listener\n"
            "class TestServer:\n"
            "    def test_bind(self) -> None:\n"
            "        socket.socket()\n"
        ),
    }) == []


def test_helpers_conftest_and_non_network_modules_are_ignored(tmp_path: Path) -> None:
    assert _findings(tmp_path, {
        "tests/conftest.py": "import socket\n\n\ndef fixture() -> None:\n    socket.socket()\n",
        "tests/helpers.py": "import requests\n\n\ndef fetch() -> None:\n    requests.get('https://example.com')\n",
        "tests/test_parse.py": (
            "from urllib import parse\n\n\n"
            "def test_quote() -> None:\n"
            "    parse.quote('value')\n"
        ),
        "src/app/network.py": "import requests\n\n\ndef fetch() -> None:\n    requests.get('https://example.com')\n",
        "rust-cpython/stage/lib/python3.16/test/test_socket.py": (
            "import socket\n\n\ndef test_bind() -> None:\n    socket.socket()\n"
        ),
        ".work/tests/test_socket.py": "import socket\n\n\ndef test_bind() -> None:\n    socket.socket()\n",
    }) == []


def test_shadowed_network_module_is_not_reported(tmp_path: Path) -> None:
    findings = _findings(tmp_path, {
        "tests/test_live.py": (
            "import requests\n\n\n"
            "def test_get(requests) -> None:\n"
            "    requests.get('https://example.com')\n"
        ),
    })
    assert findings == []


def test_unparseable_test_file_is_operational(tmp_path: Path) -> None:
    findings = _findings(tmp_path, {"tests/test_broken.py": "def test_broken(:\n"})
    assert [item.kind for item in findings] == ["operational"]
