from __future__ import annotations

import argparse
import sys
from collections.abc import Mapping, Sequence
from pathlib import Path
from typing import TYPE_CHECKING

from repomod import paths
from repomod.cmd import common

if TYPE_CHECKING:
    from repomod import mirror as mirror_module
    from repomod.types import Catalog, Repository


def _root() -> Path:
    return paths.ROOT


def _deps(args: argparse.Namespace) -> int:
    catalog = common.default_catalog()
    repositories = common.select_repositories(
        catalog, getattr(args, "repo", []), getattr(args, "tag", [])
    )
    if args.operation == "apks":
        return _apks(catalog, write=args.write)
    if args.operation == "mirror":
        return _mirror(catalog, common.with_visibility(repositories), dry_run=args.dry_run, workers=args.workers)
    raise ValueError(f"unsupported Python dependency operation: {args.operation}")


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
