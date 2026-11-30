from __future__ import annotations

import datetime
import hashlib
import json
from collections.abc import Mapping, Sequence
from pathlib import Path

import pytest

from repomod.dependencies.adapters.artifact_locks import ArtifactLocksAdapter
from repomod.dependencies.graph import Inventory
from repomod.dependencies.model import (
    Component,
    Ecosystem,
    Edge,
    Evidence,
    IndexEntry,
    InputContent,
    InputFile,
    Instance,
    Issue,
    Project,
    Relation,
    RepositoryData,
    Resolution,
    Scope,
    SourceKind,
    purl,
)
from repomod.types import Catalog, RepoId, Repository
from repomod.upgrades import baseline as baseline_module
from repomod.upgrades import evidence as evidence_module
from repomod.upgrades import graph as graph_module
from repomod.upgrades import plan as plan_module
from repomod.upgrades.manifest import ManifestError, load_manifest
from repomod.upgrades.values import table

_TARGETS = ("aarch64-apple-darwin", "x86_64-unknown-linux-musl")


def _sha(seed: str) -> str:
    if all(character in "0123456789abcdef" for character in seed):
        return (seed * 64)[:64]
    return hashlib.sha256(seed.encode()).hexdigest()


def _rev(seed: str) -> str:
    return (seed * 40)[:40]


def _tools_lock(**tools: tuple[str, str, Sequence[str]]) -> str:
    return json.dumps(
        {
            "schema": 1,
            "tools": {
                name: {
                    "repository": repository,
                    "tag": f"release-{revision}",
                    "product": name,
                    "version": "1.0",
                    "assets": {
                        target: {"name": f"{name}-1.0-{target}.tar.xz", "sha256": _sha(name[0] + target[0])}
                        for target in targets
                    },
                }
                for name, (repository, revision, targets) in tools.items()
            },
        }
    )


def _uses(*providers: str, targets: Sequence[str] = _TARGETS, path: str = ".github/tools.lock.json") -> dict[str, str]:
    return {path: _tools_lock(**{provider.rsplit("/", 1)[1]: (provider, _rev("1"), targets) for provider in providers})}


def _repository(
    name: str, files: Mapping[str, str], *, extra: Sequence[Instance] = (), issues: Sequence[Issue] = ()
) -> RepositoryData:
    result = ArtifactLocksAdapter().extract(tuple(InputContent(path, text) for path, text in files.items()))
    project = Project(".:repo", Ecosystem.GENERIC, ".")
    extra_edges = tuple(
        Edge(
            ".:repo",
            instance.id,
            Relation.DIRECT,
            Scope.SYSTEM if instance.purl.startswith("pkg:apk") else Scope.RUNTIME,
            False,
            None,
            None,
            None,
            instance.source_kind,
            Resolution.RESOLVED,
            (Evidence("Cargo.toml", instance.component),),
        )
        for instance in extra
        if not instance.first_party
    )
    components = {component.purl: component for component in result.components}
    for instance in extra:
        ecosystem = Ecosystem(instance.purl.removeprefix("pkg:").split("/", 1)[0])
        package = instance.component.split("/", 1)[1].partition("?")[0]
        components.setdefault(instance.component, Component(instance.component, ecosystem, package, package))
    return RepositoryData(
        repository=name,
        tags=("tool",),
        inputs=tuple(InputFile(path, hashlib.sha1(text.encode()).hexdigest()) for path, text in sorted(files.items())),
        inputs_fingerprint=hashlib.sha256(json.dumps(sorted(files.items())).encode()).hexdigest(),
        projects=(*result.projects, project),
        components=tuple(components.values()),
        instances=(*result.instances, *extra),
        edges=(*result.edges, *extra_edges),
        issues=(*result.issues, *issues),
    )


def _catalog(
    names: Sequence[str], *, tags: Mapping[str, tuple[str, ...]] | None = None, ignored: Sequence[str] = ()
) -> Catalog:
    lookup = tags or {}
    return Catalog(
        path=Path("catalog.toml"),
        root=Path("/nonexistent"),
        personal_owner="acme",
        repositories=tuple(Repository(RepoId.parse(name), lookup.get(name, ("tool",))) for name in names),
        ignored=tuple(Repository(RepoId.parse(name), ("tool",)) for name in ignored),
    )


def _manifest(tmp_path: Path, text: str = "") -> Path:
    path = tmp_path / "upgrades.toml"
    path.write_text("version = 1\n" + text, encoding="utf-8")
    return path


def _graph(
    tmp_path: Path,
    repositories: Sequence[RepositoryData],
    *,
    manifest: str = "",
    catalog_names: Sequence[str] | None = None,
    tags: Mapping[str, tuple[str, ...]] | None = None,
    ignored: Sequence[str] = (),
    files: Mapping[tuple[str, str], str] | None = None,
    substitutes: Mapping[str, str] | None = None,
    today: datetime.date = datetime.date(2026, 11, 30),
    upstreams: Mapping[str, str] | None = None,
) -> graph_module.UpgradeGraph:
    names = catalog_names if catalog_names is not None else [data.repository for data in repositories]
    inventory = Inventory(
        tmp_path,
        {data.repository: data for data in repositories},
        {data.repository: IndexEntry(_rev("c"), data.inputs_fingerprint, data.state) for data in repositories},
    )
    loaded = load_manifest(_manifest(tmp_path, manifest))
    return graph_module.build(
        graph_module.Inputs(
            catalog=_catalog(names, tags=tags, ignored=ignored),
            inventory=inventory,
            manifest=loaded,
            owners=frozenset({"acme"}),
            upstreams=upstreams or {},
            today=today,
            read_file=lambda repository, commit, path: (files or {}).get((repository, path)),
            substitute=lambda name: (substitutes or {}).get(name),
            policy_files=(tmp_path / "upgrades.toml",),
        )
    )


def _status(
    name: str,
    *,
    sha: str = _rev("d"),
    ci_sha: str | None = None,
    ci: str = "passed",
    workflows: Sequence[tuple[str, str]] = (("ci", "passed"),),
    **extra: object,
) -> dict[str, object]:
    return {
        "repository": name,
        "default_sha": sha,
        "ci_sha": ci_sha if ci_sha is not None else sha,
        "ci_state": ci,
        "ci_error": None,
        "ci_exempt": False,
        "workflows": [{"name": workflow, "state": state, "url": None} for workflow, state in workflows],
        "open_prs": [],
        "upstream": None,
        **extra,
    }


def _green(*names: str, sha: str = _rev("d")) -> baseline_module.Baseline:
    return baseline_module.from_status([_status(name, sha=sha) for name in names])


def _plan(
    graph: graph_module.UpgradeGraph,
    tmp_path: Path,
    targets: Sequence[str],
    baseline: baseline_module.Baseline | None,
    *,
    platform: str | None = None,
) -> plan_module.Plan:
    manifest = load_manifest(tmp_path / "upgrades.toml")
    parsed = [plan_module.parse_target(item) for item in targets]
    return plan_module.build_plan(graph, manifest, baseline, parsed, platform=platform)


def _actions(plan: plan_module.Plan) -> dict[str, plan_module.Action]:
    return {action.id: action for action in plan.actions}


def test_owned_tool_locks_become_provider_edges_with_products_and_digests(tmp_path: Path) -> None:
    graph = _graph(
        tmp_path,
        [_repository("acme/python-build", {}), _repository("acme/app", _uses("acme/python-build"))],
    )

    (edge,) = graph.edges
    assert (edge.provider, edge.consumer, edge.kind.value, edge.status, edge.product) == (
        "acme/python-build",
        "acme/app",
        "build",
        "observed",
        "python-build",
    )
    assert edge.revision == _rev("1")
    assert len(edge.digests) == 2
    assert edge.conditions == tuple(f"target == {target}" for target in _TARGETS)
    assert (edge.path, edge.locator) == (".github/tools.lock.json", "tools.python-build")


def test_chain_and_diamond_order_providers_first_and_deterministically(tmp_path: Path) -> None:
    repositories = [
        _repository("acme/base", {}),
        _repository("acme/left", _uses("acme/base")),
        _repository("acme/right", _uses("acme/base")),
        _repository("acme/top", _uses("acme/left", "acme/right")),
        _repository("acme/leaf", _uses("acme/top")),
    ]
    graph = _graph(tmp_path, repositories)
    baseline = _green("acme/base", "acme/left", "acme/right", "acme/top", "acme/leaf")

    first = _plan(graph, tmp_path, [f"acme/base={_rev('d')}"], baseline)
    second = _plan(_graph(tmp_path, list(reversed(repositories))), tmp_path, [f"acme/base={_rev('d')}"], baseline)

    waves = {action.node: action.wave for action in first.actions}
    assert waves == {"acme/base": 0, "acme/left": 1, "acme/right": 1, "acme/top": 2, "acme/leaf": 3}
    actions = _actions(first)
    assert actions["rebuild:acme/top"].prerequisites == ("rebuild:acme/left", "rebuild:acme/right")
    assert actions["propagate:acme/leaf"].prerequisites == ("rebuild:acme/top",)
    assert [action.status for action in first.actions] == ["eligible", "waiting", "waiting", "waiting", "waiting"]
    assert json.dumps(first.to_json(), sort_keys=True) == json.dumps(second.to_json(), sort_keys=True)


def test_platform_conditions_remove_relationships_that_do_not_apply(tmp_path: Path) -> None:
    repositories = [
        _repository("acme/llvm", _uses("acme/cmake", targets=("aarch64-apple-darwin",))),
        _repository("acme/cmake", _uses("acme/llvm", targets=("x86_64-unknown-linux-musl",))),
    ]
    graph = _graph(tmp_path, repositories)

    assert plan_module.cycles(graph, load_manifest(tmp_path / "upgrades.toml"), plan_module.ordering_edges(graph))
    for target in _TARGETS:
        edges = plan_module.ordering_edges(graph, target)
        assert len(edges) == 1
        assert not plan_module.cycles(graph, load_manifest(tmp_path / "upgrades.toml"), edges)


def _buildlib_source() -> dict[str, str]:
    url = f"https://github.com/acme/buildlib/releases/download/release-{_rev('1')}/buildlib-1.0.tar.gz"
    return {"name": "laputa-buildlib", "url": url, "role": "build-source"}


def test_bootstrap_cycle_is_staged_and_an_unexplained_cycle_blocks(tmp_path: Path) -> None:
    repositories = [
        _repository("acme/python-build", {"sources.lock.json": json.dumps({"inputs": [_buildlib_source()]})}),
        _repository("acme/buildlib", _uses("acme/python-build")),
        _repository("acme/app", _uses("acme/buildlib")),
        _repository("acme/other", {}),
        _repository("acme/solo", _uses("acme/other")),
    ]
    baseline = _green("acme/python-build", "acme/buildlib", "acme/app", "acme/other", "acme/solo")
    graph = _graph(tmp_path, repositories)
    blocked = _actions(_plan(graph, tmp_path, [f"acme/python-build={_rev('d')}", f"acme/other={_rev('d')}"], baseline))

    assert blocked["upgrade:acme/python-build"].status == "blocked"
    assert "unexplained cycle with acme/buildlib" in blocked["upgrade:acme/python-build"].blockers
    assert blocked["propagate:acme/app"].status == "blocked"
    assert blocked["upgrade:acme/other"].status == "eligible"

    staged_graph = _graph(
        tmp_path,
        repositories,
        manifest=(
            '[[bootstrap]]\nname = "python"\nnodes = ["acme/buildlib", "acme/python-build"]\n'
            'seed = "the approved python-build release"\nqualification = "rebuild buildlib with the candidate"\n'
        ),
    )
    staged = _actions(_plan(staged_graph, tmp_path, [f"acme/python-build={_rev('d')}"], baseline))
    assert staged["bootstrap:acme/python-build"].status == "eligible"
    assert staged["bootstrap:acme/buildlib"].prerequisites == ()
    assert staged["bootstrap:acme/python-build"].stages[0] == "retain seed: the approved python-build release"
    assert staged["propagate:acme/app"].prerequisites == ("bootstrap:acme/buildlib",)


def test_components_split_products_without_self_cycles(tmp_path: Path) -> None:
    image_lock = {"docker/owned-tools/tools.lock.json": _tools_lock(cpython=("acme/python-build", _rev("1"), _TARGETS))}
    stuff = _repository("acme/stuff", image_lock | _uses("acme/stuff", path="ci/tools.lock.json"))
    graph = _graph(
        tmp_path,
        [stuff, _repository("acme/python-build", {})],
        manifest=(
            '[components."acme/stuff".image]\nsummary = "owned tools image"\npaths = ["docker/owned-tools/"]\n'
            'products = ["owned-tools"]\n'
        ),
    )

    assert [(edge.provider, edge.consumer) for edge in graph.edges] == [("acme/python-build", "acme/stuff#image")]
    assert not plan_module.cycles(graph, load_manifest(tmp_path / "upgrades.toml"), plan_module.ordering_edges(graph))


def test_substitution_potential_is_not_consumption(tmp_path: Path) -> None:
    package = purl(Ecosystem.APK, "ripgrep")
    apk = Instance(package + "#", package, package, None, SourceKind.REGISTRY)
    graph = _graph(
        tmp_path,
        [_repository("acme/rg", {}), _repository("acme/app", {}, extra=(apk,))],
        substitutes={"ripgrep": "acme/rg"},
    )

    assert graph.edges == ()
    found = [(item.consumer, item.name, item.producer) for item in graph.substitutions]
    assert found == [("acme/app", "ripgrep", "acme/rg")]
    explained = plan_module.explain(graph, "acme/rg", "acme/app")
    assert not explained.related
    assert explained.substitution_only == ("ripgrep",)


def test_mirrored_upstream_and_unpublished_names_do_not_become_owned_edges(tmp_path: Path) -> None:
    local = Instance(
        "pkg:cargo/regex@1#", "pkg:cargo/regex@1", "pkg:cargo/regex", "1", SourceKind.WORKSPACE, first_party=True
    )
    consumer = Instance("pkg:cargo/regex@1.0#", "pkg:cargo/regex@1.0", "pkg:cargo/regex", "1.0", SourceKind.REGISTRY)
    repositories = [_repository("acme/vendor", {}, extra=(local,)), _repository("acme/app", {}, extra=(consumer,))]
    graph = _graph(tmp_path, repositories)

    assert graph.edges == ()


def test_missing_malformed_and_ambiguous_inputs_stay_visible(tmp_path: Path) -> None:
    published = Instance(
        "pkg:cargo/shared@1#", "pkg:cargo/shared@1", "pkg:cargo/shared", "1", SourceKind.WORKSPACE, first_party=True
    )
    consumer = Instance("pkg:cargo/shared@1.0#", "pkg:cargo/shared@1.0", "pkg:cargo/shared", "1.0", SourceKind.REGISTRY)
    graph = _graph(
        tmp_path,
        [
            _repository("acme/one", {}, extra=(published,)),
            _repository("acme/two", {}, extra=(published,)),
            _repository("acme/app", {"tools.lock.json": "{oops"}, extra=(consumer,)),
        ],
        catalog_names=["acme/one", "acme/two", "acme/app", "acme/absent"],
        tags={"acme/one": ("library", "crates-io"), "acme/two": ("library", "crates-io")},
    )

    coverage = {item.repository: item for item in graph.coverage}
    assert coverage["acme/absent"].state == "missing"
    assert coverage["acme/absent"].blocks_ordering
    assert coverage["acme/app"].state == "failed"
    assert any("has several producers: acme/one, acme/two" in item.message for item in graph.unresolved)
    assert graph.edges == ()


def test_manifest_rejects_unknown_fields_versions_and_bad_references(tmp_path: Path) -> None:
    with pytest.raises(ManifestError) as unknown:
        load_manifest(_manifest(tmp_path, '[repos."acme/app"]\ncritcal = true\n'))
    assert "repos.acme/app.critcal: unknown field" in str(unknown.value)

    (tmp_path / "v2.toml").write_text("version = 2\n", encoding="utf-8")
    with pytest.raises(ManifestError, match="unsupported schema version 2"):
        load_manifest(tmp_path / "v2.toml")

    with pytest.raises(ManifestError, match="recovery_ref: is required when history = rewrite"):
        load_manifest(
            _manifest(
                tmp_path,
                '[repos."acme/app".tracking]\nstrategy = "rebase"\nupstream = "up/app"\n'
                'reason = "patch stack"\nhistory = "rewrite"\n',
            )
        )

    graph = _graph(
        tmp_path,
        [_repository("acme/app", {})],
        manifest=(
            '[repos."acme/ghost"]\ncritical = true\n'
            '[[holds]]\nrepository = "acme/app"\ninput = "rust"\nreason = "nightly pin"\n'
            'reassess = "next nightly"\nexpires = 2026-11-01\n'
            '[components."acme/app".a]\nsummary = "a"\npaths = ["src/"]\nproducts = ["x"]\n'
            '[components."acme/app".b]\nsummary = "b"\npaths = ["src/b/"]\nproducts = ["x"]\n'
        ),
    )
    messages = [item.render() for item in graph.errors]
    assert any("acme/ghost is not a catalogued repository" in item for item in messages)
    assert any("expired on 2026-11-01" in item for item in messages)
    assert any("stale: acme/app no longer consumes 'rust'" in item for item in messages)
    assert any("product 'x' is also claimed" in item for item in messages)
    assert any("component paths must not overlap" in item for item in messages)


def test_declarations_and_overrides_go_stale_when_their_evidence_changes(tmp_path: Path) -> None:
    repositories = [
        _repository("acme/zig", {}),
        _repository("acme/llvm", {}),
        _repository("acme/app", _uses("acme/llvm")),
    ]
    declaration = (
        '[[edges]]\nprovider = "acme/llvm"\nconsumer = "acme/zig"\nkind = "build"\nreason = "build.py downloads llvm"\n'
        'evidence = { path = "scripts/build.py", contains = "acme/llvm" }\n'
    )
    script = ("acme/zig", "scripts/build.py")
    current = _graph(tmp_path, repositories, manifest=declaration, files={script: 'REPO = "acme/llvm"'})
    assert ("acme/llvm", "acme/zig", "declared") in {
        (edge.provider, edge.consumer, edge.status) for edge in current.edges
    }

    stale = _graph(tmp_path, repositories, manifest=declaration, files={script: 'REPO = "upstream"'})
    assert any("no longer contains 'acme/llvm'" in item.message for item in stale.errors)

    blob = next(item.blob for item in repositories[2].inputs)
    override = (
        f'[[overrides]]\nconsumer = "acme/app"\npath = ".github/tools.lock.json"\nprovider = "acme/llvm"\n'
        f'input_blob = "{blob}"\nreason = "test only"\n'
    )
    applied = _graph(tmp_path, repositories, manifest=override)
    assert not any(edge.consumer == "acme/app" for edge in applied.edges)
    outdated = _graph(tmp_path, repositories, manifest=override.replace(blob, "0" * 40))
    assert any("stale" in item.message for item in outdated.errors)


def test_tracking_cannot_contradict_owned_tools_upstream(tmp_path: Path) -> None:
    graph = _graph(
        tmp_path,
        [_repository("acme/gh", {})],
        manifest='[repos."acme/gh".tracking]\nstrategy = "merge"\nupstream = "someone/else"\nreason = "fork"\n',
        upstreams={"acme/gh": "cli/cli"},
    )

    assert any("contradicts fleet/policy/owned-tools.toml upstream cli/cli" in item.message for item in graph.errors)


def test_baseline_separates_current_historical_pending_missing_and_exempt_states() -> None:
    baseline = baseline_module.from_status(
        [
            _status("acme/green"),
            _status("acme/red", ci="failed", workflows=(("ci", "failed"),)),
            _status("acme/old-red", ci="failed", ci_sha=_rev("e"), workflows=(("ci", "failed"),)),
            _status("acme/stale", ci_sha=_rev("e")),
            _status("acme/pending", workflows=(("ci", "passed"), ("lint", "pending"))),
            _status("acme/none", ci="none", ci_sha=""),
            _status("acme/broken", ci_error="rate limited"),
            _status("acme/exempt", ci_exempt=True),
            _status("acme/conflicted", open_prs=[{"number": 7, "mergeable": "CONFLICTING"}]),
        ]
    )

    states = {name: entry.state.value for name, entry in baseline.repositories.items()}
    assert states == {
        "acme/green": "green",
        "acme/red": "failing",
        "acme/old-red": "historical-failure",
        "acme/stale": "stale",
        "acme/pending": "pending",
        "acme/none": "missing",
        "acme/broken": "unavailable",
        "acme/exempt": "exempt",
        "acme/conflicted": "green",
    }
    qualified = {name for name, entry in baseline.repositories.items() if entry.qualified(None)}
    assert qualified == {"acme/green", "acme/conflicted"}
    assert baseline.repositories["acme/exempt"].qualified("manual release smoke test")
    assert baseline.repositories["acme/conflicted"].conflicts == (7,)


def test_unqualified_baselines_block_only_their_own_branch(tmp_path: Path) -> None:
    repositories = [
        _repository("acme/base", {}),
        _repository("acme/app", _uses("acme/base")),
        _repository("acme/other", {}),
        _repository("acme/solo", _uses("acme/other")),
    ]
    graph = _graph(tmp_path, repositories)
    baseline = baseline_module.from_status(
        [
            _status("acme/base", workflows=(("ci", "pending"),)),
            _status("acme/app"),
            _status("acme/other"),
            _status("acme/solo"),
            _status("acme/unrelated", ci="failed", workflows=(("ci", "failed"),)),
        ]
    )

    plan = _plan(graph, tmp_path, [f"acme/base={_rev('d')}", f"acme/other={_rev('d')}"], baseline)
    actions = _actions(plan)

    assert actions["upgrade:acme/base"].status == "blocked"
    assert any(item.startswith("baseline pending") for item in actions["upgrade:acme/base"].blockers)
    assert actions["propagate:acme/app"].status == "blocked"
    assert actions["upgrade:acme/other"].status == "eligible"
    assert actions["propagate:acme/solo"].status == "waiting"
    assert plan.unaffected_failures == ("acme/unrelated: failing on the current tip: ci",)

    unplanned = _plan(graph, tmp_path, [f"acme/other={_rev('d')}"], None)
    assert all(any("no baseline" in blocker for blocker in action.blockers) for action in unplanned.actions)


def test_moving_targets_are_rejected_and_stale_targets_block() -> None:
    with pytest.raises(ValueError, match="concrete commit SHA or version"):
        plan_module.parse_target("acme/base=latest")
    with pytest.raises(ValueError, match="NODE=REVISION"):
        plan_module.parse_target("acme/base")


def test_target_that_is_not_the_observed_head_blocks(tmp_path: Path) -> None:
    graph = _graph(tmp_path, [_repository("acme/base", {}), _repository("acme/app", _uses("acme/base"))])
    plan = _plan(graph, tmp_path, [f"acme/base={_rev('9')}"], _green("acme/base", "acme/app"))

    blockers = _actions(plan)["upgrade:acme/base"].blockers
    assert any("is not the observed default-branch head" in item for item in blockers)


def test_discovery_targets_producers_ahead_of_pins_and_forks_behind_upstream(tmp_path: Path) -> None:
    graph = _graph(
        tmp_path,
        [_repository("acme/base", {}), _repository("acme/app", _uses("acme/base")), _repository("acme/fork", {})],
        manifest=(
            '[repos."acme/fork".tracking]\nstrategy = "merge"\nupstream = "up/fork"\n'
            'reason = "maintained patches"\n'
        ),
    )
    upstream = {
        "parent": "up/fork",
        "parent_branch": "main",
        "parent_sha": _rev("f"),
        "ahead_by": 3,
        "behind_by": 4,
        "state": "diverged",
    }
    baseline = baseline_module.from_status(
        [_status("acme/base"), _status("acme/app"), _status("acme/fork", upstream=upstream)]
    )

    targets = plan_module.discover_targets(graph, load_manifest(tmp_path / "upgrades.toml"), baseline, images={})

    assert [(item.node, item.revision, item.source) for item in targets] == [
        ("acme/base", _rev("d"), "producer-ahead"),
        ("acme/fork", _rev("f"), "upstream-refresh"),
    ]


def test_discovery_targets_an_image_whose_consumers_pin_an_unapproved_digest(tmp_path: Path) -> None:
    def pin(name: str, digest: str) -> RepositoryData:
        purl = f"pkg:docker/tools?digest=sha256%3A{digest}&repository_url=https%3A%2F%2Foci.example%2F"
        return _repository(name, {}, extra=(Instance(purl + "#", purl, purl, None, SourceKind.IMAGE),))

    graph = _graph(
        tmp_path,
        [_repository("acme/stuff", {}), pin("acme/old", _sha("o")), pin("acme/new", _sha("n"))],
        manifest=(
            '[components."acme/stuff".image]\nsummary = "tools image"\npaths = ["docker/"]\n'
            'images = ["oci.example/tools"]\n'
        ),
    )
    baseline = baseline_module.from_status([_status("acme/stuff"), _status("acme/old"), _status("acme/new")])
    manifest = load_manifest(tmp_path / "upgrades.toml")

    def discover(seed: str) -> tuple[plan_module.Target, ...]:
        approved = {"oci.example/tools": f"sha256:{_sha(seed)}"}
        return plan_module.discover_targets(graph, manifest, baseline, images=approved)

    targets, current = discover("n"), discover("o")

    assert [(item.node, item.revision, item.source) for item in targets] == [
        ("acme/stuff#image", f"sha256:{_sha('n')}", "image-repin")
    ]
    assert targets[0].reason.endswith("consumers pinning another: 1")
    assert [item.consumer for item in graph.edges if item.provider == "acme/stuff#image"] == ["acme/new", "acme/old"]
    assert [item.source for item in current] == ["image-repin"]


def _qualification_setup(
    tmp_path: Path,
) -> tuple[Mapping[str, object], graph_module.UpgradeGraph, baseline_module.Baseline]:
    repositories = [
        _repository("acme/base", {}),
        _repository("acme/app", _uses("acme/base")),
        _repository("acme/canary", _uses("acme/base")),
    ]
    graph = _graph(
        tmp_path,
        repositories,
        manifest=(
            '[repos."acme/base"]\ncritical = true\n[[repos."acme/base".canaries]]\n'
            'consumer = "acme/canary"\nreason = "representative consumer"\n'
        ),
    )
    baseline = _green("acme/base", "acme/app", "acme/canary")
    plan = _plan(graph, tmp_path, [f"acme/base={_rev('d')}"], baseline)
    return table(json.loads(json.dumps(plan.to_json()))), graph, baseline


def _assessment() -> dict[str, object]:
    return {
        "current": "release-" + _rev("1"),
        "proposed": _rev("d"),
        "sources": ["https://example.invalid/changelog", "https://example.invalid/advisory"],
        "changes": [
            {"summary": "new default allocator", "disposition": "migrated"},
            {"summary": "drops old target", "disposition": "not-applicable", "reason": "target unsupported here"},
        ],
    }


def _selection(digest: str, **extra: object) -> dict[str, object]:
    return {"method": "install-receipt", "path": "/work/candidate/bin/base", "artifact_sha256": digest, **extra}


def _records(
    candidate: str = _sha("9"),
    published: str | None = None,
    canary_digest: str | None = None,
    canary_result: str = "passed",
) -> list[dict[str, object]]:
    action = "upgrade:acme/base"
    return [
        {"action": action, "milestone": "researched", "result": "passed", "assessment": _assessment()},
        {"action": action, "milestone": "source-prepared", "result": "passed", "command": "git range-diff"},
        {
            "action": action,
            "milestone": "candidate-built",
            "result": "passed",
            "command": "make release",
            "producer": {"repository": "acme/base", "revision": _rev("d")},
            "artifacts": [{"target": target, "sha256": candidate} for target in _TARGETS],
        },
        {
            "action": action,
            "milestone": "producer-validated",
            "result": "passed",
            "command": "make test",
            "producer": {"revision": _rev("d")},
        },
        {
            "action": action,
            "milestone": "canaries-passed",
            "result": canary_result,
            "command": "make test",
            "consumer": {"repository": "acme/canary", "revision": _rev("d")},
            "selection": _selection(canary_digest or candidate),
        },
        {"action": action, "milestone": "landed", "result": "passed", "command": "gh run watch", "url": "https://example.invalid/run/1"},
        {
            "action": action,
            "milestone": "published-verified",
            "result": "passed",
            "command": "gh release download && sha256sum",
            "url": "https://example.invalid/release",
            "artifacts": [{"target": target, "sha256": published or candidate} for target in _TARGETS],
        },
    ]


def _check(
    plan: Mapping[str, object],
    graph: graph_module.UpgradeGraph,
    records: list[dict[str, object]],
    baseline: baseline_module.Baseline | None,
) -> evidence_module.CheckResult:
    return evidence_module.check(
        plan,
        {"schema": 1, "plan": plan["id"], "records": records},
        current_fingerprints=graph.fingerprints,
        baseline=baseline,
    )


def _state(result: evidence_module.CheckResult, action: str) -> evidence_module.ActionState:
    return next(state for state in result.actions if state.id == action)


def test_resume_after_publication_continues_at_pin_promotion_and_unblocks_consumers(tmp_path: Path) -> None:
    plan, graph, baseline = _qualification_setup(tmp_path)

    result = _check(plan, graph, _records(), baseline)

    assert result.ok, result.to_json()
    state = _state(result, "upgrade:acme/base")
    assert state.next == "pins-promoted"
    assert "published-verified" in state.reached
    assert set(result.eligible) == {"upgrade:acme/base", "propagate:acme/app", "propagate:acme/canary"}

    before = _check(plan, graph, _records()[:5], baseline)
    assert _state(before, "upgrade:acme/base").next == "landed"
    assert before.eligible == ("upgrade:acme/base",)


def test_failing_canary_stops_qualification_even_when_the_producer_passed(tmp_path: Path) -> None:
    plan, graph, baseline = _qualification_setup(tmp_path)

    result = _check(plan, graph, _records(canary_result="failed")[:5], baseline)

    state = _state(result, "upgrade:acme/base")
    assert state.reached[-1] == "producer-validated"
    assert any("canaries-passed: recorded result 'failed'" in problem for problem in state.problems)
    assert "propagate:acme/app" not in result.eligible


@pytest.mark.parametrize(
    ("selection", "message"),
    [
        ({"method": "PATH", "artifact_sha256": _sha("9")}, "does not prove which bytes ran"),
        ({"method": "install-receipt", "artifact_sha256": _sha("9"), "path": "/usr/bin/base"}, "system tool"),
        ({"method": "install-receipt", "artifact_sha256": _sha("ba")}, "previous artifact"),
        ({"method": "resolved-path", "artifact_sha256": _sha("9")}, "needs executable_sha256"),
    ],
)
def test_canary_must_prove_it_ran_the_candidate(tmp_path: Path, selection: dict[str, object], message: str) -> None:
    plan, graph, baseline = _qualification_setup(tmp_path)
    records = _records()[:5]
    records[4]["selection"] = selection

    result = _check(plan, graph, records, baseline)

    assert any(message in problem for problem in _state(result, "upgrade:acme/base").problems)


def test_published_bytes_that_differ_from_the_candidate_need_requalification(tmp_path: Path) -> None:
    plan, graph, baseline = _qualification_setup(tmp_path)

    result = _check(plan, graph, _records(published=_sha("7")), baseline)

    problems = _state(result, "upgrade:acme/base").problems
    assert any("differ from the qualified candidate" in problem for problem in problems)
    assert "propagate:acme/app" not in result.eligible

    requalified = _records(published=_sha("7"))
    requalified.append(
        {
            "action": "upgrade:acme/base",
            "milestone": "published-verified",
            "result": "passed",
            "command": "make test",
            "url": "https://example.invalid/run/2",
            "consumer": {"repository": "acme/canary", "revision": _rev("d")},
            "selection": _selection(_sha("7")),
        },
    )
    assert _check(plan, graph, requalified, baseline).ok
    assert not _check(plan, graph, requalified[:-1], baseline).ok


def test_moved_heads_changed_upstream_and_policy_invalidate_evidence(tmp_path: Path) -> None:
    plan, graph, _baseline = _qualification_setup(tmp_path)

    moved = _green("acme/base", "acme/app", "acme/canary", sha=_rev("e"))
    result = _check(plan, graph, _records()[:5], moved)
    assert any("moved from" in problem for problem in _state(result, "upgrade:acme/base").problems)

    wrong = _records()[:3]
    wrong[2]["producer"] = {"repository": "acme/base", "revision": _rev("8")}
    result = _check(plan, graph, wrong, None)
    assert any("the plan targets" in problem for problem in _state(result, "upgrade:acme/base").problems)

    edited = _graph(
        tmp_path,
        [
            _repository("acme/base", {}),
            _repository("acme/app", _uses("acme/base")),
            _repository("acme/canary", _uses("acme/base")),
        ],
        manifest=(
            '[repos."acme/base"]\ncritical = true\nalternative_validation = "x"\n'
            '[[repos."acme/base".canaries]]\nconsumer = "acme/canary"\nreason = "r"\n'
        ),
    )
    result = _check(plan, edited, _records(), None)
    assert result.stale_inputs == ("policy inputs changed since the plan; replan and requalify the affected actions",)
    assert not result.ok
    assert result.eligible == ()


def test_lock_changes_change_the_inventory_fingerprint(tmp_path: Path) -> None:
    before = _graph(tmp_path, [_repository("acme/base", {}), _repository("acme/app", _uses("acme/base"))])
    after = _graph(
        tmp_path,
        [_repository("acme/base", {}), _repository("acme/app", _uses("acme/base", "acme/extra"))],
        catalog_names=["acme/base", "acme/app", "acme/extra"],
    )

    assert before.fingerprints["inventory"] != after.fingerprints["inventory"]


def test_assessment_structure_is_required_for_foundational_upgrades(tmp_path: Path) -> None:
    plan, graph, baseline = _qualification_setup(tmp_path)
    records = _records()[:1]
    records[0]["assessment"] = {
        "current": "a",
        "proposed": _rev("d"),
        "sources": [],
        "changes": [{"summary": "x", "disposition": "deferred"}],
    }

    problems = _state(_check(plan, graph, records, baseline), "upgrade:acme/base").problems

    assert any("needs its sources" in problem for problem in problems)
    assert any("deferred needs a blocker" in problem for problem in problems)


def test_planning_reads_committed_blobs_and_leaves_the_checkout_untouched(
    tmp_path: Path, git_environment: None, monkeypatch: pytest.MonkeyPatch, capsys: pytest.CaptureFixture[str]
) -> None:
    import types

    from fix_helpers import git

    from repomod import cli, owned_tools, substitutes
    from repomod.catalog import load_catalog
    from repomod.cmd import common
    from repomod.cmd import upgrades as command
    from repomod.dependencies import snapshot

    root = tmp_path / "fleet"
    checkout = root / "demo"
    git("init", "--initial-branch=main", str(checkout))
    (checkout / "scripts").mkdir()
    (checkout / "scripts" / "build.py").write_text('LLVM_REPOSITORY = "acme/llvm"\n', encoding="utf-8")
    (checkout / "Makefile").write_text("all:\n\ttouch EXECUTED\n", encoding="utf-8")
    git("add", ".", cwd=checkout)
    git("commit", "-m", "base", cwd=checkout)
    head = git("rev-parse", "HEAD", cwd=checkout).stdout.strip()
    (checkout / "scripts" / "build.py").write_text("uncommitted edit\n", encoding="utf-8")
    status_before = git("status", "--porcelain", cwd=checkout).stdout

    catalog_path = tmp_path / "catalog.toml"
    catalog_path.write_text(
        'version = 1\n\n[workspace]\nroot = "~/repos"\npersonal_owner = "acme"\n\n'
        '[repos."acme"]\ndemo = ["tool"]\nllvm = ["tool"]\n',
        encoding="utf-8",
    )
    catalog = load_catalog(catalog_path, {"HOME": str(tmp_path), "REPOMOD_ROOT": str(root)})
    inventory = tmp_path / "inventory"
    entries = {}
    for name in ("acme/demo", "acme/llvm"):
        data = RepositoryData(repository=name, tags=("tool",), inputs=(), inputs_fingerprint=snapshot.fingerprint(()))
        path = snapshot.repository_file(inventory, name)
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(snapshot.serialize(snapshot.repository_dict(data)), encoding="utf-8")
        entries[name] = IndexEntry(head, data.inputs_fingerprint, data.state)
    (inventory / "index.json").write_text(
        snapshot.serialize(snapshot.index_dict(entries, snapshot.PARSER_VERSION)), encoding="utf-8"
    )
    manifest = _manifest(
        tmp_path,
        '[[edges]]\nprovider = "acme/llvm"\nconsumer = "acme/demo"\nkind = "build"\n'
        'reason = "build.py downloads LLVM"\n'
        'evidence = { path = "scripts/build.py", contains = "acme/llvm" }\n',
    )
    monkeypatch.setattr(command.paths, "INVENTORY", inventory)
    monkeypatch.setattr(common, "default_catalog", lambda: catalog)
    policy = types.SimpleNamespace(owners=frozenset({"acme"}), producers=())
    monkeypatch.setattr(owned_tools, "load_owned_tools", lambda: policy)
    monkeypatch.setattr(substitutes, "lookup", lambda name: [])

    assert cli.main(["upgrades", "graph", "--manifest", str(manifest), "--json"]) == 0
    graph = json.loads(capsys.readouterr().out)

    assert [(edge["provider"], edge["consumer"], edge["status"]) for edge in graph["edges"]] == [
        ("acme/llvm", "acme/demo", "declared")
    ]
    assert git("rev-parse", "HEAD", cwd=checkout).stdout.strip() == head
    assert git("status", "--porcelain", cwd=checkout).stdout == status_before
    assert not (checkout / "EXECUTED").exists()


def test_holds_and_rollout_order_shape_the_plan(tmp_path: Path) -> None:
    repositories = [
        _repository("acme/base", {}),
        _repository("acme/api", _uses("acme/base")),
        _repository("acme/web", _uses("acme/base")),
        _repository("acme/frozen", _uses("acme/base")),
    ]
    graph = _graph(
        tmp_path,
        repositories,
        manifest=(
            '[[holds]]\nrepository = "acme/frozen"\nreason = "owner freeze"\nreassess = "after the launch"\n'
            '[[rollouts]]\nname = "schema"\norder = ["acme/api", "acme/web"]\nreason = "web reads the new API schema"\n'
        ),
    )
    baseline = _green("acme/base", "acme/api", "acme/web", "acme/frozen")

    actions = _actions(_plan(graph, tmp_path, [f"acme/base={_rev('d')}"], baseline))

    assert actions["propagate:acme/frozen"].status == "held"
    assert actions["propagate:acme/frozen"].blockers == ("held: owner freeze (reassess: after the launch)",)
    assert actions["propagate:acme/web"].prerequisites == ("upgrade:acme/base", "propagate:acme/api")
    assert actions["propagate:acme/api"].prerequisites == ("upgrade:acme/base",)
