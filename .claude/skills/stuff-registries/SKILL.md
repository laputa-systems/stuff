---
name: stuff-registries
description: Work on Stuff registry or artifact-mirror publication, rollback, or verification.
---

# Stuff registries

Use the installed `stuff` CLI only when this project declares it as its
publisher. Check `stuff publish --help` and this repository's
[publishing procedure](../../../docs/PUBLISHING.md) for live flags, authority,
inputs and expected receipts. Use a project's existing wrapper when it owns
publication; do not substitute a direct invocation for its gates.

Read-only diagnosis and dry-run do not grant authority to publish, republish,
rollback or pass credentials. Verify the intended registry, package set,
generation and required approvals before an authorized write. Verify the
published generation and an expected artifact afterward, and report what is
still unverified. Never print publishing credentials.
