# Static musl first cohort

This inventory covers the named Linux artifacts under Stuff's [static musl policy](../policy-development.md#static-musl-for-owned-linux-builds). It records linkage and identifies the remaining provenance and runtime gaps.

## Node 26.14.0

Both targets are **dynamic musl**. The current release `e82f968ba3a93a6979a9099b9448ced6dc10cc81` publishes byte-identical archives to the Stuff lock at release `0d7ecf8ade21af425f7a2c76b8edf74433f75d33`. I hashed both current archives, streamed regular ELF members out, and inspected program headers and dynamic tags with `readelf`. Each archive contained exactly one ELF, `node/bin/node`. The declared producer recipe uses native Alpine musl 1.2.6 and static C++ and GCC support libraries. Its hardening results explicitly record the dynamic musl loader and libc dependency. The recipe's `sources.lock.json` hash matched `f5df342a5139e6f29ecee567ee16c4a54ebf6ecdf34b771ff23dfda313609432`.

| Target | Archive SHA-256 | `node/bin/node` SHA-256 | ELF linkage |
| --- | --- | --- | --- |
| AArch64 | `808cd0c86b101c4254fb1859a2d1222f1ad5a9b406e80cc49e68a7a5e764731a` | `4feb96b57eef38b274eadc47b2ebeb09c0224f76eafb03f2ed658d96c82c2ca7` | `/lib/ld-musl-aarch64.so.1`, `libc.musl-aarch64.so.1` |
| x86-64 | `c05f4617182ab56c699da60e8c633d75427ab73fe9f1c2ad7c1b0a06f05c8537` | `61c3718b2f40c949efac09779353490312a0ea977f53eb9d098aec1f219514df` | `/lib/ld-musl-x86_64.so.1`, `libc.musl-x86_64.so.1` |

[Current producer release and manifests](https://github.com/laputa-systems/node-build/releases/tag/release-e82f968ba3a93a6979a9099b9448ced6dc10cc81), [Stuff tool lock](https://github.com/laputa-systems/stuff/blob/975ab5016b9e7f7464025a480f80d51deb36b207/.github/tools.lock.json)

## CPython 3.15.1

Both targets at Stuff's pinned release `eba18a204a0a33a6470be0469390eb7ff3583eeb` are **dynamic musl**. The downloaded archives matched the lock, release metadata and producer manifests. The pinned producer `sources.lock.json` hash matched `11e445ada8a96aa4f4a75743233d3046ac31ff83145e8de6b9102ec7fcd6b1ec`. The newer release `13761cde0eb4fd3bd8ba85ca14d55b63487f0f12` has different archives with the same version label. That release and the standalone compatibility tarballs remain **unverified** here.

| Target | Archive SHA-256 | `python/bin/python3.15` SHA-256 | ELF linkage |
| --- | --- | --- | --- |
| AArch64 | `440a1906b979b16eff521811d77f54f146ff427d1e1f8c99497a73d8f4a0f94d` | `884c7abdb43581e7187d5a39a68165d4f1318db18e3e9843095b76c9f3b13baf` | `/lib/ld-musl-aarch64.so.1`, `libpython3.15.so.1.0`, `libc.musl-aarch64.so.1` |
| x86-64 | `cd45df116216a278a3a3e9cbb3e5f3be21f90dc8834729800fe9846d7b920c52` | `73c65e32f9e09e9d749eef30ca708b48ebc8d19ff50db89735894f3c48e1ffa4` | `/lib/ld-musl-x86_64.so.1`, `libpython3.15.so.1.0`, `libc.musl-x86_64.so.1` |

Each archive contained one ELF executable and 63 ELF shared objects, including `libpython` and the extension modules. All shared objects had a musl dependency. Some also needed `libpython3.15.so.1.0` or `_hashlib_graviola.abi3.so`. Treat this as a **shared module and embedding ABI obligation** for the static interpreter migration. The `python3` symlink resolves to `python3.15`. The `pydoc3` and `python3-config` aliases resolve to scripts. The wrappers belong in entry-point qualification.

[Pinned producer release and manifests](https://github.com/laputa-systems/python-build/releases/tag/release-eba18a204a0a33a6470be0469390eb7ff3583eeb), [newer producer release](https://github.com/laputa-systems/python-build/releases/tag/release-13761cde0eb4fd3bd8ba85ca14d55b63487f0f12)

## Helium 0.20.3.1

| Target and artifact | SHA-256 | Classification and evidence |
| --- | --- | --- |
| x86-64 public r6 archive | `61788ea583735fca773aae2b4cce76033bbfb8af7ffb1a238cfd648898f8d462` | **Dynamic musl**, producer-witnessed exact archive. Release metadata, checked sidecar and archive-bound acceptance record agree. The release at `d5188f14bc4dfa307903572713ad67590cd4f704` staged before packaging. Staging required the browser to use `/lib/ld-musl-x86_64.so.1`. |
| AArch64 r8 owner-qualified archive | `dd9762a89002bc60484285ef4a25d214166144dd47981929003cc0719debed61` | **Dynamic musl**, producer-witnessed qualified archive. The pinned source `304730f6cd8ab8fc6b03d871d9e8f6ddb56d1382` required `/lib/ld-musl-aarch64.so.1` during staging. The qualification record matches the extracted browser to the build output at `d9a18a03e61a73ef044fd20b15626f8fe8c55ee4780fa22ca31eccb1ba39a848`. |

I checked the release metadata, small sidecars, exact producer scripts and the ARM qualification record. I reused the producer archive-byte evidence instead of downloading the large archives. Per-helper linkage for the exact `helium_crashpad_handler`, `chrome_sandbox` and other subprocesses remains **unverified** in this pass. The declared runtime includes the wrapper and graphics shared libraries such as EGL/GLES and Mesa. Those carry a **shared module closure obligation** as well as a sandboxed runtime qualification requirement. Other Helium private or appliance pins are outside these exact identities.

[r6 release and sidecars](https://github.com/laputa-systems/chromium-build/releases/tag/helium-0.20.3.1-r6), [r6 release workflow](https://github.com/laputa-systems/chromium-build/blob/d5188f14bc4dfa307903572713ad67590cd4f704/.github/workflows/release-linux.yml), [r6 staging check](https://github.com/laputa-systems/chromium-build/blob/d5188f14bc4dfa307903572713ad67590cd4f704/scripts/stage-runtime.py), [r8 owner qualification and digests](https://github.com/laputa-systems/chromium-build/tree/62511048eb82b1768e556f1d546e5f1283523626/docs/qualification/2026-11-17-hid-unavailable)

## XSH control

The two raw executables at usr's pin `5cafd2c0ba162a51e526c248c71a4af969303784` are **exact-digest static linkage passes**. I downloaded and hashed the files against the usr lock and release metadata, then checked `readelf -h -l -d -W`. The exact release recipe passes `target-feature=+crt-static` on both musl targets. That is declared musl provenance. I did not find an output-bound canonical builder linker trace. Stuff's full existing verifier rejects both binaries for the GCC 9.4.0 object note.

| Target | `xsh` SHA-256 | ELF linkage |
| --- | --- | --- |
| AArch64 | `e3db63f3d1183dd33bc18d52897893861b3b875d922ed99f07db09819919eb29` | `ET_EXEC`, no `PT_INTERP` or `DT_NEEDED` |
| x86-64 | `5ba7b2e8a5eadfd5e9da28a4b0c489ac2c4b418a2cbc2f091147c6751d33547a` | static PIE, no `PT_INTERP` or `DT_NEEDED` |

The optional `xshi` raw helpers at the same release showed the same static linkage and GCC-note outcomes. Their AArch64 and x86-64 hashes were `cbbcfffed843b898aa6b723b3d8ab8859da5af40dae0a323859f4f6deb6c3d42` and `d53c18785f938ff034a236de6a99955fa589c7c61dff3054a65f9c95281cd90c` respectively. The core archive, `xsht`, and newer XSH release are outside this byte sample.

[XSH producer release](https://github.com/laputa-systems/xsh/releases/tag/release-5cafd2c0ba162a51e526c248c71a4af969303784), [pinned XSH build recipe](https://github.com/laputa-systems/xsh/blob/5cafd2c0ba162a51e526c248c71a4af969303784/.github/workflows/release.yml), [usr lock](https://github.com/joshuarli/usr/blob/0d0ee1e9117a619c812ffbb10a556daf56d9739b/bootstrap/xsh-runtime.lock)

## Coverage and candidate

The current Stuff rule recognizes public binary-tool prereleases and checks downloaded files in the release job. Missing cohorts include private producers, non-tool build repositories, packaged helper and subprocess trees, APK and wheel payloads, and OCI per-architecture images. A launcher, symlink, image label or archive name cannot establish the linkage of its ELF targets. Each target architecture needs its own final bytes, machine check, digest-linked build provenance and loader-free behavioral evidence. Shared plugins need an explicit module/host ABI and closure check.

The canonical verifier's opt-in per-file gate binds the expected machine and SHA-256 to the final extracted executable's static ELF check. It distinguishes executables and static PIEs from relocatable objects and dependency-free shared objects, and rejects duplicate or unterminated dynamic tables. Existing embedded prerelease checks stay valid during adoption. Digest and ELF checks establish byte identity and linkage structure. Pinned musl build/link provenance and loader-free behavior still need separate evidence for each producer and target.

Locally linked x86-64 controls without libc passed as static ET_EXEC and static PIE. The verifier rejected an ordinary shared object with a nonzero entry point, a relocatable object, and a glibc-linked executable. Artifact inspection used file reads and `readelf`, with no execution.
