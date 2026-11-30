from __future__ import annotations

import json

from repomod.dependencies.adapters.artifact_locks import ArtifactLocksAdapter
from repomod.dependencies.model import (
    AdapterResult,
    CoverageKind,
    InputContent,
    Resolution,
    Scope,
)

_PY = "3" * 64
_NODE = "4" * 64
_TAG = "release-" + "a" * 40


def _extract(files: dict[str, str]) -> AdapterResult:
    return ArtifactLocksAdapter().extract(tuple(InputContent(path, text) for path, text in files.items()))


def _tools_lock(**tools: dict[str, object]) -> str:
    return json.dumps({"schema": 1, "tools": tools})


def test_tools_lock_records_one_provider_artifact_per_target() -> None:
    result = _extract(
        {
            ".github/tools.lock.json": _tools_lock(
                cpython={
                    "repository": "laputa-systems/python-build",
                    "tag": _TAG,
                    "product": "cpython",
                    "version": "3.15.1",
                    "assets": {
                        "aarch64-apple-darwin": {"name": "cpython-3.15.1-aarch64-apple-darwin.tar.xz", "sha256": _PY},
                        "x86_64-unknown-linux-musl": {
                            "name": "cpython-3.15.1-x86_64-unknown-linux-musl.tar.xz",
                            "sha256": _NODE,
                        },
                    },
                }
            )
        }
    )

    assert result.issues == ()
    assert {instance.repository_url for instance in result.instances} == {
        "https://github.com/laputa-systems/python-build"
    }
    assert {instance.commit for instance in result.instances} == {"a" * 40}
    assert {instance.context for instance in result.instances} == {
        "role=tool;product=cpython;target=aarch64-apple-darwin",
        "role=tool;product=cpython;target=x86_64-unknown-linux-musl",
    }
    assert {edge.condition for edge in result.edges} == {
        "target == aarch64-apple-darwin",
        "target == x86_64-unknown-linux-musl",
    }
    assert all(edge.scope is Scope.TOOLCHAIN and edge.resolution is Resolution.RESOLVED for edge in result.edges)
    assert any(f"checksum=sha256%3A{_PY}" in instance.purl for instance in result.instances)
    assert {edge.evidence[0].locator for edge in result.edges} == {
        "tools.cpython.assets.aarch64-apple-darwin",
        "tools.cpython.assets.x86_64-unknown-linux-musl",
    }


def test_sources_lock_separates_owned_releases_upstream_sources_and_references() -> None:
    lock = {
        "schema_version": 1,
        "inputs": [
            {
                "name": "zig",
                "version": "0.17.1",
                "url": "https://ziglang.org/download/0.17.1/zig-0.17.1.tar.xz",
                "sha256": _PY,
                "role": "source",
            },
            {
                "name": "zig-oracle",
                "version": "0.17.1",
                "url": "https://ziglang.org/download/0.17.1/zig-x86_64-linux-0.17.1.tar.xz",
                "sha256": _NODE,
                "target": "x86_64-unknown-linux-musl",
                "role": "bootstrap-oracle",
            },
            {
                "name": "node",
                "tool": "node",
                "version": "26.12.1",
                "target": "aarch64-apple-darwin",
                "url": f"https://github.com/laputa-systems/node-build/releases/download/{_TAG}/node-26.12.1-aarch64-apple-darwin.tar.xz",
                "sha256": _NODE,
                "role": "dev-tool",
            },
            {
                "name": "pbs",
                "url": "https://github.com/astral-sh/python-build-standalone/releases/download/1/cpython.tar.gz",
                "role": "reference",
            },
            {
                "name": "laputa-buildlib",
                "version": "0.3.2",
                "url": "https://pypi.17166969.xyz/current/wheels/laputa_buildlib-0.3.2-py3-none-any.whl",
                "sha256": _PY,
                "role": "tool",
            },
        ],
        "darwin_tools": {
            "ninja": {
                "url": f"https://github.com/laputa-systems/gluon/releases/download/{_TAG}/gluon-aarch64-apple-darwin.tar.xz",
                "sha256": _PY,
            }
        },
    }
    result = _extract({"sources.lock.json": json.dumps(lock)})
    by_context = {instance.context: instance for instance in result.instances}
    scopes = {edge.to_id: edge for edge in result.edges}

    node = by_context["role=dev-tool;product=node;target=aarch64-apple-darwin"]
    assert node.repository_url == "https://github.com/laputa-systems/node-build"
    assert scopes[node.id].scope is Scope.DEV
    oracle = by_context["role=bootstrap-oracle;target=x86_64-unknown-linux-musl"]
    assert oracle.repository_url is None
    reference = next(instance for instance in result.instances if instance.context.startswith("role=reference"))
    assert scopes[reference.id].optional
    assert scopes[reference.id].resolution is Resolution.DECLARED_ONLY
    wheel = next(instance for instance in result.instances if instance.purl.startswith("pkg:pypi/"))
    assert wheel.component == "pkg:pypi/laputa-buildlib"
    assert wheel.version == "0.3.2"
    gluon = by_context["role=build-tool;product=ninja;target=aarch64-apple-darwin"]
    assert gluon.repository_url == "https://github.com/laputa-systems/gluon"


def test_bootstrap_python_lock_names_the_python_build_release_and_buildlib_wheel() -> None:
    text = (
        f"release {_TAG}\n"
        f"wheel https://pypi.17166969.xyz/current/wheels/laputa_buildlib-0.3.2-py3-none-any.whl {_PY}\n"
        f"python aarch64-apple-darwin https://github.com/laputa-systems/python-build/releases/download/{_TAG}/"
        f"cpython-3.15.1-aarch64-apple-darwin.tar.xz 7382296 {_NODE}\n"
    )
    result = _extract({"bootstrap/python.lock": text})

    contexts = {instance.context for instance in result.instances}
    assert contexts == {"role=library", "role=bootstrap-oracle;product=python;target=aarch64-apple-darwin"}
    python = next(instance for instance in result.instances if instance.repository_url is not None)
    assert python.repository_url == "https://github.com/laputa-systems/python-build"
    assert python.commit == "a" * 40


def test_malformed_locks_stay_visible_as_coverage_issues() -> None:
    result = _extract(
        {
            "tools.lock.json": "{not json",
            "a/tools.lock.json": _tools_lock(cpython={"repository": "laputa-systems/python-build"}),
            "scripts/setup-dev.lock": "uv something unexpected\n",
        }
    )

    kinds = sorted((issue.path, issue.kind) for issue in result.issues)
    assert kinds == [
        ("a/tools.lock.json", CoverageKind.PARSE_ERROR),
        ("scripts/setup-dev.lock", CoverageKind.UNSUPPORTED_FORMAT),
        ("tools.lock.json", CoverageKind.PARSE_ERROR),
    ]
    assert result.edges == ()


def test_only_lock_formats_match() -> None:
    adapter = ArtifactLocksAdapter()
    assert adapter.matches(".github/tools.lock.json")
    assert adapter.matches("docker/owned-tools/bootstrap/python.lock")
    assert adapter.matches("crabc/docker/image/sources.lock.json")
    assert not adapter.matches("qualified.lock.json")
    assert not adapter.matches("Cargo.lock")
