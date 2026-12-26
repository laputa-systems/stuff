# Roadmap

## Strategic era framing

| Era | Existing work that advances it |
| --- | --- |
| 1. Component sovereignty | Dependency ownership and release archives. |
| 2. Vertical integration | Shared in-process foundations and Forge qualification. |
| 3. Semantic integration | Consolidation around XSH. |
| 4. Self-evolving system | Laputa self-hosting is the first approved step. |
| 5. Language sovereignty | XSH native compilation is under way. |
| 6. Kernel sovereignty | Nothing is approved. |

## Sequence

| ID | Campaign | Owned files | Prerequisites | Acceptance command or evidence |
| --- | --- | --- | --- | --- |
| FND1 | Shared foundations | `crates/` | none | `make test` |
| FND2 | Shared foundations | `crates/` | FND1 | Two consumers build from the shared crate |
| FND3 | Shared foundations | `crates/` | FND2 | The duplicate implementations are deleted |
| SH1 | Self-hosting | laputa | FND1; an installed image | An installed system builds its successor |
| SH2 | Self-hosting | laputa | SH1 | The successor boots and rolls back |
| PIN1 | Release pins | `fleet/` | none | `make repomod-lint`; forge → Moonbase |
