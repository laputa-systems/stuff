# Upstream outage drill, 2026-12-31

**Question.** If GitHub, crates.io, npm, PyPI, Alpine and every other outside site
are down, can we still build and test XSH and stage a release?

**Answer.** Yes on a machine that already has the Rust toolchain, the seed XSH and
Crabc in its caches. No on a new machine: those three come only from outside.

## Method

XSH `086ec50a` on Threadripper (x86-64, musl). The commands ran in a private mount
namespace with a hosts file that named only our registries (`crates`, `npm`, `pypi`,
`mirror`, `oci` and the `crates-blobs` host) and a resolver address where nothing
listens. A request to any other name fails. As a control, `curl https://github.com`
failed and our registry answered 200. Connections to a bare IP address, and work done by a daemon
outside the namespace, were not blocked. The source was a local checkout; no image was
built. Only x86-64 was tried, and nothing was published.

## Prepared machine

Cargo's registry cache started empty and was filled from our registry.

| Step | Result |
| --- | --- |
| Fetch every crate | passed, 339 MB |
| `cargo dev dist --docker never`, 8 CPUs, 8 GiB | passed, 1,471 s |
| Smoke test, package, core scripts, archive, Crabc receipts | passed, 128 s |
| Script suite on the built `xsht` | 6,956 passed, 58 failed |

The same suite with the network open failed 55 tests, all among those 58. The other
three check file owners, user IDs and project IDs, which the user namespace changes.
No failure was a refused request.

## What a new machine cannot get

| Needed | Only source today | Seen by |
| --- | --- | --- |
| Seed XSH (`dev/bootstrap/xsh-runtime.lock`) | GitHub release | refused request |
| Rust `nightly-2026-11-09` | `static.rust-lang.org` | refused request |
| Crabc static product (`dev/crabc.lock`) | GitHub release | reading the lock |
| `musl-toolchain` image | `ghcr.io` | reading `Dockerfile.test` |
| LLVM 23.1.5 for musl | GitHub release | reading `Dockerfile.test` |
| util-linux, kmod and tcpdump sources | `kernel.org`, `tcpdump.org` | reading `Dockerfile.test` |

None of the pinned files is in our mirror's catalogue. [STUF-321](../../work/tickets/STUF-321.json)
tracks serving them.

## Also found

`cargo dev release smoke` starts `xshi` with the caller's home directory, so it opens
the developer's own shell history. On this host it failed there until `HOME` was a new
directory.
