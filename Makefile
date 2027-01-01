.PHONY: sync help ci-report ci-report-build preview dev worker-dev-test release lint ts-lint repomod-test repomod-lint deps bench bench-cli bench-list bench-check deploy stuff-release install republish-mycrates republish-mynpm republish-mypypi republish-mirror republish-oci search-bundle catalog-css ts-assets test-search build test test-ci test-mycrates test-helpers test-native-deploy test-darwin-cargo test-cargo-trust test-stuff test-stuff-parity test-stuff-e2e rust-check smoke smoke-deployed pipecheck require-iac worker-build worker-bundle worker-check worker-deploy worker-test worker-orange-package-test worker-orange-test gc serve stuff test-publish-lock test-r2 test-r2-live test-r2-gc-blobs test-oci-conformance-fixture test-oci-conformance test-oci-conformance-push test-oci-pull test-oci-push test-oci-publish build-oci-publish-linux test-oci-publish-linux oci-bench test-r2-multipart fleet-ingest test-mypypi-native build-mypypi-linux-native test-mypypi-linux-native test-smoke-linux pipecheck-linux

help: ## Show this help
	@awk -F':.* ## ' '/^[a-z0-9-]+:.* ## / {printf "  make %-28s %s\n", $$1, $$2}' $(MAKEFILE_LIST) | sort

dev: ## Run the local registry fixture with Rust rebuilds
	pnpm --dir crates/stuff-worker install --frozen-lockfile
	pnpm --dir crates/stuff-worker/orange install --frozen-lockfile --ignore-scripts
	pnpm --dir crates/stuff-worker run dev

worker-dev-test: ## Prove Rust rebuilds, last-good serving and dev shutdown
	node --test crates/stuff-worker/test/dev-orange.test.mjs

build: ## Build the full workspace
	cargo build --workspace

# `FREIGHT=DIR/freight` runs the Rust tests with a checkout of Freight, as CI does on Linux. Cargo
# stays for macOS, where Freight cannot run tests yet.
ifdef FREIGHT
RUST_TEST = CARGO_INCREMENTAL=0 $(FREIGHT) test --workspace --no-fail-fast \
	--memory-mib 8192 --job-memory-mib 2048 $(if $(RUSTC_WRAPPER),--wrapper $(RUSTC_WRAPPER))
RUST_TEST_BUILD = $(RUST_TEST) --no-run
else
RUST_TEST = cargo test --locked --workspace
RUST_TEST_BUILD = cargo build --locked --workspace --tests
endif

test: test-mycrates test-helpers test-native-deploy repomod-test ## Run the full workspace test suite ([FREIGHT=DIR/freight])
	$(RUST_TEST)
ifdef FREIGHT
	$(RUST_TEST) --doc
endif

.PHONY: build-tests
build-tests: ## Build the Rust tests, so that make test needs no network for them ([FREIGHT=DIR/freight])
	$(RUST_TEST_BUILD)

test-ci: ## Run make test without a network, as CI does (run make build-tests first)
	sh deploy/offline.sh $(MAKE) test

# The lint closure is the task graph in fleet/tasks.xsh, run by the pinned Buildlib task entry. These
# rules only delegate, so they take no prerequisites: Make never schedules a step the runner also
# schedules. A numeric -jN reaches the runner's own scheduler.
BUILDLIB_TASK = sh fleet/buildlib-tasks fleet/tasks.xsh run
BUILDLIB_TASK_JOBS = $(patsubst -j%, --jobs %,$(filter-out -j,$(filter -j%,$(MAKEFLAGS))))

lint: ## Lint the Rust workspace, repomod, and the TypeScript projects
	@$(BUILDLIB_TASK) $@$(BUILDLIB_TASK_JOBS)

ts-lint: ## Lint and type-check the Worker TypeScript
	@$(BUILDLIB_TASK) $@$(BUILDLIB_TASK_JOBS)

repomod-test: ## Run the repomod tests
	@mkdir -p .work/tmp
	@XSH_PREPARED_CACHE="$${XSH_PREPARED_CACHE:-$$PWD/.work/tmp/xsh-prepared}" sh fleet/xsht test xsh/

.PHONY: repomod-mutants
repomod-mutants: ## Run the native decision controls against the committed tree
	@mkdir -p .work/tmp
	@PATH="$$PWD/fleet:$$PATH" TMPDIR="$$PWD/.work/tmp" sh fleet/xsh xsh/ci/mutations_cli.xsh --shard "$${REPOMOD_MUTATION_SHARD:-all}"

repomod-lint: ## Lint and type-check repomod
	@$(BUILDLIB_TASK) $@$(BUILDLIB_TASK_JOBS)

sync: ## Sync the fleet checkouts
	@sh fleet/repomod sync

PORT ?= 8765
RUNS ?= 3

DEPS_SNAPSHOTS := fleet/dependencies/v1 fleet/loc/v1 fleet/languages/v1

.PHONY: deps-rust
deps-rust: ## Inspect Cargo package retirement candidates at the dependency and LOC pins
	@sh fleet/xsh xsh/fleet/crate_census.xsh

deps: ## Sync, snapshot, and serve the fleet dashboard ([PORT=8765] [PRIVATE=1])
	@sh fleet/repomod sync || { [ $$? -eq 1 ] && echo "make deps: some checkouts did not sync; their pages show the last fetched commit" >&2; }
	@sh fleet/repomod deps snapshot
	@sh fleet/repomod loc snapshot
	@sh fleet/repomod languages snapshot
	@git add -A -- $(DEPS_SNAPSHOTS)
	@if ! git diff --cached --quiet -- $(DEPS_SNAPSHOTS); then \
		git commit -m "chore(deps): snapshot fleet dependencies, line counts and languages" \
			-m "The dashboard renders this tracked inventory; refresh it so the pages reflect the synced checkouts." \
			-- $(DEPS_SNAPSHOTS); \
	fi
	@sh fleet/repomod deps render --status $(if $(filter 1,$(PRIVATE)),--include-private)
	@exec srv -p $(PORT) .work/dependencies/dashboard

DAYS ?= 7

ci-report-build: ## Backfill fleet CI timings and build the offline report ([DAYS=7])
	@sh fleet/repomod ci refresh --days $(DAYS) --html

ci-report: ci-report-build ## Build and serve the fleet CI timing report ([DAYS=7] [PORT=8765])
	@exec srv -p $(PORT) .work/ci-report

preview: ## Render the fleet dashboard from its canonical preview dataset and serve it ([PORT=8765])
	@TMPDIR="$$PWD/.work/tmp" sh fleet/xsh xsh/repomod/preview.xsh
	@exec srv -p $(PORT) .work/preview/dashboard

preview-check: ## Check the preview's layout in a real browser at 390 and 1440 px
	@sh tools/dashboard-layout-check.sh

bench: ## Measure live dashboard phases, or run a tier ([TIER=edit|change|scenario|full])
ifeq ($(origin TIER), undefined)
	@sh fleet/xsh xsh/ci/deps_perf_cli.xsh phases --mode both --runs $(RUNS)
else
	@TIER="$(TIER)" WORKLOAD="$(WORKLOAD)" ALLOW_FULL="$(ALLOW_FULL)" sh fleet/xsh xsh/ci/suite_cli.xsh run
endif

bench-list: ## List isolated benchmark workloads
	@sh fleet/xsh xsh/ci/suite_cli.xsh list

bench-check: ## Select and preflight isolated benchmarks without running them
	@TIER="$(if $(TIER),$(TIER),edit)" WORKLOAD="$(WORKLOAD)" ALLOW_FULL="$(ALLOW_FULL)" sh fleet/xsh xsh/ci/suite_cli.xsh check

bench-cli: ## Measure the real deps render command, cold and warm ([RUNS=3])
	@sh fleet/xsh xsh/ci/deps_perf_cli.xsh workflow --mode both --runs $(RUNS)

test-mycrates: ## Run the mycrates Python tests (needs cargo for the publish proof)
	cd crates/mycrates && uv run --group dev --project ../.. pytest tests

test-helpers: ## Run the edge identity, Cargo packaging (needs clang on Linux) and workflow script tests
	uv run --group dev pytest deploy/native/edge/identity docker
	cd .github/workflows/scripts && sh ../../../fleet/xsht test
	@mkdir -p .work/tmp
	case "$$(uname -s)" in Linux) TMPDIR="$$PWD/.work/tmp" sh docker/musl/test-package-cargo-component.sh ;; esac

test-native-deploy: ## Prove a Worker release activates, and rolls back when it fails or is interrupted, and that deploy/offline.sh denies the network (needs bubblewrap on Linux)
	node --test deploy/offline.test.mjs deploy/native/activate-worker.test.mjs

test-darwin-cargo: ## Qualify the Darwin Cargo packager on arm64 macOS (needs STUFF_DARWIN_ORIGINAL, STUFF_DARWIN_PROVIDERS, STUFF_DARWIN_CARGO_CANDIDATE, STUFF_CMAKE_SOURCE)
	@: "$${STUFF_DARWIN_ORIGINAL:?}" "$${STUFF_DARWIN_PROVIDERS:?}" "$${STUFF_DARWIN_CARGO_CANDIDATE:?}" "$${STUFF_CMAKE_SOURCE:?}"
	STUFF_DARWIN_NATIVE_FIXTURES=1 uv run --group dev pytest docker/darwin

test-cargo-trust: ## Check a rebuilt Cargo's TLS and SSH trust before packaging it (CARGO_BINARY=path; needs git, sshd)
	python3 docker/musl/test-cargo-trust.py "$(or $(CARGO_BINARY),$(error set CARGO_BINARY to the rebuilt Cargo))" docker/musl/tls-fixtures

test-stuff: ## Run the stuff crate tests
	cargo test -p stuff

test-stuff-parity: ## Run the stuff crate parity suite against the shared fake S3
	cargo test -p stuff

rust-check: ## Check the Rust workspace (denies warnings)
	@$(BUILDLIB_TASK) $@$(BUILDLIB_TASK_JOBS)

smoke: ## Drive the registry binaries with real npm/uv toolchains (needs Node 26, pinned npm, uv + CPython 3.15, repair tooling, network)
	deploy/ecosystem-smoke.sh

test-stuff-e2e: ## End-to-end publish, pull, serve, and real npm/uv install against fake S3
	deploy/test-stuff-e2e.sh

smoke-deployed: ## Read-only live check of the deployed registries (needs built stuff binary, network)
	cargo build -p stuff
	deploy/deployed-smoke.sh

test-mypypi-native: ## Build, repair, validate, publish, and install a native C/C++ sdist (needs repair tooling)
	deploy/test-mypypi-native.sh

build-mypypi-linux-native: ## Build what test-mypypi-linux-native runs, inside the musl Linux image (needs network)
	deploy/test-linux.sh sh -c 'cargo build --locked -p mypypi && cargo test --locked --no-run -p mypypi --lib'

test-mypypi-linux-native: ## Run the native wheel conformance inside the musl Linux image without a network (after build-mypypi-linux-native)
	deploy/test-linux-offline.sh deploy/test-mypypi-native.sh

test-smoke-linux: ## Run the ecosystem smoke inside the musl Linux image (needs Docker, network)
	deploy/test-linux.sh deploy/ecosystem-smoke.sh

pipecheck: ## Prove one registry's publication never touches another's output
	deploy/check-pipeline-independence.sh

pipecheck-linux: ## Run pipecheck inside the musl Linux image
	deploy/test-linux.sh deploy/check-pipeline-independence.sh

WORKER_DIR ?= crates/stuff-worker
SEARCH_DIR ?= crates/stuff-catalog

search-bundle: ## Rebuild the inline search script from web/ (needs pnpm install --frozen-lockfile in crates/stuff-worker)
	cd $(WORKER_DIR) && node_modules/.bin/vite build --config vite.search.config.ts

UI_DASHBOARD_DIST := $(WORKER_DIR)/node_modules/@laputa-systems/ui-dashboard/dist
CATALOG_CSS := $(SEARCH_DIR)/assets/ui-dashboard

catalog-css: ## Copy the pinned ui-dashboard stylesheets into stuff-catalog; fail if the committed copies are stale
	cd $(WORKER_DIR) && pnpm install --frozen-lockfile
	mkdir -p $(CATALOG_CSS)
	cp $(UI_DASHBOARD_DIST)/tokens.css $(UI_DASHBOARD_DIST)/styles.css $(UI_DASHBOARD_DIST)/styles/layout.css $(UI_DASHBOARD_DIST)/styles/data.css $(CATALOG_CSS)/
	@git diff --exit-code -- $(CATALOG_CSS)

ts-assets: ## Rebuild the committed .js artifacts from the TypeScript browser asset sources
	@$(BUILDLIB_TASK) $@$(BUILDLIB_TASK_JOBS)

test-search: ## Run the package search tests
	node --test $(SEARCH_DIR)/web/search.test.ts

worker-build: ## Compile the worker wasm glue into crates/stuff-worker/build
	cd $(WORKER_DIR) && pnpm run build:wasm

worker-check: test-native-deploy ## Build and test the native registry worker
	cd $(WORKER_DIR) && sh ../../fleet/xsh scripts/build-native.xsh --test

worker-bundle: ## Build the registry modules for runtime checks and deployment
	cd $(WORKER_DIR) && pnpm run build

worker-test: worker-bundle ## Exercise the worker bundle under the workerd runtime
	cd $(WORKER_DIR) && pnpm run test:runtime

worker-orange-package-test: worker-bundle ## Verify relocated runtime staging paths
	cd $(WORKER_DIR) && node --test test/orange-packaging.test.mjs

worker-orange-test: ## Run the built registry Worker under the pinned local runtime with seeded storage
	pnpm --dir crates/stuff-worker install --frozen-lockfile
	cd crates/stuff-worker/orange && pnpm install --frozen-lockfile
	pnpm --dir crates/stuff-worker run build
	cd crates/stuff-worker && node --test --test-concurrency=1 test/orange.test.mjs test/coordinator-orange.test.mjs test/gateway-orange.test.mjs test/gc-orange.test.mjs test/oci-coordinator-orange.test.mjs test/coordinator-handoff-orange.test.mjs test/native-handoff.test.mjs test/application-producer.test.mjs


require-iac: ## Fail unless iac describes the stuff scope
	@set -eu; iac_scope=stuff; iac_host=; \
	iac_scope=$${iac_scope:-}; \
	iac_host=$${iac_host:-}; \
	[ -n "$$iac_scope" ] || { printf 'iac: no scope selected\n' >&2; exit 1; }; \
	if [ -n "$${IAC_ROOT:-}" ]; then iac=$$IAC_ROOT/bin/iac; else iac=$$(command -v iac) || iac=; fi; \
	[ -n "$$iac" ] && [ -x "$$iac" ] || { printf 'iac: set IAC_ROOT to a checkout with bin/iac, or put iac on PATH\n' >&2; exit 1; }; \
	inventory=$$("$$iac" inventory --json) || { printf 'iac: cannot read the inventory\n' >&2; exit 1; }; \
	printf '%s\n' "$$inventory" | jaq -e '.schema == 1' >/dev/null || { printf 'iac: the inventory schema is not 1\n' >&2; exit 1; }; \
	if [ -n "$$iac_host" ]; then printf '%s\n' "$$inventory" | jaq -e --arg scope "$$iac_scope" --arg host "$$iac_host" ".schema == 1 and any(.scopes[]; .id == \$$scope and any(.hosts[]; . == \$$host)) and any(.hosts[]; .id == \$$host)" >/dev/null || { printf 'iac: the inventory does not describe host %s in scope %s\n' "$$iac_host" "$$iac_scope" >&2; exit 1; }; fi; \
	if [ -z "$$iac_host" ]; then printf '%s\n' "$$inventory" | jaq -e --arg scope "$$iac_scope" ".schema == 1 and any(.scopes[]; .id == \$$scope)" >/dev/null || { printf 'iac: the inventory does not describe scope %s\n' "$$iac_scope" >&2; exit 1; }; fi

worker-deploy: require-iac worker-check ## Deploy the committed native registry release
	sh deploy/native/deploy-worker.sh

STUFF ?= $(or $(CARGO_TARGET_DIR),target)/release/stuff

HOST = $(shell rustc -vV | sed -n 's/^host: //p')
TARGET ?= $(subst -unknown-linux-gnu,-unknown-linux-musl,$(HOST))
MUSL_RELEASE_TARGET = $(findstring -linux-musl,$(TARGET))

# The revision `stuff --version` reports. A container that cannot read the checkout's Git data passes it in.
STUFF_REVISION ?= $(shell git describe --always --dirty --abbrev=12 --exclude='*' 2>/dev/null)

release: ## Build the stuff CLI for TARGET with the dist profile; run Linux musl builds inside the docker/musl image
	STUFF_REVISION="$(STUFF_REVISION)" MUSL_TARGET="$(TARGET)" MUSL_BUILD_MODE=release-static $(if $(MUSL_RELEASE_TARGET),musl-cargo,cargo) \
	  build --locked --profile dist -p stuff --target $(TARGET) \
	  $(if $(MUSL_RELEASE_TARGET),-Z build-std=std -Z build-std-features=)

stuff-release: ## Build the release stuff CLI once
	STUFF_REVISION="$(STUFF_REVISION)" cargo build -q --release -p stuff

PREFIX ?= $(HOME)/.local

install: stuff-release ## Install the release stuff CLI to $(PREFIX)/bin ([PREFIX=~/.local])
	install -d "$(PREFIX)/bin"
	install -m 755 "$(or $(CARGO_TARGET_DIR),target)/release/stuff" "$(PREFIX)/bin/stuff"
	"$(PREFIX)/bin/stuff" lock-path --registry cargo >/dev/null

deploy: worker-deploy ## Test and deploy the committed native registry release

republish-mycrates: stuff-release ## Republish the mycrates site from state
	$(STUFF) republish cargo

republish-mynpm: stuff-release ## Republish the mynpm site from state
	$(STUFF) republish npm

republish-mypypi: stuff-release ## Republish the mypypi site from state
	$(STUFF) republish pypi

republish-oci: stuff-release ## Republish the OCI site from state
	$(STUFF) republish oci

republish-mirror: stuff-release ## Republish the static artifact mirror from its manifest
	$(STUFF) republish mirror

SITE_DIR ?= .work/site

GC_BUCKETS ?= stuff-mycrates stuff-mynpm stuff-mypypi
GC_KEEP_PREVIOUS ?= 1
GC_KEEP_NEWER ?= all
GC_DRY_RUN ?=
GC_JOBS ?=

gc: ## Reclaim R2 storage from old generations and unreferenced shared objects, reporting before/after (GC_BUCKETS= GC_KEEP_PREVIOUS= GC_KEEP_NEWER= GC_DRY_RUN=1 GC_JOBS=)
	@test -n "$(GC_BUCKETS)" || (echo "usage: make gc GC_BUCKETS=<bucket...>"; exit 1)
	python3 deploy/r2-gc.py $(GC_BUCKETS) --keep-previous $(GC_KEEP_PREVIOUS) --keep-newer $(GC_KEEP_NEWER) $(if $(filter-out 0,$(GC_DRY_RUN)),--dry-run,) $(if $(GC_JOBS),--jobs $(GC_JOBS),)

SERVE_PORT ?= 8000

serve: ## Serve a published site dir locally (SITE_DIR= [SERVE_PORT=])
	cargo run -q -p stuff-server -- --bind 127.0.0.1:$(SERVE_PORT) --route /=$(SITE_DIR)

STUFF_SITE := .work/site-stuff
STUFF_PORT ?= 8080

stuff: ## Render the unified registry page from the live catalogs and serve it locally
	@mkdir -p $(STUFF_SITE)
	cargo run -q -p stuff -- render --output $(STUFF_SITE)/index.html
	cargo run -q -p stuff -- render --output $(STUFF_SITE)/llms.txt
	@exec srv -p $(STUFF_PORT) $(STUFF_SITE)

test-publish-lock: ## Check the cross-repo publish lock serializes writers ([WAITERS=4])
	@mkdir -p .work/tmp
	TMPDIR="$${TMPDIR:-.work/tmp}" deploy/test-publish-lock.sh $(or $(WAITERS),4)

test-r2: ## Check S3 uploads, multipart SigV4, pull, gc, and pagination without network access
	@mkdir -p .work/tmp
	cargo build -q -p stuff
	TMPDIR="$${TMPDIR:-.work/tmp}" deploy/test-r2-pull.sh
	python3 deploy/test-r2-common.py
	python3 deploy/test-r2-pull.py
	deploy/test-prune-generations.sh
	python3 deploy/test-r2-pull-listing.py
	python3 deploy/test-r2-gc.py
	python3 deploy/test-publication-gc.py
	python3 deploy/test-r2-multipart.py
	python3 deploy/test-r2-put.py
	python3 deploy/test-r2-gc-blobs.py

test-oci-publish: ## Check stuff OCI publication, blob GC, rollback, and adoption against a fake S3 endpoint
	deploy/test-oci-publish.sh

build-oci-publish-linux: ## Build what test-oci-publish-linux runs, inside the musl Linux image (needs network)
	deploy/test-linux.sh cargo build --locked -p stuff -p myoci

test-oci-publish-linux: ## Run test-oci-publish inside the musl Linux image without a network (after build-oci-publish-linux)
	deploy/test-linux-offline.sh deploy/test-oci-publish.sh

test-store-copy: ## Check the resumable bucket copy and verification against two fake S3 endpoints
	@mkdir -p .work/tmp
	TMPDIR="$${TMPDIR:-$(CURDIR)/.work/tmp}" sh deploy/test-store-copy.sh

test-r2-gc-blobs: ## Check OCI blob GC against a fake S3 endpoint
	cargo build -q -p stuff
	python3 deploy/test-r2-gc-blobs.py

test-r2-live: ## Opt-in live R2 multipart acceptance (R2_ACCEPTANCE_BUCKET=... and R2_S3_*)
	python3 deploy/test-r2-multipart-live.py

test-oci-conformance-fixture: ## Prove the pinned OCI conformance harness against the checked-in fixture
	deploy/oci-conformance.sh --fixture-layout tests/fixtures/oci/layout

OCI_CONFORMANCE_WORK ?= .work/oci-conformance
test-oci-conformance: ## Run the pinned read conformance suite against myoci serve
	rm -rf $(OCI_CONFORMANCE_WORK)
	cargo run -q -p myoci -- init --state-dir $(OCI_CONFORMANCE_WORK)/state
	cargo run -q -p myoci -- import --state-dir $(OCI_CONFORMANCE_WORK)/state --layout tests/fixtures/oci/layout --repository example/app
	cargo run -q -p myoci -- publish --state-dir $(OCI_CONFORMANCE_WORK)/state --site-dir $(OCI_CONFORMANCE_WORK)/site
	deploy/oci-conformance.sh --myoci-state $(OCI_CONFORMANCE_WORK)/state --myoci-site $(OCI_CONFORMANCE_WORK)/site

test-oci-conformance-push: ## Run the pinned push conformance suite against myoci serve and the writer
	deploy/test-oci-conformance-push.sh

oci-bench: ## Benchmark the local OCI fixture and rewrite docs/oci-benchmarks.md ([RUNS=5])
	deploy/oci-bench.sh --runs $(or $(RUNS),5)

test-oci-pull: ## Serve the fixture locally and pull it with curl, Docker, and ORAS
	deploy/test-oci-pull.sh

test-oci-push: ## Push a two-platform image through the front and writer
	deploy/test-oci-push.sh

test-r2-multipart: ## Send a 1 GiB blob through the writer's R2 sink (live S3 credentials)
	deploy/test-r2-multipart.sh

FLEET_OUT ?= .work/fleet

fleet-ingest: ## Ingest fleet lists into local per-registry sites, no R2 (FLEET_OUT= CARGO_LIST= NPM_LIST= PYPI_LIST=)
	deploy/fleet-ingest.sh $(FLEET_OUT) $(if $(CARGO_LIST),--cargo $(CARGO_LIST)) $(if $(NPM_LIST),--npm $(NPM_LIST)) $(if $(PYPI_LIST),--pypi $(PYPI_LIST))

.PHONY: clean
clean:
	@for parent in ./crates ./crates/stuff-worker; do \
	  if test -L "$$parent"; then printf '%s\n' "make clean: $$parent must be a local directory" >&2; exit 1; fi; \
	done
	@for artifact in ./target ./crates/stuff-worker/build ./.pytest_cache ./.ruff_cache; do \
	  if test -L "$$artifact" || { test -e "$$artifact" && ! test -d "$$artifact"; }; then \
	    printf '%s\n' "make clean: $$artifact must be a local build directory" >&2; exit 1; \
	  fi; \
	done
	rm -rf -- ./target ./crates/stuff-worker/build ./.pytest_cache ./.ruff_cache
