# The lint recipes as they stood before the Makefile delegated to the Buildlib task entry. They are
# the differential oracle for tests/tasks/parity.xsh and the rollback text: restore these rules to the
# Makefile to leave the task graph. Remove this file when the parity gate retires.
.PHONY: lint ts-lint repomod-lint clippy

lint: clippy repomod-lint ts-lint

ts-lint:
	pnpm --dir crates/stuff-worker install --frozen-lockfile
	pnpm --dir crates/stuff-worker run lint

repomod-lint:
	@sh fleet/xsht check xsh/
	@sh fleet/xsht lint xsh/

clippy:
	cargo clippy --locked --all-targets -- -D warnings
