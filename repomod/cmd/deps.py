from __future__ import annotations

import argparse
import sys
from collections.abc import Mapping, Sequence
from pathlib import Path
from typing import TYPE_CHECKING

from repomod import paths
from repomod.cmd import common
from repomod.dependencies.model import RepositoryData, RepositoryState

if TYPE_CHECKING:
    from repomod import mirror as mirror_module
    from repomod.dependencies.enrich import EnrichReport
    from repomod.dependencies.graph import Graph
    from repomod.types import Catalog, Repository, StatusItem


def _root() -> Path:
    return paths.ROOT


def _inventory() -> Path:
    return paths.INVENTORY


def _render_output(value: str | None) -> Path:
    root = _root()
    if value is None:
        return root / ".work" / "dependencies" / "dashboard"
    path = Path(value).expanduser()
    return path if path.is_absolute() else root / path


def _display(path: Path) -> str:
    try:
        return path.relative_to(_root()).as_posix()
    except ValueError:
        return str(path)


def _deps(args: argparse.Namespace) -> int:
    from repomod.dependencies import analysis, graph
    from repomod.dependencies import snapshot as snapshot_module

    inventory = _inventory()
    catalog = common.default_catalog()
    repositories = common.select_repositories(
        catalog, getattr(args, "repo", []), getattr(args, "tag", [])
    )
    filtered = bool(getattr(args, "repo", []) or getattr(args, "tag", []))
    if args.operation == "snapshot":
        result = snapshot_module.snapshot(
            catalog,
            repositories,
            inventory=inventory,
            filtered=filtered,
            workers=args.workers,
        )
        _print_states(result.repositories)
        if result.written:
            print(f"wrote {len(result.written)} files")
        else:
            print("inventory is current")
        if result.deleted:
            print(f"deleted {len(result.deleted)} stale files")
        return _strict(result.repositories, args.strict)
    if args.operation == "check":
        result = snapshot_module.check(
            catalog,
            repositories,
            inventory=inventory,
            filtered=filtered,
        )
        for path in result.drifted:
            print(_display(path))
        if result.drifted:
            return 1
        return _strict(result.repositories, args.strict)
    if args.operation == "apks":
        return _apks(catalog, write=args.write)
    if args.operation == "mirror":
        return _mirror(catalog, common.with_visibility(repositories), dry_run=args.dry_run, workers=args.workers)
    loaded = graph.load_inventory(inventory)
    built = graph.build_graph(loaded, catalog)
    if args.operation == "ownership":
        from repomod.dependencies import ownership as ownership_module

        reported = common.reporting_repositories(
            catalog,
            getattr(args, "repo", []),
            getattr(args, "tag", []),
            include_private=args.include_private,
        )
        value = ownership_module.ownership(
            built, [str(repository.id) for repository in reported]
        )
        if args.json:
            common.print_json(value)
        else:
            for line in ownership_module.ownership_text(value):
                print(line)
        return 0
    if args.operation == "enrich":
        from repomod.dependencies import enrich as enrich_module

        result = enrich_module.enrich(
            built,
            [str(repository.id) for repository in repositories],
            offline=args.offline,
            refresh=args.refresh,
        )
        if args.json:
            common.print_json(_enrich_dict(result))
        else:
            print(enrich_module.summary_text(result))
        return 2 if result.errors else 0
    reported = common.reporting_repositories(
        catalog,
        getattr(args, "repo", []),
        getattr(args, "tag", []),
        include_private=args.include_private,
    )
    selected = [str(repository.id) for repository in reported]
    if args.operation == "render":
        from repomod.dependencies import render as render_module

        managed = frozenset(str(repository.id) for repository in catalog.repositories)
        hidden = frozenset(str(repository.id) for repository in repositories) - frozenset(selected)
        unmanaged = frozenset(loaded.repositories) - managed
        visible_inventory = graph.excluding(loaded, frozenset(loaded.repositories) - frozenset(selected))
        visible_graph = graph.build_graph(visible_inventory, catalog)
        output = _render_output(args.output)
        status = _repository_status(catalog, reported, visible_graph) if args.status else None
        result = render_module.render(
            visible_inventory,
            visible_graph,
            output,
            root=_root(),
            status=status,
            hidden=hidden,
            unmanaged=unmanaged,
        )
        print(
            f"wrote {len(result.pages)} pages to {_display(result.output)} "
            f"({result.bytes} bytes)"
        )
        return 0
    if args.operation != "report":
        raise ValueError(f"unsupported Python dependency operation: {args.operation}")
    value = analysis.report(built, selected)
    if args.json:
        common.print_json(value)
    else:
        for line in analysis.report_text(value):
            print(line)
    return 0


def _apks(catalog: Catalog, *, write: bool) -> int:
    verbatim = _verbatim_apks(catalog, write=write)
    alpine = _alpine_repository(catalog, write=write)
    return max(verbatim, alpine)


def _verbatim_apks(catalog: Catalog, *, write: bool) -> int:
    from repomod import alpine_apks
    from repomod import catalog as catalog_module

    roots = [
        path
        for path in (catalog_module.repository_path(catalog, repository) for repository in catalog.repositories)
        if path.is_dir()
    ]
    from repomod.rules.registry_sources import load_registry_policy

    try:
        pins = alpine_apks.collect(roots)
    except alpine_apks.UnreadableLockError as error:
        print(f"cannot collect pinned APKs: {error}", file=sys.stderr)
        return 1
    resolved, lost = alpine_apks.resolve(pins, load_registry_policy().artifact_mirror)
    manifest = _root() / "mirror" / "manifest.toml"
    current = manifest.read_text(encoding="utf-8")
    updated = alpine_apks.with_block(current, resolved)
    print(f"{len(pins)} pinned Alpine APKs across {len(roots)} checkouts; {len(lost)} lost")
    for pin in lost:
        print(f"lost: {pin.url} sha256={pin.sha256}; relock the checkouts that pin it", file=sys.stderr)
    if updated == current:
        print("mirror/manifest.toml is current")
        return 0
    if not write:
        print("mirror/manifest.toml is stale; rerun with --write", file=sys.stderr)
        return 1
    catalog_module.atomic_write(manifest, updated)
    print("wrote mirror/manifest.toml")
    return 0


def _alpine_repository(catalog: Catalog, *, write: bool) -> int:
    try:
        return _fill_alpine_repository(catalog, write=write)
    except (OSError, RuntimeError, ValueError) as error:
        print(f"cannot fill mirror/alpine.toml: {error}", file=sys.stderr)
        return 1


def _fill_alpine_repository(catalog: Catalog, *, write: bool) -> int:
    from repomod import alpine_fill, alpine_repository
    from repomod import catalog as catalog_module
    from repomod.alpine_apks import serves
    from repomod.rules.musl_toolchain import load_musl_toolchain

    repository = alpine_repository.current()
    stable = load_musl_toolchain().channel("stable")
    if f"v{stable.branch}" != repository.manifest.branch:
        print(
            f"mirror/alpine.toml branch {repository.manifest.branch} is not the musl stable branch v{stable.branch}",
            file=sys.stderr,
        )
        return 1
    sites: list[tuple[str, alpine_repository.PinSite]] = []
    for entry in catalog.repositories:
        root = catalog_module.repository_path(catalog, entry)
        if "fork" in entry.tags or not root.is_dir():
            continue
        sites.extend((str(entry.id), site) for site in alpine_repository.pins_in_checkout(root))
    for owner, site in sites:
        if site.pin is None:
            print(f"unresolved: {owner} {site.path}:{site.line} {site.token}", file=sys.stderr)
    pins = alpine_repository.demanded(site for _, site in sites)
    branch = repository.manifest.branch
    index = alpine_fill.upstream_index(branch)
    wanted = alpine_fill.requests(pins, stable.packages, repository.manifest)
    fillable = [request for request in wanted if alpine_fill.available(request, index)]
    print(
        f"{len(pins)} pinned apk packages in Dockerfiles, scripts and workflows plus the musl lock; "
        f"{len(wanted)} architecture pins not in mirror/alpine.toml, {len(fillable)} of them on upstream Alpine"
    )
    if fillable and not write:
        for request in fillable:
            print(f"missing: {request.arch} {request.pin}", file=sys.stderr)
        print("mirror/alpine.toml is stale; rerun with --write", file=sys.stderr)
        return 1
    image = f"{stable.image}@{stable.index_digest}"
    upstream = tuple(f"{alpine_fill.ALPINE_CDN}{branch}/{name}" for name in alpine_repository.REPOSITORIES)
    key_pem = (alpine_repository.MANIFEST.parent / repository.manifest.key).read_text(encoding="utf-8")

    def resolve(requests: Sequence[alpine_fill.Request]) -> Mapping[alpine_fill.Request, alpine_fill.Plan]:
        script = alpine_fill.resolution_script(
            requests, (*upstream, *repository.repository_urls), repository.key_name, key_pem
        )
        return alpine_fill.parse_resolution(alpine_fill.run_resolution(image, script))

    result = alpine_fill.fill(repository, wanted, resolve, index, alpine_fill.sha256_of, serves)
    where: dict[alpine_repository.Pin, list[str]] = {}
    for owner, site in sites:
        if site.pin is not None:
            where.setdefault(site.pin, []).append(f"{owner} {site.path}:{site.line}")
    for lost in result.lost:
        locations = ", ".join(where.get(lost.pin, ["the musl toolchain lock"]))
        print(f"lost: {lost.arch} {lost.pin} ({lost.reason}); pinned by {locations}", file=sys.stderr)
    print(
        f"{len(result.added)} packages added, {len(result.moved)} moved to the stuff repository, "
        f"{len(result.lost)} lost"
    )
    if result.manifest == repository.manifest:
        print("mirror/alpine.toml is current")
        return 0
    if not write:
        print("mirror/alpine.toml is stale; rerun with --write", file=sys.stderr)
        return 1
    catalog_module.atomic_write(alpine_repository.MANIFEST, alpine_repository.render_manifest(result.manifest))
    print("wrote mirror/alpine.toml")
    return 0


def _mirror(catalog: Catalog, repositories: Sequence[Repository], *, dry_run: bool, workers: int) -> int:
    from repomod import mirror

    report = mirror.mirror(
        catalog,
        repositories,
        dry_run=dry_run,
        workers=workers,
        on_plan=lambda selected: print("\n".join(mirror.summary(selected)), flush=True),
        on_failure=print_mirror_failure,
    )
    print_mirror_report(report)
    return 1 if report.failures or report.unserved else 0


def print_mirror_failure(failure: str) -> None:
    print(f"failed {failure}", file=sys.stderr, flush=True)


def print_mirror_report(report: mirror_module.Report) -> None:
    """Print what was published and what is still not served; failures were printed as they happened."""
    if report.published:
        print(f"published {len(report.published)} versions to stuff")
    for package in sorted(
        report.unserved,
        key=lambda package: (package.ecosystem.value, package.name, package.version),
    ):
        print(f"not served after publishing: {package.label}", file=sys.stderr)


def _repository_status(
    catalog: Catalog, repositories: tuple[Repository, ...], built: Graph
) -> dict[str, tuple[StatusItem, ...]]:
    from repomod.cmd import status as status_module

    report = status_module.collect_status(
        catalog,
        tuple(repository for repository in repositories if str(repository.id) in built.repositories),
        {},
        offline=False,
        refresh=False,
    )
    return {
        str(row["repository"]): status_module.status_items(row, report.ci[str(row["repository"])])
        for row in report.rows
    }


def _enrich_dict(value: EnrichReport) -> dict[str, object]:
    return {
        "fetched": value.fetched,
        "checked": value.checked,
        "stale": value.stale,
        "not_checked": value.not_checked,
        "vulnerable": value.vulnerable,
        "total": value.total,
        "sources_fetched": value.sources_fetched,
        "sizes_fetched": value.sizes_fetched,
        "cache": str(value.cache.path),
        "fetched_at": value.cache.fetched_at,
        "results": value.cache.results,
        "errors": list(value.errors),
    }


def _print_states(repositories: Sequence[RepositoryData]) -> None:
    counts = dict.fromkeys(RepositoryState, 0)
    for item in repositories:
        counts[item.state] += 1
    summary = ", ".join(f"{state.value} {count}" for state, count in counts.items())
    print(f"{len(repositories)} repositories: {summary}")


def _strict(repositories: Sequence[RepositoryData], strict: bool) -> int:
    if not strict:
        return 0
    failures = [
        item.repository
        for item in repositories
        if item.state in {RepositoryState.FAILED, RepositoryState.UNAVAILABLE}
    ]
    if not failures:
        return 0
    print(
        f"strict: {len(failures)} repositories are failed or unavailable",
        file=sys.stderr,
    )
    return 1
