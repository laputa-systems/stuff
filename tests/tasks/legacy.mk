# The lint recipes as they stood before the Makefile delegated to the Buildlib task entry, plus the
# steps added since. They are
# the differential oracle for tests/tasks/parity.xsh and the rollback text: restore these rules to the
# Makefile to leave the task graph. Remove this file when the parity gate retires.
.PHONY: lint ts-lint repomod-lint rust-check todo-check

lint: rust-check repomod-lint todo-check ts-lint

todo-check:
	@sh fleet/fleet todo check

ts-lint:
	pnpm --dir crates/stuff-worker install --frozen-lockfile
	pnpm --dir crates/stuff-worker run lint

repomod-lint:
	@sh fleet/xsht check xsh/
	@sh fleet/xsht lint xsh/

rust-check:
	env CARGO_BUILD_WARNINGS=deny cargo check --locked --all-targets
