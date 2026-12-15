# Managed Rust subprocess audit — 2026-12-14

Source-only baseline for [FND0](../roadmap.md#campaign-shared-in-process-foundations).
No repository code was built, run, or changed by the inventory.

- [Catalog revision](https://github.com/laputa-systems/stuff/blob/e751d84e47fc96cbf826712d861ab23f00f74168/fleet/catalog.toml):
  158 entries; 117 eligible after existing IGNORE, archive and management
  exclusions. Included the actively maintained Forge fork separately because
  it is not listed in this catalog revision.
- Of 118 repos checked, 80 had an accessible Rust source scan, 34 had no
  Rust source outside the excluded paths, and 4 had a pinned tree plus a
  targeted source sample through the GitHub connector instead of a complete
  scan. One of the 80 had 10 skipped paths. Mixed repos were inspected
  regardless of the Rust tag; 10 untagged repos had in-scope `.rs` paths.
- 207 literal utility-call matches in 28 scanned repos are **triage input**,
  not replacement counts. The pass used shallow blob-filtered Git and
  Rust-only checkouts, skipping obvious vendor, fixture and generated paths.
  It matched common Rust process constructors and exec/spawn entry points,
  then filtered literal executable names. It can miss aliases, runtime-built
  argument lists, Rust invoking a script, and nonstandard wrappers. Follow
  selected matches to their callers and sort out test fixtures, oracles,
  forked/upstream ownership and vendored copies before changing anything.

## First production batches

| Priority | Source example | Disposition |
| --- | --- | --- |
| 1 | [Stuff owner PID probe](https://github.com/laputa-systems/stuff/blob/d0614e371dde862de8fad7ef4fe2595c3881d0c1/crates/mynpm/src/acquire.rs#L1237) | [#368](https://github.com/laputa-systems/stuff/pull/368) handles group signals; stacked [#369](https://github.com/laputa-systems/stuff/pull/369) handles owner liveness. Require native tests and preserve EPERM/unknown conservatively. |
| 2 | [Gluon Ninja and Python lookup](https://github.com/laputa-systems/gluon/blob/b64c05bcb19a1727d6820ab3cb672c36c783f6e5/crates/meson/src/modules/python.rs#L99) and [e clipboard discovery](https://github.com/laputa-systems/e/blob/2ecd55b43173ed16cfa0e83aab1a90528f6ed564/src/clipboard.rs#L116) | [e #59](https://github.com/laputa-systems/e/pull/59) merged as `1232a236`: real no-`which` detection passed on Linux; normal macOS and lint checks passed. Actual clipboard operations did not change. [Gluon #94](https://github.com/laputa-systems/gluon/pull/94) is in review; Linux passed and the Darwin fixture was corrected separately. |
| 3 | [VPN file digest](https://github.com/joshuarli/vpn/blob/c772ab3be6de11df68a2834b1790ade99aaccbbb/xtask/src/util.rs#L37) and [shadowdriver digest/extraction](https://github.com/joshuarli/shadowdriver/blob/44580c1858b3a16dc9d056f57796d3d38e67c7f5/src/ublock.rs#L139-L166) | Prove identical SHA-256 output/error behavior with a streaming owned API; keep the xtask bootstrap viable. Archive changes follow extraction limits and path checks, not just parity on a happy-path ZIP. |
| Fixtures | [Tansu FIFO](https://github.com/joshuarli/tansu/blob/fece6b895c10b8278e6e807a0cf51e20fd7e8c0e/src/paths.rs#L697) and [XSH/Oxish FIFO](https://github.com/laputa-systems/xsh/blob/2619f816a945e0355dc20d2186e77a856512a149/crates/oxish-client/tests/fifo.rs#L7) | Replace setup helpers when the native API is available on each supported target. Preserve FIFO permissions, umask and cleanup. Retain independent SSH/archive oracles. |
| Target-specific | [XSH macOS process listing](https://github.com/laputa-systems/xsh/blob/2619f816a945e0355dc20d2186e77a856512a149/src/modules/process.rs#L2072), [ctrs RSS](https://github.com/joshuarli/ctrs/blob/7af090518fb2555ceb112afd4fcec6011ea8dd4e/crates/ctrs/src/service.rs#L186), [Forge non-Linux scheduler probe](https://github.com/laputa-systems/forge/blob/6c4f9888c77fef4e05bb798ab5f9749d61e17d67/crates/forge-tool/src/scheduler.rs#L429-L435) | Keep contract and exact target verification. Forge's Linux path is already native. Do not start macOS changes just because the scan saw a fallback. |

Keep tools under test, requested tool invocations, compiler and Git execution,
security/isolation boundaries, and deliberate compatibility oracles. For
example, the audit saw native process inspection compared against `ps` in
usr tests; deleting that oracle would weaken the proof. Do not use a blanket
process ban or treat a lack of literal matches as cleared.

## Direct libc calls → Rustix

The follow-up used the same 80 source-scan repos, with 26 sampled files
across the four connector-only repos. The lexical pass found 4,001 direct
`libc::function(...)` matches across 39 of the 80 repos, plus 95
import/alias lines to inspect. This includes fixtures, fork internals and
declarations or comments that happen to match. It is not a count of safe
replacements; no call matches in a sampled file do not clear its repo.
Follow aliases and wrappers manually for prioritized paths. No builds or
tests were required just to enumerate sites.

| Start with | What must stay true |
| --- | --- |
| [mdevd-rs descriptor-relative filesystem ops](https://github.com/laputa-systems/mdevd-rs/blob/542aa29ff00e014a1acfa929b6e26a2a223098c7/src/engine/ops.rs#L87-L145) and [link/rename/unlink](https://github.com/laputa-systems/mdevd-rs/blob/542aa29ff00e014a1acfa929b6e26a2a223098c7/src/engine/ops.rs#L196-L219) | First Linux cohort: typed owned directory FDs, flags, path bytes and errors for standard `*at` operations. Preserve no-follow behavior, root-relative traversal, error handling and atomic temporary cleanup. Treat `O_PATH` metadata updates and privileged nodes separately until their exact semantics are proved. |
| [Kache private runtime directory](https://github.com/joshuarli/kache/blob/7b683be79d4719a0d2fc380de6da2a234359dbad/crates/kache-fs/src/runtime.rs#L33-L51) and [Stats owner check](https://github.com/joshuarli/stats/blob/cec217daec7d43453d912e599acff48017972206/agent/src/config.rs#L138-L160) | Replace effective-UID and equivalent filesystem operations without relaxing ownership, directory modes, fd-relative checks, or exact refusal errors. Use the fleet dependency under each crate's registry policy; do not change deployment. |
| [usr mail-state durability](https://github.com/joshuarli/usr/blob/64ef40b8a7cc3ca29b650faf7b15b7595caac85d/tools/usr-hook/src/mail/state.rs#L119-L134) | Preserve plain fd `fsync`, including the directory flush; do not silently replace it with full flush semantics on Darwin. Hold promotion until supported-target behavior is verified. |
| [XSH's existing libc hygiene test](https://github.com/laputa-systems/xsh/blob/2619f816a945e0355dc20d2186e77a856512a149/tests/libc_hygiene.rs) | Reuse resolved dependency features and documented alias mappings. Its name-based comparison can exceed the target API; keep intentional raw fd, `wait4` rusage, custom ioctl, and platform ABI exceptions. |

Rustix's own backend and Crabc's exported C ABI are not mechanical migration
targets. Match signal safety, errno, NUL/path semantics, and descriptor
ownership before removing a direct call. Rustix's backend choice and the
fleet libc are separate decisions; this audit does not change either.
