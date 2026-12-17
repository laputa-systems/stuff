from __future__ import annotations

import hashlib
import subprocess
from pathlib import Path

import pytest

from repomod import alpine_repository, paths
from repomod.alpine_repository import AlpineRepository, Manifest, Package
from repomod.rules import rules
from repomod.rules.registry_sources import load_registry_policy
from repomod.types import Finding, RepoId, Repository

BASE = "https://mirror.example/current/alpine/"
MAIN = f"{BASE}v3.24/main"
COMMUNITY = f"{BASE}v3.24/community"
FLAGS = f"--repository={MAIN} --repository={COMMUNITY}"
KEY_SHA = hashlib.sha256(b"fixture").hexdigest()
KEY = f"ADD --checksum=sha256:{KEY_SHA} {BASE}keys/stuff-078fd572.rsa.pub /etc/apk/keys/stuff-078fd572.rsa.pub"


rule = next(item for item in rules() if item.id == "alpine-apk-repository")


def plan_files(root: Path) -> dict[str, str]:
    assert rule.fix is not None
    return rule.fix(root, repository())


def served(*pins: str) -> AlpineRepository:
    packages = [
        Package(arch, name, version, "main", f"https://dl-cdn.example/{name}.apk", "a" * 64)
        for name, version in (pin.split("=") for pin in pins)
        for arch in alpine_repository.ARCHES
    ]
    return AlpineRepository(BASE, Manifest("v3.24", "keys/stuff-078fd572.rsa.pub", tuple(sorted(packages))), KEY_SHA)


@pytest.fixture
def alpine(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> AlpineRepository:
    repository = served("make=4.4.1-r4", "bash=5.3.9-r1")
    fleet = tmp_path / "fleet"
    fleet.mkdir()
    registries = (paths.FLEET / "registries.toml").read_text()
    mirror_url = load_registry_policy().artifact_mirror
    (fleet / "registries.toml").write_text(registries.replace(mirror_url, BASE.removesuffix("alpine/")))
    mirror = tmp_path / "mirror"
    (mirror / "keys").mkdir(parents=True)
    (mirror / repository.manifest.key).write_bytes(b"fixture")
    (mirror / "alpine.toml").write_text(alpine_repository.render_manifest(repository.manifest))
    monkeypatch.setattr(paths, "CATALOG", fleet / "catalog.toml")
    return repository


def checkout(tmp_path: Path, files: dict[str, str]) -> Path:
    root = tmp_path / "repo"
    for relative, text in files.items():
        (root / relative).parent.mkdir(parents=True, exist_ok=True)
        (root / relative).write_text(text, encoding="utf-8")
    subprocess.run(["git", "init", "-q", str(root)], check=True)
    subprocess.run(["git", "-C", str(root), "add", "."], check=True)
    return root


def repository(tags: tuple[str, ...] = ("tool",)) -> Repository:
    return Repository(RepoId.parse("acme/demo"), tags)


def summary(findings: list[Finding]) -> list[tuple[str | None, int | None, bool, str]]:
    return [(finding.file, finding.line, finding.fixable, finding.message) for finding in findings]


def test_dockerfile_pins_get_the_repository_and_key_and_unserved_pins_are_reported(
    tmp_path: Path, alpine: AlpineRepository
) -> None:
    dockerfile = (
        "FROM alpine:3.24 AS build\n"
        "RUN apk add --no-cache \\\n"
        "    make=4.4.1-r4 \\\n"
        "    file=5.47-r2\n"
        "RUN apk add git\n"
        "FROM build AS test\n"
        "RUN apk add bash=5.3.9-r1\n"
    )
    root = checkout(tmp_path, {"docker/Dockerfile.test": dockerfile})

    assert summary(rule.check(root, repository())) == [
        (
            "docker/Dockerfile.test",
            2,
            False,
            "apk pin file=5.47-r2 is not in the stuff Alpine repository for x86_64 and aarch64; "
            "add it with `repomod deps apks --write` in stuff and publish the mirror, "
            "or repin it if Alpine no longer serves it",
        ),
        (
            "docker/Dockerfile.test",
            2,
            True,
            f"apk add pins make=4.4.1-r4 without the stuff Alpine repository; add {FLAGS}",
        ),
        (
            "docker/Dockerfile.test",
            7,
            True,
            f"apk add pins bash=5.3.9-r1 without the stuff Alpine repository; add {FLAGS}",
        ),
        (
            "docker/Dockerfile.test",
            1,
            True,
            f"stage installs pinned apk packages without the stuff Alpine key; add `{KEY}`",
        ),
    ]
    plan = plan_files(root)
    assert plan == {
        "docker/Dockerfile.test": (
            "FROM alpine:3.24 AS build\n"
            f"{KEY}\n"
            f"RUN apk add --no-cache {FLAGS} \\\n"
            "    make=4.4.1-r4 \\\n"
            "    file=5.47-r2\n"
            "RUN apk add git\n"
            "FROM build AS test\n"
            f"RUN apk add {FLAGS} bash=5.3.9-r1\n"
        )
    }
    (root / "docker/Dockerfile.test").write_text(plan["docker/Dockerfile.test"], encoding="utf-8")
    assert [finding.fixable for finding in rule.check(root, repository())] == [False]


def test_a_stale_key_is_replaced_and_an_unrelated_stage_gets_its_own(tmp_path: Path, alpine: AlpineRepository) -> None:
    stale = KEY.replace(KEY_SHA, "c" * 64)
    dockerfile = (
        "FROM alpine AS one\n"
        f"{stale}\n"
        f"RUN apk add {FLAGS} make=4.4.1-r4\n"
        "FROM alpine AS two\n"
        f"RUN apk add -X {MAIN} --repository {COMMUNITY} bash=5.3.9-r1\n"
    )
    root = checkout(tmp_path, {"Dockerfile": dockerfile})

    assert [finding.line for finding in rule.check(root, repository())] == [1, 4]
    assert plan_files(root) == {
        "Dockerfile": (
            "FROM alpine AS one\n"
            f"{KEY}\n"
            f"RUN apk add {FLAGS} make=4.4.1-r4\n"
            "FROM alpine AS two\n"
            f"{KEY}\n"
            f"RUN apk add -X {MAIN} --repository {COMMUNITY} bash=5.3.9-r1\n"
        )
    }


def test_installed_key_and_repositories_pass(tmp_path: Path, alpine: AlpineRepository) -> None:
    dockerfile = (
        f"ARG MIRROR={BASE}v3.24\nFROM alpine\n{KEY}\n"
        "RUN apk add --repository=$MIRROR/main --repository=${MIRROR}/community make=4.4.1-r4\n"
    )
    root = checkout(tmp_path, {"Dockerfile": dockerfile})

    assert rule.check(root, repository()) == []
    assert rule.check(root, repository(("fork",))) == []


def test_scripts_and_workflows_need_a_manual_migration(tmp_path: Path, alpine: AlpineRepository) -> None:
    root = checkout(
        tmp_path,
        {
            "scripts/build.sh": "apk add --no-cache make=4.4.1-r4\n",
            ".github/workflows/ci.yml": f"      - run: apk add {FLAGS} bash=5.3.9-r1\n",
        },
    )

    findings = rule.check(root, repository())
    assert [(finding.file, finding.line, finding.fixable) for finding in findings] == [("scripts/build.sh", 1, False)]
    assert findings[0].message.startswith(f"pinned apk add must install from the stuff Alpine repository: pass {FLAGS}")
    assert plan_files(root) == {}


def test_shipped_repository_is_the_approved_policy_url() -> None:
    shipped = alpine_repository.current()
    policy = load_registry_policy()

    assert shipped.base == policy.artifact_alpine
    assert shipped.repository_urls == (
        f"{policy.artifact_alpine}{shipped.manifest.branch}/main",
        f"{policy.artifact_alpine}{shipped.manifest.branch}/community",
    )
    assert (alpine_repository.MANIFEST.parent / shipped.manifest.key).is_file()


def test_a_base_on_another_alpine_branch_is_not_migrated(tmp_path: Path, alpine: AlpineRepository) -> None:
    root = checkout(tmp_path, {"Dockerfile": "FROM alpine:3.22 AS old\nFROM old\nRUN apk add make=4.4.1-r4\n"})

    assert summary(rule.check(root, repository())) == [
        (
            "Dockerfile",
            3,
            False,
            "apk add pins make=4.4.1-r4 on alpine:3.22; the stuff Alpine repository serves only v3.24, "
            "so move the base to v3.24 first",
        )
    ]
    assert plan_files(root) == {}
