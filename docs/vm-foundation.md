# Fleet virtualization foundation: design for the first slice

This document decides what the fleet shares for running virtual machines, where the shared code
lives, and what the first slice (P1) changes. It serves the
[Fleet Creed](charter.md).

Source references are `path:line` at these commits: Laputa `da08f26e`, usr `9881d9b9`,
Buildlib `ae5fd61a`, XSH `92030279`.

## Recommendation

1. **Put the shared code in Buildlib as one XSH module, `src/buildlib/xsh/vm.xsh`.** Do not create a
   repository for P1. The P1 surface is about 330 lines (estimate), and Buildlib already packages,
   releases and locks XSH modules that usr consumes.
2. **Share supervision, not machine construction.** Each consumer keeps building its own QEMU
   argv. The module starts that argv, watches it, talks to it and guarantees it dies.
3. **Use the serial console as the only guest command channel in P1.** It is the only channel that
   exists in a stock installer, and it needs nothing installed in the guest.
4. **Bind QEMU's life to its supervisor with `-run-with exit-with-parent=on`.** Without it, a
   killed supervisor leaves QEMU running. That was reproduced here.

## What the two P1 consumers do today

| Duty | Laputa | usr `host/alpine/tests/vm.sh` |
| --- | --- | --- |
| Host target and argv | `system/qemu.xsh:100-162`, `:271-330` | `:121-127`, `:150-155` |
| Firmware | `system/qemu.xsh:185-214`, variable store discarded | `:114-119`, `:143-147`, variable store kept |
| Image and clone | Raw image with `snapshot=on`, `:292` | Empty 32G QCOW2, reinstalled every run, `:142`, `:157-176` |
| Readiness | Marker in the console log, `:721-771` | `login:` in the console log, `:43-52`, `:92` |
| Guest commands | None. The guest runs a proof by itself | Serial console through `nc` and a FIFO, `:54-69`, `:83-102` |
| File transfer | None in `system/qemu.xsh` | Read-only FAT share, `:139-140`, `:152` |
| Keys and screenshots | QMP, `:421-478`, `system/qmp.xsh` | Human monitor through `nc`, `:71-79` |
| Cancellation | `defer` and `cancel`, `:346-348` | `trap stop_vm`, `:32-37`, `:148` |
| Limits | Deadlines, plus fixed CPU and memory | Per-command timeouts, plus fixed CPU and memory |
| Death of the supervisor by KILL | QEMU survives | QEMU survives. It runs with `-daemonize` |
| Ownership | Process handle | Pidfile and `kill -0`, `:30` |

Three costs follow from the current code:

- `vm.sh` polls once per second (`:48`, `:173`), so each `must` can wait up to a second for a
  command that has already finished.
- Laputa checks that QEMU is alive by listing every process on the host
  (`system/qemu.xsh:350-356`). `process.wait_timeout` answers the same question from the owned
  handle, and `seed/self_hosting_boot.xsh` already uses it.
- Laputa repeats one loop three times: start, watch two logs for markers, enforce a deadline, stop
  (`system/qemu.xsh:358-403`, `:610-719`, `:722-771`).

## Contract

### Operations

| Operation | Result | Used by |
| --- | --- | --- |
| `host_target()`, `qemu_config(target)` | Executable, machine, CPU model, block device | Both |
| `firmware(config)` | Code and variable-store paths beside the QEMU binary | Both |
| `overlay(base, dest)` | A QCOW2 overlay. The base is never opened for writing | usr; Laputa's installed-disk harness |
| `start(qemu, argv, console_log, qemu_log)` | `Guest` | Both |
| `watch(guest, ready, failures, from, deadline)` | `Ready`: milliseconds until the marker, and QEMU's status if it has already exited | Both |
| `console_argv(socket, log)` | Serial arguments: a Unix socket plus a complete log file | usr |
| `console_send(socket, text)` | Unit. For installer prompts, which are not shell commands | usr |
| `console_run(socket, command, deadline)` | `Reply = {status, text}` | usr |
| `qmp_run`, `qmp_run_until`, `key_step` | As in `system/qmp.xsh` today | Both |
| `wait_exit(guest, deadline)` | QEMU's `Status` after the guest powers itself off | Both |
| `stop(guest)` | Unit. TERM, then KILL after 5 s, then reap | Both |

`Guest` is `{handle, console_log, qemu_log}`. A guest is **running** or **exited**, and the process
handle is the only record of which. No state file, pidfile or registry exists.

`start` takes the consumer's whole argv and appends only what supervision needs. Laputa's exact-argv
tests therefore keep their expected values. CPU and memory limits stay in that argv.

### Failures

```text
error VmError = HostUnsupported(what) | GuestFailed(marker) | Exited(phase, status)
              | Deadline(phase) | Indeterminate(operation)
```

`QmpError` moves unchanged. Three rules apply:

- A nonzero guest command status is a `Reply`, not an error. The usr journey asserts on both.
- `Indeterminate` means that the request was sent and its answer was lost. The module never retries
  it. Laputa already applies this rule to QMP mutations (`system/qmp.xsh:105-107`).
- `watch` checks the failure markers before the ready marker, and reports an early QEMU exit at
  once instead of waiting for the deadline.

### Cancellation and crash cleanup

| Event | Outcome |
| --- | --- |
| The scope ends, fails, or receives TERM | `defer stop(guest)` terminates and reaps QEMU |
| The supervisor is killed with KILL | The kernel signals QEMU, because `start` adds `exit-with-parent=on` |
| Files remain after a KILL | The run directory is disposable. The next run deletes it |

Tested here with a supervisor on XSH `702157aa`, QEMU 11.1.4 and one KVM guest per run:

| Signal to the supervisor | Without the option | With the option |
| --- | --- | --- |
| TERM | QEMU gone at the first check | QEMU gone at the first check |
| KILL | **QEMU still running after 3 s** | QEMU gone at about 100 ms, the check interval |

Two consequences bind every consumer. `-daemonize` is not allowed, because it detaches QEMU from its
supervisor. The process that calls `start` must outlive the guest.

`start` probes `-run-with help` and returns `HostUnsupported` when the option is missing. The
release that introduced the option, and its behavior on macOS, were not checked.

An overlay's liveness needs no pidfile either. While QEMU holds the overlay, `qemu-img info` fails
to get the write lock. After QEMU exits it succeeds. Both were observed here.

### Guest commands

| Channel | Before the guest has an agent | After | P1 |
| --- | --- | --- | --- |
| Serial console | Works in a stock installer and at a login prompt | Works. Kernel messages can mix into the text | **Yes** |
| SSH | Needs a server, a key and a network. The journey's answers file sets `SSHDOPTS=none` | Clean stdout and stderr, and file transfer | No |
| virtio-serial | Needs a process in the guest that opens the port | Clean stream without a network | No |
| vsock | Same, plus `/dev/vhost-vsock` on the host | Clean stream without a network | No |

This host has no `/dev/vhost-vsock` until someone loads the module as root, and XSH has no vsock API.
Laputa's drills already run their own virtio-serial agent
(`tests/integration/guest_drill.xsh:429-431`), and it stays theirs.

`console_run` writes the command followed by `echo vm-NONCE-$?-end`, then reads until that line
appears with digits in place of `$?`. The echoed command cannot match. A throwaway XSH prototype
passed on q35 and `microvm`, kept statuses 0 and 1, and opened a new connection per command. It also
ran on the XSH that usr pins and on the host XSH in Laputa's checkout. It exposed two requirements:

- Send nothing until `watch` has seen a prompt. Bytes sent earlier were lost.
- Pass `extended: true` to `regex.find_bytes`. The default syntax treats `+` as a literal.

### Left to consumers

- Machine shape, devices, GPU, displays, kernel words and disk order.
- Profiles, proof markers, boot generations, screenshot checks and installer answers.
- What a base image contains and when it is stale.
- File transfer. usr keeps its read-only FAT share, which is argv.
- Tap devices, network namespaces, SSH and guest agents.
- Scheduling guests against each other. Host-wide memory admission is the kernel's, through the
  experimental budget tree in [host resource admission](#host-resource-admission); only Asterinas
  serializes its own guests (`VmExclusion`, `test/qualification/qualcore/qemu.py:162`).
- Snapshots, restore and any second VMM. There is no backend interface.

## Host resource admission

Threadripper serves production (the Stuff and Stats guests, the ctrs containers, DNS) and runs development work, so experimental work runs inside a kernel-enforced budget and exhausts its own memory rather than the host's.

- **The tree:** usr's `experimental-cgroup` OpenRC service creates `/sys/fs/cgroup/experimental`: no swap, cpu.weight 50, pids.max 32768, and the limits in `/etc/conf.d/experimental-cgroup`, which since 2026-12-24 are memory.max 32G and memory.high 28G. Its classes are `niceforge` (root-owned; 0 on Threadripper, which runs no Linux runners) and `bench`, `agent` and `qualification`, which are delegated to the user.
- **Production protection:** the `stuff-primary-vm` guest has memory.min 10G (`vm_memory_min` in `/etc/conf.d/stuff-primary-vm`). `stats-recovery-vm` has 6G (its init script). The ctrs service and the parent cgroup of its containers have memory.low 4G and cpu.weight 1000 (usr's `services/ctrs` `start_post`). earlyoom is the process-level backstop. Since 2026-12-22 it kills the largest process first (`--sort-by-rss`) and leaves out the guests and the engine with `--ignore '^(qemu-system-|ctrs)'`; `avoid_cmds` alone has no effect once it sorts by size. The earlier file is `/etc/conf.d/earlyoom.pre-sort-by-rss`.
- **The engine's floor reaches no container.** A parent's memory.low covers children that set none only when cgroup2 is mounted with `memory_recursiveprot`. usr's service remounts it that way, but on 2026-12-24 the mount had lost the option, and any later cgroup2 mount from the host's cgroup namespace without it clears it again. So a container or service that must survive memory pressure sets a floor of its own: `--memory-reservation` in ctrs, `memory.min` in `rc_cgroup_settings` for an OpenRC service. The registry ingress does ([units](../deploy/native/), not installed yet: [STUF-134](../TODO.md#stuf-134--p2--roll-out-one-tunnel-per-native-reader)).
- **Joining a budget:** `doas smolrunners-launcher --cgroup /sys/fs/cgroup/experimental/<bench|agent|qualification>/<leaf> --memory-max <N> [--pids-max <N>] -- <command>`.
  - The launcher (Niceforge `crates/launcher`, installed at `/usr/local/bin`) creates the leaf with no swap and `memory.oom.group`. It runs the command as the invoking user.
  - It exits 75 when the leaves' committed limits would exceed the tree's.
  - It refuses the `niceforge` class and any path outside the tree.
- **The guard:** buildlib's `vm.start` refuses to start a guest on a host that has the tree, unless the caller is inside it. Hosts without the tree, hosted runners and macOS are unaffected.
- **Proof (2026-12-20):**
  - A 512 MiB `dd` launched into a 256M agent leaf was killed by the leaf's own OOM (`oom_memcg=/experimental/agent/lprobe`), with the command running as uid 1000. The production cgroups' `oom_kill` counters and the ctrs PIDs were unchanged.
  - A 30G request exited 75.
- **Agents and qualification (2026-12-21, usr #274, asterinas #23):** usr's `agent-admit` wraps the launcher (it keeps HOME and the caller's environment, which a bare `doas smolrunners-launcher` call does not). Every subagent-bridge worker starts in its own `agent/bridge-<backend>-<id>` leaf (4G, 4096 pids); exit 75 is reported as a busy host, never an unbudgeted start. The `claude`, `codex` and `pi` launch shims start each new session in a 6G leaf; a session already inside a leaf stays there. Heavy builds use `agent-admit --class bench --memory-max N -- cmd`. `USR_ADMISSION=off` is the emergency opt-out. Asterinas `run.py` runs unchanged in an `experimental/qualification` leaf (its selftest passed 142/142 there); the legacy `/sys/fs/cgroup/qualification` and its `/etc/local.d` script are removed (backup `qualification-cgroup.start.pre-admission`). These take effect on a host once its `~/usr` is synced and the bridge server is reconnected.
- **Still unbudgeted, by design:** login shells, ish and tmux (the owner's control plane must work when the tree is full), sessions already running, clients started outside the shims, hand-started guests, and OpenRC services and cron (which have their own protections). The tree counts committed limits, not use, and 32G is too much for this host: of 62G, the guests hold 16G, earlyoom acts below about 9.3G available, and the engine, services and unbudgeted sessions use about 9.5G, which leaves 24G to 27G. Above that, earlyoom starts killing before the tree reaches its own limit. Lowering memory.max to 26G and memory.high to 24G is an owner decision (STUF-235).

## Extraction boundary

Everything is XSH. Nothing in P1 is performance-critical or needs a native API that XSH lacks, so
there is no Rust.

### What leaves Laputa

| Source | Destination in `vm.xsh` | Change |
| --- | --- | --- |
| `system/qmp.xsh:1-114`, whole file | Same names | None. It has no Laputa imports |
| `QemuTarget`, `QemuConfig`, `system/qemu.xsh:20-33` | Same names | The two display fields stay in Laputa |
| `qemu_target`, `host_qemu_target`, `:100-162` | Same names | `HostUnsupported` replaces `LaputaError.Profile`. `console` becomes the serial device name |
| `QemuFirmware`, `qemu_firmware`, `:179-200` | `Firmware`, `firmware` | Same error change |
| `qemu_option_value`, `:203-205` | Same name | None |
| `qemu_config`, `:245-249` | Same name | None |
| `qemu_stop`, `:346-348` | `stop` | Public |
| `qemu_process_live`, `:350-356` | Deleted | `process.wait_timeout` replaces it |
| `QemuQmpKey*`, `qmp_key_step`, `:421-431` | `key_step` | Public, because usr types a login |
| `QemuControl`, `qemu_control`, `:491-498` | Same names | None |
| `qemu_log_text`, `:522-527` | Same name | None |
| `screenshot_is_valid`, `:530-532` | Same name | None |
| The loops in `:377-402`, `:629-705`, `:741-770` | `start`, `watch`, `wait_exit` | See below |

`overlay`, `console_argv`, `console_send` and `console_run` are new. usr needs them.

### How the loops lose their Laputa types

- **`ProofMarkers`:** `watch` takes `ready: Str` and `failures: List[Str]`. Laputa passes
  `profile.proof.ready_marker` and `[@proof.failure_markers, profile.proof.failure_marker]`.
- **`SystemProfile` and `ProfileOutputs`:** `start` takes an argv and two log paths. Laputa keeps
  `qemu_command_argv`, `boot_command_argv`, `kernel_cmdline` and `gpu_args` as they are.
- **`LaputaError`:** Laputa wraps `VmError` where it names the profile and the log paths.

`run_test`, `run_until_ready` and `qemu_run_asterinas_reference` stay in Laputa under their current
names and signatures, with their loops replaced by calls. Their callers do not change.

### How consumers acquire it

Buildlib packages every top-level `src/buildlib/xsh/*.xsh` file except tests
(`scripts/package_xsh.py`) and publishes `buildlib-xsh.zip` on an immutable `release-<sha>` for each
green main commit. Consumers pin the archive's URL, size and SHA-256, plus a SHA-256 per module.

- **usr** already runs `bootstrap/xsh-library-run TARGET RUNTIME_LOCK LIBRARY_LOCK ENTRY`. P1 adds
  `bootstrap/vm-library.lock` for the journey. `sync` keeps its current lock, so a VM update cannot
  change `sync`.
- **Laputa** has no library lock today. Most of its entry points set `XSH_MODULE_PATH` to the
  repository root alone, for example `infra/asterinas/qualify.sh:108` and
  `infra/asterinas/run-guest-case.sh:110`. A second path entry would mean changing every one of them.
  Instead, `ci/xsh-release` also fetches the pinned archive and installs `vm.xsh` into a git-ignored
  `vmlib/` directory at the root, and `system/qemu.xsh` says `use vmlib.vm`. That import form was
  tested here with the root as the only module path.

### Why Buildlib and not a new repository

| | Buildlib | New `laputa-systems/vm` |
| --- | --- | --- |
| Release, lock and verification | Exist | Build and maintain a second copy |
| usr acquisition | One new lock file | One new lock file |
| CI, charter, catalog entry, agent docs | Exist | New |
| New files for P1 | Module, test, one `make` target | Those plus a repository |
| Moving later | Move one file and change each consumer's lock | Not needed |

**Strongest counterargument.** Buildlib's charter covers build inputs and says not to become "a
collection of runner tricks". VM supervision is not a build input. Buildlib also releases only when
its tests and lint are green, so a broken VM test would hold back build fixes for the whole fleet.

That argument is right about identity and wrong about timing. A repository for one module is
machinery that deletes nothing. The risk is contained by two rules: Buildlib's CI runs only
deterministic tests against a fake QEMU, and KVM proof runs in the consumers.

**Move the module to its own repository when one of these becomes true:**

- it needs a compiled component or ships guest images;
- its own CI has to boot guests;
- a consumer needs it from a language other than XSH.

Laputa is the other existing candidate. It is a worse home: it has no library release, and usr would
depend on a distribution to test its provisioner.

## P1 packet

**Outcome.** The usr Alpine journey and Laputa's profile proof both run on `vm.xsh`, and the code it
replaces is gone.

### Write scope

| Repository | Files |
| --- | --- |
| Buildlib | `src/buildlib/xsh/vm.xsh`, `src/buildlib/xsh/vm_test.xsh`, `Makefile` (`test-vm`), the `test` workflow, `AGENTS.md`, the README row (hosting condition and three triggers: needs a compiled component or ships guest images; its CI must boot guests; a non-XSH consumer) |
| Laputa | `system/qemu.xsh`, delete `system/qmp.xsh`, `ci/xsh-release` and its pin file, `.gitignore`, and the importers of `system.qmp`: `tests/integration/guest_drill.xsh`, `tests/integration/g2_lifecycle.xsh`, `tests/system/fixtures/qmp-client.xsh` |
| usr | `host/alpine/tests/vm.sh` (launcher only), new `host/alpine/tests/vm.xsh`, `bootstrap/vm-library.lock`, `docs/development.md:138` |

Out of scope: Laputa's installer proofs, which are [the next slice](#second-laputa-slice-installed-disks),
its remaining QEMU launchers, SSH, vsock, snapshots, `microvm`, macOS proof, and the
rest of the audit's consumers.

### Order

1. Buildlib lands `vm.xsh` with its tests. Both consumers can develop earlier against a local archive.
2. Laputa and usr adopt in parallel. Their write scopes do not overlap.
3. Delete the old code in the same change that adopts the new code.

### Base image for usr

The journey reinstalls stock Alpine on every run. P1 installs once, powers the guest off, and keeps
the disk and its firmware variable store as a read-only pair. Each run uses an overlay of the disk
and a copy of the variable store. The pair is keyed by a digest of the ISO checksum, the answers
file and the install step. It is published by rename, only after a clean power-off.

The install pulls packages from Alpine edge, so a kept base ages. `vm.sh --fresh` reinstalls, and a
change to the provisioner's package set needs one fresh run.

### Acceptance

```sh
# Buildlib
make test-vm XSHT=/path/to/xsht
make test && make lint

# Laputa
make check lint test-system
make profile-test
ARCH=x86_64 make installer-qemu-test

# usr
sh host/alpine/tests/static.sh
sh host/alpine/tests/vm.sh --fresh
sh host/alpine/tests/vm.sh
```

Reviewers also check these points:

- `vm_test.xsh` covers a nonzero command status, a lost reply, an early exit, a deadline, a failure
  marker, and KILL of the supervisor.
- Every `must` and expected-failure assertion in `vm.sh:178-295` exists in `vm.xsh`.
- `rg 'nc -U|daemonize|qemu.pid' host/alpine/tests` finds nothing.
- The second usr run skips the install. Compare its time with the baseline.

**The usr gate is red and P1 must turn it green.** The journey stopped at the desktop step
(`vm.sh:258`) on a version check, not on disk space: see [open work](#open-work).

### Expected deletions

These are estimates from line ranges, not a finished diff.

| Where | Removed | Added |
| --- | --- | --- |
| usr `vm.sh` | The driver, `:17-110`, and the host setup, `:114-127`: about 108 lines | About 30 lines of argv and base-image code |
| Laputa `system/qmp.xsh` | 114 lines | 0 |
| Laputa `system/qemu.xsh` | About 200 of 816 lines | About 40 lines of calls |
| Buildlib | 0 | About 330 lines, plus tests |

P1 is roughly neutral in production lines. The gain is one implementation of crash cleanup, QMP and
deadlines, and a usr journey without its reinstall. The deletions that pay for the module come when
the remaining consumers adopt it.

### Risks

| Risk | Response |
| --- | --- |
| Laputa's fake-QEMU tests write the console to stdout | Keep `-serial stdio` for Laputa. Only usr uses the console socket |
| Laputa runs one path in a container with its own QEMU (`infra/asterinas/run-guest-case.sh:110`) | Check that QEMU for `exit-with-parent` before adopting |
| `make check` in Laputa needs `vmlib/` to exist | Fetch it with the pinned XSH, which the same targets already need |
| Three XSH pins must all accept the module | Run `xsht check` on `vm.xsh` with each consumer's pin before release |
| Unix socket paths have a length limit | `console_argv` rejects a path that is too long, before QEMU starts |

### What would make this the wrong move

The plan assumes that consumers differ in machine shape but agree on supervision. If Laputa's three
loops cannot become `start`, `watch` and `wait_exit` without a Laputa-specific parameter, the shared
part is only QMP and argv helpers. In that case stop after the QMP client and the crash-cleanup
option, and leave the loops where they are.

## Second Laputa slice: installed disks

The Laputa Workstation campaign needs a cached installed disk, so its harness is a consumer of this
module and not a second one. It starts when Laputa's P1 branch merges.

1. **LAP-82:** the installer proofs take their machine, devices and command line from
   `system/qemu.xsh`. Their own supervision loop is deleted for `start`, `watch`, `wait_exit` and
   `stop`.
2. **LAP-125:** an installed base disk and its firmware variable store are kept as a read-only pair
   under a key. Each scenario boots an overlay of the disk and a copy of the store.

Accept it when two scenarios run at once from one base, the pair is unchanged afterward, an
interrupted install publishes nothing, and cold and warm times are recorded. A time budget becomes a
gate only after those measurements.

Laputa owns the key, the promotion rule, the installer and every assertion. usr's prepared base also
has a key and a promotion step. Move that code here only if both turn out the same once both exist.

## Fleet audit

Read from each origin default branch. Deletions are estimates from reading, not trials.

| Repository | What it has | Deletes |
| --- | --- | --- |
| Asterinas `d7237b01` | Python runner with its own evidence contract: `test/qualification/qualcore/qemu.py` (335 lines), `supervisor.py` (680), `qmp_pause.py` (57); `tools/qemu_args.sh` is argv for the upstream OSDK | At most `qmp_pause.py`, unless the runner moves to XSH |
| Tinyland `6c78b27` | `tinyland/harness/run-proof.sh` (107), `seat-proof.sh` (90, repeats its supervision at `:22-60`), `qmp.py` (65), `seatd/harness/vm-qualification.sh` (131), `vm-qmp.py` (38); none survives SIGKILL cleanly | Supervision and QMP clients; best next consumer |
| mdevd-rs `542aa29` | `tools/check-qemu.sh:18-60`, `tools/check-combined.sh:96-125`: the same supervision block with inline Python QMP | Both blocks |
| crabc `c0f26ec0` | `.github/scripts/xsh_guest.py` (87), diskless guest, `:69-77` runs QEMU | About 9 lines |
| ctrs `ecff8a71` | `crates/ctrs-vmm/src/apple.rs` (649), Virtualization.framework; no VM on Linux | 0 |
| Niceforge `fb6c0ff6` | `smolrunners/native/macvm/` (Swift, macOS guests), `host/macvm.rs` (1240), `host/smolvm.rs` (163) | 0 |
| bctl `7f4a5e4c` | `crates/runtime-smolvm`, `crates/runtime-nanos`: Rust product runtimes on libkrun | 0 |
| XSH `92030279` | No harness of its own; uses Laputa's and crabc's | 0 |

bctl already tests that its runner exits when the supervisor gets TERM or KILL
(`crates/runtime-nanos/src/supervisor.rs:531-534`), the precedent for the crash rule here.

**P4: drop it.** `ctrs-vmm` boots Linux guests from a Rust library over vsock; `macvm` installs and
clones macOS guests from a Swift CLI. They share only the generic machine configuration, block
attachment, NAT device and stop delegate. This is from reading the code; nothing was run on macOS.

## Measurements so far

Functional runs on a busy Ryzen 9 9950X host with QEMU 11.1.4. None is decisive.

- Crash: after SIGKILL of the launcher, plain QEMU was still alive at 3 s; with
  `-run-with exit-with-parent=on` it was gone at about 100 ms. SIGTERM ended both at once.
- Direct kernel boot (q35, 1 vCPU, 256 MiB) to first command 409 ms; serial round trip 4.6-5.7 ms.
  Load was not recorded.
- usr journey, one run at load 3 to 4: stock Alpine install 32 s (`vm.sh:157-176`), then boot to
  login 12 s.
- Disk forks (2026-12-20, `joshuarli/boxes@42cd1bb5878733361b9cfcf30ba666191e23b1fa`, load 3 to 24, so
  only ratios count). Six forks of one 755 MB QCOW2 Alpine disk that had booted once, on ext4, then six
  guests booted at once, five alternating pairs:

  | | `qemu-img create -b` | `cp` |
  | --- | --- | --- |
  | Made and flushed | 0.03-0.26 s | 21-28 s |
  | Disk used, before and after booting | 1.2 MB, 20 MB | 4.5 GB, 4.5 GB |
  | Disk used after each guest wrote 200 MB | 1.25 GB | 5.8 GB |
  | Until all six answer over SSH | 14-17 s | 14-17 s |
  | Page cache for the disks | 0.8 GB | 4.8-5.3 GB |

  The memory of the six QEMU processes was the same. **All six guests had the same machine ID and SSH
  host key**, because their disk had booted before: a fork of a booted disk has to be given new ones.
- Workspace forks (same commit, in an Alpine guest with 2 CPUs and 1 GiB, 2.0 GB in 45,000 entries,
  three alternating pairs of six forks): XFS reflinks took 11-14 s and 151 MB, full copies 150-254 s and
  15.4 GB. A workspace of many files gains from reflinks; a VM disk is one file, and an overlay of it
  does not need a filesystem that can clone.
- Not measured: q35 against microvm with repetitions, SSH command latency, vsock (no
  `/dev/vhost-vsock`), virtio-serial (times out, cause unknown), teardown, the desktop step.

## Open work

0. **Firecracker experiment (owner, 2026-12-20).** buildlib #132 measured Firecracker well ahead of q35 for disposable direct-boot guests. The owner authorized a bounded experiment. QEMU q35/virt stays the full-system, graphical, firmware and installer backend. Firecracker is a candidate for high-density disposable Linux execution. QEMU microvm is the lighter option where keeping QEMU pays. Apple VZ covers macOS. Device models stay different; lifecycle, image provenance, resource limits and result collection are what to unify. First come a corrected benchmark (a snapshot barrier before the workload, a fair microvm configuration, counterbalanced rounds, PSS and host memory, cold and warm cache, CPU including the supervisor, real workloads) and an opt-in Firecracker path for one Laputa direct-kernel proof. Provisional targets are under 250 ms cold readiness, under 100 ms warm restore, low single-digit milliseconds per command dispatch, and dense execution without memory amplification. No generalized backend abstraction until real fleet workloads show the benefit. Results (2026-12-20):
   - **Opt-in path:** laputa #77 added the Firecracker path for the offline trust-journal proof.
   - **Snapshot restore:** laputa #79 qualified restore at a reusable barrier: drivers loaded, nothing mounted, no network. Each restore gets its own disk, and a 32-byte seed sent on the serial console reseeds the guest RNG and writes a new machine-id. Two live restores from one snapshot share no writable state or identity, and the test fails when they share a disk.
   - **Timings:** spawn to ready is 29 ms restored against 426 ms cold (71 ms with the snapshot evicted from cache). The whole 9-boot proof takes 2.1 s restored, 4.9 s cold and 9.1 s under QEMU. Most of the gain over the old 18.6 s comes from polling every 25 ms instead of every 2 s.
   - **Density (laputa #84):** at 32 concurrent 160 MiB guests, restored work finishes at p50 90 ms against 966 ms cold, with 290 MiB aggregate PSS against 5.1 GiB. Laputa and buildlib both pin v1.19.0.
   - **Persistent barriers (laputa #85):** an opt-in store (`LAPUTA_FC_BARRIER_STORE`) keeps barrier snapshots across test-suite runs under a key of every input the snapshot depends on, with one flock per key and bounded retention. Repeat invocations run at 0.52–0.59x of the per-invocation wall time.
   - **Backend shootout (buildlib #138):** Firecracker leads q35 on launch-bound guests and by 3–15% on multi-second workloads; q35 stays the default.
   - **Not proven:** diff snapshots and aarch64 Firecracker.

1. Finish usr's port. `refactor/alpine-shared-vm` replaces usr's separate supervisor
   (`vm_qemu.xsh`, `vm_qmp.xsh` and the `nc` bridge) with the released `vm.xsh` and keeps the journey
   assertions. Its first run reached the end of the desktop install. The second stopped at the
   anonymous GitHub API limit (60 requests an hour per address), so the graphical steps are unproven.
   Alpine's modular QEMU here lacks `virtio-gpu-pci`; the journey needs a QEMU with the GL display
   modules.
2. Laputa's cached installed disk (LAP-125): two scenarios on overlays of one base, each with its
   own firmware variables.
3. Take the missing baselines with repetitions and recorded load.
4. Image factory (owner direction, 2026-12-20). usr's locked Alpine disk builder
   (`host/alpine/disk.sh lock|build`, usr #252) is the start: a package lock, a
   content-addressed store of the locked inputs, an offline build in a guest, and
   a seal step that removes host keys, machine IDs, seeds and passwords so each
   boot gets a fresh identity. Before any shared code moves, three pieces of
   contract are needed:
   - **Publication:** an immutable image plus manifest, published by renaming a
     staged directory into place, as Laputa already does.
   - **Reproducibility, named per artifact:**
     - *input*: the same locked inputs;
     - *functional*: the same packages, files and probe results;
     - *byte*: the same image digest.
   - **Consumers:** usr's installed, server and desktop checkpoints, then Niceforge.

   **Niceforge as the second consumer** (read-only survey of `8bfe0dec`):
   - **What it has:** smolrunners' `images/alpine324` and `images/debian13`
     already pin a base image digest and digest-checked downloads in an
     `image.toml` plus `manifest.json`, so they are input-reproducible.
   - **What it lacks:** a shared store and a seal step.
   - **NICE-51:** its draft RFC asks for byte-reproducible ext4 templates,
     because the runtime identity hashes their bytes. That is the byte rung of
     the taxonomy above.
   - **Scope:** the runtime under those images is the paused SmolVM fork, so
     sharing stays limited to inputs, store, seal and manifest. No boot or
     runtime mechanics move until SmolVM resumes.
