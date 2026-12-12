from __future__ import annotations

import json
import re
import shutil
from pathlib import Path

import pytest

from repomod import alpine_repository
from repomod.fix import _write_plan
from repomod.rules import musl_toolchain as musl
from repomod.types import Finding, RepoId, Repository

FIXTURES = Path(__file__).parent / "fixtures" / "musl_toolchain"
STABLE_INDEX = "sha256:294b683cb724975bec92580e1e685676bd4b50bda910ddb8c51d4cabeaec77e6"
STABLE_AMD64 = "sha256:d56c381f961d307a21b3ca004cf1e3910f106644aefb1f43e654c8a56c4fd395"
STABLE_ARM64 = "sha256:260479a1cfaf304c4c20da7f8405d3ce313513dcd534bb743257bdd2fe0f3e2d"
CANONICAL_DIGEST = "sha256:" + "9" * 64


def approved_lock(image: bool = False) -> musl.MuslToolchain:
    source = (FIXTURES / "lock.toml").read_text(encoding="utf-8")
    if image:
        source += f'\n[image]\nreference = "ghcr.io/acme/musl-toolchain"\ndigest = "{CANONICAL_DIGEST}"\n'
    return musl._parse_musl_toolchain(source)


def install_lock(monkeypatch: pytest.MonkeyPatch, lock: musl.MuslToolchain) -> None:
    def load(path: Path | None = None) -> musl.MuslToolchain:
        return lock

    monkeypatch.setattr(musl, "load_musl_toolchain", load)


def repository(tags: tuple[str, ...] = ("tool",), name: str = "acme/demo") -> Repository:
    return Repository(RepoId.parse(name), tags)


def approved_repo(tmp_path: Path) -> Path:
    root = tmp_path / "repo"
    shutil.copytree(FIXTURES / "approved", root)
    return root


def bare_repo(tmp_path: Path, dockerfile: str, *, scoped: bool = True) -> Path:
    root = tmp_path / "repo"
    root.mkdir()
    source = f"# musl builder\n{dockerfile}" if scoped else dockerfile
    (root / "Dockerfile").write_text(source, encoding="utf-8")
    return root


def check(
    monkeypatch: pytest.MonkeyPatch, root: Path, tags: tuple[str, ...] = ("tool",), image: bool = False
) -> list[Finding]:
    install_lock(monkeypatch, approved_lock(image))
    return musl._linux_musl_toolchain_findings(root, repository(tags))


def messages(findings: list[Finding]) -> list[str]:
    return [finding.message for finding in findings]


def test_approved_builder_passes(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    assert check(monkeypatch, approved_repo(tmp_path)) == []


def test_floating_base_is_reported(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    root = bare_repo(tmp_path, "FROM alpine:3.24.2\n")

    findings = check(monkeypatch, root)

    assert any("approved stable" in message for message in messages(findings))
    assert findings[0].fixable is True


@pytest.mark.parametrize(
    "base",
    [
        "FROM alpine:edge",
        "ARG BASE=docker.io/library/alpine:edge\nFROM ${BASE}",
    ],
)
def test_edge_base_is_reported_and_left_for_review(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, base: str
) -> None:
    root = bare_repo(tmp_path, f"{base}\nRUN apk add --no-cache bash=5.3.9-r1\n", scoped=False)

    findings = check(monkeypatch, root)

    assert any("Alpine edge is not approved" in message for message in messages(findings))
    assert not any(finding.fixable for finding in findings)
    assert musl._linux_musl_toolchain_fix(root, repository()) == {}


def test_non_alpine_builder_can_mention_edge_without_using_it(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    root = bare_repo(tmp_path, "FROM debian\nRUN echo alpine:edge\n", scoped=False)

    assert check(monkeypatch, root) == []


@pytest.mark.parametrize(
    ("body", "location"),
    [
        ("container: alpine:edge", "jobs.build.container"),
        ('container: {image: "docker.io/library/alpine:edge"}', "jobs.build.container"),
        ("services: {fixture: {image: alpine:edge}}", "jobs.build.services.fixture"),
        ("steps: [{uses: 'docker://alpine:edge'}]", "jobs.build.steps[0].uses"),
        ('container: "alpine:\\x65dge"', "jobs.build.container"),
    ],
)
def test_workflow_edge_images_are_reported_without_a_dockerfile(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, body: str, location: str
) -> None:
    workflow = tmp_path / ".github" / "workflows" / "ci.yml"
    workflow.parent.mkdir(parents=True)
    workflow.write_text(f"jobs:\n  build:\n    runs-on: ubuntu-26.04\n    {body}\n", encoding="utf-8")

    findings = check(monkeypatch, tmp_path)

    assert messages(findings) == [f"Alpine edge is not approved in {location}"]
    assert findings[0].file == ".github/workflows/ci.yml"
    assert not findings[0].fixable
    assert musl._linux_musl_toolchain_fix(tmp_path, repository()) == {}


def test_workflow_stable_images_and_inert_edge_mentions_are_allowed(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch,
) -> None:
    workflow = tmp_path / ".github" / "workflows" / "ci.yml"
    workflow.parent.mkdir(parents=True)
    workflow.write_text(
        f"jobs:\n  build:\n    container: alpine:3.24.2@{STABLE_INDEX}\n"
        "    services: {fixture: {image: another:edge}}\n"
        "    steps:\n      - run: echo alpine:edge\n",
        encoding="utf-8",
    )
    assert check(monkeypatch, tmp_path) == []


@pytest.mark.parametrize("option", ["--repository {}", "--repository={}", "-X {}", "-X{}"])
def test_apk_repository_override_is_reported(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, option: str
) -> None:
    url = "https://dl-cdn.alpinelinux.org/alpine/edge/main"
    root = bare_repo(
        tmp_path,
        f"FROM alpine@{STABLE_INDEX}\nRUN apk add {option.format(url)} bash=5.3.9-r1\n",
        scoped=False,
    )

    assert messages(check(monkeypatch, root)) == [f"apk add uses a non-approved repository: {url}"]


def test_the_stuff_alpine_repository_is_approved(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    main, community = alpine_repository.current().repository_urls
    root = bare_repo(
        tmp_path,
        f"FROM alpine@{STABLE_INDEX}\nRUN apk add --repository={main} -X {community} bash=5.3.9-r1\n",
    )
    assert check(monkeypatch, root) == []

    (root / "Dockerfile").write_text(
        f"# musl builder\nFROM alpine@{STABLE_INDEX}\nRUN apk add --repository={main}x bash=5.3.9-r1\n",
        encoding="utf-8",
    )
    assert messages(check(monkeypatch, root)) == [f"apk add uses a non-approved repository: {main}x"]


@pytest.mark.parametrize("redirect", [" > /etc/apk/repositories", " >>/etc/apk/repositories", ">/etc/apk/repositories"])
def test_edge_repository_redirect_is_reported(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, redirect: str
) -> None:
    root = bare_repo(
        tmp_path,
        f"FROM alpine@{STABLE_INDEX}\n"
        "ARG REPOSITORY=https://dl-cdn.alpinelinux.org/alpine/edge/community\n"
        f"RUN echo \"$REPOSITORY\"{redirect}\n",
        scoped=False,
    )

    findings = check(monkeypatch, root)

    assert messages(findings) == ["Alpine edge is not approved in /etc/apk/repositories"]
    assert findings[0].line == 3
    assert not findings[0].fixable


def test_edge_repository_mention_does_not_count_as_a_redirect(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    root = bare_repo(
        tmp_path,
        f"FROM alpine@{STABLE_INDEX}\n"
        "ARG REPOSITORY=https://dl-cdn.alpinelinux.org/alpine/edge/community\n"
        "RUN cat /etc/apk/repositories && echo 'https://dl-cdn.alpinelinux.org/alpine/edge/main'\n"
        "RUN echo 'https://dl-cdn.alpinelinux.org/alpine/edge/main' '>' /etc/apk/repositories\n"
        "RUN echo '$REPOSITORY' > /etc/apk/repositories\n",
        scoped=False,
    )

    assert check(monkeypatch, root) == []


def test_missing_digest_is_reported(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    root = bare_repo(tmp_path, "FROM alpine:3.24.2\n")

    findings = check(monkeypatch, root)

    assert any("approved stable digest" in message for message in messages(findings))


def test_unversioned_package_is_reported(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    root = bare_repo(
        tmp_path,
        f"FROM alpine:3.24.2@{STABLE_INDEX}\nRUN apk add --no-cache bash\n",
    )

    findings = check(monkeypatch, root)

    assert messages(findings) == ["package bash must be pinned as bash=5.3.9-r1"]
    assert findings[0].fixable is True


def test_apk_option_values_are_not_packages(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    root = bare_repo(
        tmp_path,
        f"FROM alpine:3.24.2@{STABLE_INDEX}\n"
        "RUN apk add --no-cache --repositories-file /dev/null --keys-dir /etc/apk/keys "
        "--cache-dir /var/cache/apk --root / --arch x86_64 -p / bash\n",
    )

    findings = check(monkeypatch, root)

    assert messages(findings) == ["package bash must be pinned as bash=5.3.9-r1"]


def test_stale_package_is_reported(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    root = bare_repo(
        tmp_path,
        f"FROM alpine:3.24.2@{STABLE_INDEX}\nRUN apk add --no-cache musl-dev=1.2.6-r2\n",
    )

    findings = check(monkeypatch, root)

    assert messages(findings) == ["package musl-dev=1.2.6-r2 is stale; use musl-dev=1.2.6-r3"]


def test_unapproved_package_is_manual(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    source = (
        f"FROM alpine:3.24.2@{STABLE_INDEX}\n"
        "RUN apk add --no-cache bash clang\n"
    )
    root = bare_repo(tmp_path, source)

    findings = check(monkeypatch, root)

    assert any("clang is not in musl-toolchain.toml" in message for message in messages(findings))
    assert not any(finding.fixable for finding in findings)


def test_glibc_final_stage_is_reported(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    root = bare_repo(
        tmp_path,
        "FROM ubuntu:24.04\n"
        "RUN apt-get update && apt-get install -y gcc\n"
        "RUN cargo build --release --target x86_64-unknown-linux-gnu\n",
    )

    findings = check(monkeypatch, root)

    assert any("Debian or Ubuntu" in message for message in messages(findings))
    assert any("apt-get" in message for message in messages(findings))
    assert any("unknown-linux-gnu" in message for message in messages(findings))


def test_out_of_scope_ubuntu_dockerfile_is_not_flagged(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    root = bare_repo(
        tmp_path,
        "FROM ubuntu:24.04\nRUN apt-get update && apt-get install -y curl\n",
        scoped=False,
    )

    assert check(monkeypatch, root) == []


@pytest.mark.parametrize("tag", ["fork", "macos"])
def test_skipped_repository_is_not_flagged(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch, tag: str
) -> None:
    root = approved_repo(tmp_path)
    (root / "Dockerfile").write_text("FROM alpine:edge\n", encoding="utf-8")

    assert check(monkeypatch, root, (tag,)) == []


def test_ci_only_rust_builder_passes_with_base_and_packages(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    root = bare_repo(
        tmp_path,
        f"FROM alpine:3.24.2@{STABLE_INDEX}\n"
        "RUN apk add --no-cache bash=5.3.9-r1 musl-dev=1.2.6-r3\n",
    )
    workflows = root / ".github" / "workflows"
    workflows.mkdir(parents=True)
    (workflows / "ci.yml").write_text(
        "name: ci\non: push\njobs:\n  test:\n    runs-on: ubuntu-latest\n"
        "    steps:\n      - run: cargo test --target x86_64-unknown-linux-musl\n",
        encoding="utf-8",
    )

    assert check(monkeypatch, root) == []


def test_canonical_image_stage_is_exempt_and_checked(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    root = bare_repo(
        tmp_path,
        f"FROM ghcr.io/acme/musl-toolchain@{CANONICAL_DIGEST}\nRUN apk add --no-cache unpinned\n",
    )

    assert check(monkeypatch, root, image=True) == []

    (root / "Dockerfile").write_text(
        f"FROM ghcr.io/acme/musl-toolchain@{STABLE_INDEX}\nRUN apk add --no-cache unpinned\n",
        encoding="utf-8",
    )
    findings = check(monkeypatch, root, image=True)

    assert messages(findings) == [f"canonical builder image must use the approved digest {CANONICAL_DIGEST}"]
    assert findings[0].fixable is True


@pytest.mark.parametrize(
    ("repo_id", "expected_paths"),
    [
        ("joshuarli/big-pile-of-zig", {"tests/peers/ssh/Dockerfile.openssh"}),
        ("joshuarli/play", {"docker/linux/Dockerfile"}),
        ("laputa-systems/smolith", {"benchmarks/twelve-dollar/linux/Dockerfile.box"}),
        ("laputa-systems/tinyland", {"Dockerfile.test", "tinyland/harness/wlcs/Dockerfile"}),
        ("laputa-systems/stuff", {"deploy/musl-linux.Dockerfile", "docker/musl/Dockerfile"}),
    ],
)
def test_rollout_fixes_all_stale_builder_pins(
    tmp_path: Path, repo_id: str, expected_paths: set[str]
) -> None:
    root = tmp_path / "repo"
    shutil.copytree(FIXTURES / "rollout" / RepoId.parse(repo_id).name, root)
    repo = repository(name=repo_id)
    (rule,) = musl.musl_toolchain_rules()
    assert rule.fix is not None
    image = musl.load_musl_toolchain().image
    assert image is not None

    assert {finding.file for finding in rule.check(root, repo) if finding.fixable} == expected_paths
    plan = rule.fix(root, repo)

    assert set(plan) == expected_paths
    for path, source in plan.items():
        original = (root / path).read_text(encoding="utf-8")
        assert source == re.sub(
            rf"{re.escape(image.reference)}@sha256:[0-9a-f]{{64}}",
            f"{image.reference}@{image.digest}",
            original,
        )
    assert set(_write_plan(root, plan, rule.allowed_paths)) == expected_paths
    assert rule.check(root, repo) == []
    assert rule.fix(root, repo) == {}


def test_rollout_reports_xshs_locked_dockerfile_for_owner_rebuild(tmp_path: Path) -> None:
    root = tmp_path / "repo"
    shutil.copytree(FIXTURES / "rollout" / "xsh", root)
    repo = repository(name="laputa-systems/xsh")
    (rule,) = musl.musl_toolchain_rules()
    assert rule.fix is not None
    lock = musl.load_musl_toolchain()
    assert musl._parse_musl_toolchain(musl.render_musl_toolchain(lock)) == lock

    (finding,) = rule.check(root, repo)

    assert finding.file == "Dockerfile.test"
    assert finding.severity == "error"
    assert "owner rebuild required" in finding.message
    assert "repin dev/images.lock" in finding.message
    assert not finding.fixable
    assert rule.fix(root, repo) == {}


def test_canonical_image_from_composed_argument_requires_manual_update(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    root = bare_repo(
        tmp_path,
        f"ARG DIGEST={STABLE_INDEX}\nFROM ghcr.io/acme/musl-toolchain@${{DIGEST}}\n",
    )

    (finding,) = check(monkeypatch, root, image=True)

    assert "canonical builder image" in finding.message
    assert not finding.fixable
    assert musl._linux_musl_toolchain_fix(root, repository()) == {}


def test_rollout_fixtures_are_outside_the_recursive_scan(tmp_path: Path) -> None:
    fixture_dir = tmp_path / "tests" / "repomod" / "fixtures"
    shutil.copytree(FIXTURES / "rollout", fixture_dir)
    (rule,) = musl.musl_toolchain_rules()
    assert rule.fix is not None

    assert rule.check(tmp_path, repository()) == []
    assert rule.fix(tmp_path, repository()) == {}


def test_workflow_builder_with_nonstandard_name_requires_manual_update(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    builder = tmp_path / "docker" / "Containerfile"
    builder.parent.mkdir()
    builder.write_text(f"FROM ghcr.io/acme/musl-toolchain@{STABLE_INDEX}\n", encoding="utf-8")
    workflow = tmp_path / ".github" / "workflows" / "ci.yml"
    workflow.parent.mkdir(parents=True)
    workflow.write_text(
        "jobs:\n  build:\n    steps:\n"
        "      - run: docker build -f docker/Containerfile --build-arg TARGET=x86_64-unknown-linux-musl .\n",
        encoding="utf-8",
    )

    (finding,) = check(monkeypatch, tmp_path, image=True)

    assert finding.file == "docker/Containerfile"
    assert "path requires a manual update" in finding.message
    assert not finding.fixable
    assert musl._linux_musl_toolchain_fix(tmp_path, repository()) == {}


def test_fleet_alpine_fix_preserves_the_repository_and_checks_packages(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    source = (FIXTURES / "lock.toml").read_text()
    repo = "oci.17166969.xyz/fleet/alpine"
    section = f'\n[alpine_image]\nreference = "{repo}"\ndigest = "{CANONICAL_DIGEST}"\n'
    lock = musl._parse_musl_toolchain(source + section)
    install_lock(monkeypatch, lock)
    root = bare_repo(tmp_path, f"FROM {repo}@{STABLE_INDEX} AS base\nFROM base\nRUN apk add --no-cache bash\n")
    fixed = musl._linux_musl_toolchain_fix(root, repository())
    assert f"FROM {repo}@{CANONICAL_DIGEST}" in fixed["Dockerfile"]
    assert "bash=5.3.9-r1" in fixed["Dockerfile"]


def test_unpublished_canonical_image_is_rejected(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    root = bare_repo(
        tmp_path,
        f"FROM ghcr.io/acme/musl-toolchain@{STABLE_INDEX}\n",
    )

    findings = check(monkeypatch, root)

    assert any("not an approved Alpine base" in message for message in messages(findings))


def test_host_musl_build_is_reported(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    root = approved_repo(tmp_path)
    workflows = root / ".github" / "workflows"
    source = (workflows / "release.yml").read_text(encoding="utf-8")
    source = source.replace("      - uses: docker/setup-buildx-action@v4\n", "")
    source = source.replace(
        "      - uses: docker/build-push-action@v7\n"
        "        with:\n"
        "          context: .\n"
        "          file: Dockerfile\n",
        "",
    )
    (workflows / "release.yml").write_text(source, encoding="utf-8")

    findings = check(monkeypatch, root)

    assert any("in a container or through Docker" in message for message in messages(findings))


def test_rust_builder_without_contract_skips_toolchain_requirements(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    root = bare_repo(
        tmp_path,
        f"FROM alpine:3.24.2@{STABLE_INDEX}\n"
        "RUN apk add --no-cache bash=5.3.9-r1 musl-dev=1.2.6-r3\n",
    )
    (root / "Cargo.toml").write_text('[package]\nname = "demo"\nversion = "1.0.0"\n', encoding="utf-8")

    assert check(monkeypatch, root) == []


@pytest.mark.parametrize(
    ("source", "accepted"),
    [
        (f"FROM ghcr.io/acme/musl-toolchain@{CANONICAL_DIGEST} AS rust\n"
         "FROM alpine\nCOPY --from=rust /root/.rustup /root/.rustup\n", True),
        ("FROM ghcr.io/acme/musl-toolchain:latest AS rust\n"
         "FROM alpine\nCOPY --from=rust /root/.rustup /root/.rustup\n", False),
        (f"FROM example.org/unknown@{CANONICAL_DIGEST} AS rust\n"
         "FROM alpine\nCOPY --from=rust /root/.rustup /root/.rustup\n", False),
        (f"FROM ghcr.io/acme/musl-toolchain@{CANONICAL_DIGEST} AS rust\n"
         "FROM alpine\nCOPY --from=rust /root/.rustup/toolchains /root/.rustup\n", False),
        (f"FROM ghcr.io/acme/musl-toolchain@{CANONICAL_DIGEST} AS rust\n"
         "FROM alpine\nCOPY --from=rust /root/.rustup /somewhere-else\n", False),
        (f"FROM ghcr.io/acme/musl-toolchain@{CANONICAL_DIGEST} AS rust\n"
         "FROM alpine\nCOPY --from=rust /root/.RUSTUP /root/.rustup\n", False),
        (f"FROM ghcr.io/acme/musl-toolchain@{CANONICAL_DIGEST} AS rust\n"
         "RUN rm -rf /root/.rustup/toolchains\n"
         "FROM alpine\nCOPY --from=rust /root/.rustup /root/.rustup\n", False),
        (f"FROM ghcr.io/acme/musl-toolchain@{CANONICAL_DIGEST} AS rust\n"
         "FROM alpine AS intermediate\nCOPY --from=rust /root/.rustup /root/.rustup\nFROM alpine\n", False),
    ],
)
def test_rust_src_copied_from_locked_toolchain(tmp_path: Path, source: str, accepted: bool) -> None:
    root = bare_repo(tmp_path, source)
    findings = musl._rust_contract_findings(root, repository(), approved_lock(image=True), root / "Dockerfile")
    assert ("Rust builder must include the rust-src component" not in messages(findings)) is accepted
    assert "Rust builder must provide the musl-cargo linker wrapper" in messages(findings)


def test_fixer_rewrites_base_and_packages(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    root = bare_repo(
        tmp_path,
        "FROM alpine:3.24.2\nRUN apk add --no-cache bash musl-dev=1.2.6-r2\n",
    )
    install_lock(monkeypatch, approved_lock())

    plan = musl._linux_musl_toolchain_fix(root, repository())
    for relative, source in plan.items():
        (root / relative).write_text(source, encoding="utf-8")

    assert f"FROM alpine:3.24.2@{STABLE_INDEX}" in plan["Dockerfile"]
    assert "bash=5.3.9-r1" in plan["Dockerfile"]
    assert "musl-dev=1.2.6-r3" in plan["Dockerfile"]
    assert musl._linux_musl_toolchain_findings(root, repository()) == []


def test_fixer_does_not_edit_a_file_with_an_unapproved_package(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    root = bare_repo(
        tmp_path,
        f"FROM alpine:3.24.2@{STABLE_INDEX}\nRUN apk add --no-cache bash clang\n",
    )
    install_lock(monkeypatch, approved_lock())

    assert musl._linux_musl_toolchain_fix(root, repository()) == {}
    findings = musl._linux_musl_toolchain_findings(root, repository())
    assert not any(finding.fixable for finding in findings)


def _python_lock(root: Path, musl_dev: str = "1.2.6-r3") -> None:
    document = {
        "linux_toolchain": {
            "release": "3.24.2",
            "image_index_digest": STABLE_INDEX,
            "images": {
                "amd64": {"digest": STABLE_AMD64},
                "arm64": {"digest": STABLE_ARM64},
            },
            "apk_closure": {
                "x86_64": [
                    {"name": "musl", "version": "1.2.6-r3"},
                    {"name": "musl-dev", "version": musl_dev},
                ],
                "aarch64": [
                    {"name": "musl", "version": "1.2.6-r3"},
                    {"name": "musl-dev", "version": musl_dev},
                ],
            },
        }
    }
    (root / "bootstrap.lock.json").write_text(json.dumps(document), encoding="utf-8")


def test_python_build_adapter_checks_the_bootstrap_closure(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    root = tmp_path / "repo"
    root.mkdir()
    _python_lock(root)
    tags = ("build", "python")
    install_lock(monkeypatch, approved_lock())
    name = repository(tags, "laputa-systems/python-build")

    assert musl._linux_musl_toolchain_findings(root, name) == []

    _python_lock(root, "1.2.6-r2")
    findings = musl._linux_musl_toolchain_findings(root, name)

    assert any("bootstrap refresh" in message for message in messages(findings))


def test_cmake_build_adapter_checks_offline_stable_closure(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    (tmp_path / "docker").mkdir()
    dockerfile = tmp_path / "docker/builder.Dockerfile"
    source = f"FROM alpine@{STABLE_INDEX}\n"
    install = "RUN apk add --no-cache --no-scripts --repositories-file /dev/null /tmp/apks/*.apk\n"
    dockerfile.write_text(source + install)
    base_url = "https://dl-cdn.alpinelinux.org/alpine/v3.24/main"
    community = base_url.removesuffix("/main") + "/community"
    document = {
        "alpine": {
            "release": "3.24.2",
            "image_index_digest": STABLE_INDEX,
            "repositories": {f"{arch}-unknown-linux-musl": [base_url, community] for arch in ("x86_64", "aarch64")},
        },
        "targets": {
            f"{arch}-unknown-linux-musl": {
                "packages": [
                    {"name": "musl", "version": "1.2.6-r3", "sha256": "a" * 64, "size": 50,
                     "url": f"{base_url}/{arch}/musl-1.2.6-r3.apk"},
                    {"name": "aws-lc", "version": "5.0.0-r3", "sha256": "b" * 64, "size": 50,
                     "url": f"{community}/{arch}/aws-lc-5.0.0-r3.apk"},
                ],
            }
            for arch in ("x86_64", "aarch64")
        },
    }
    bootstrap = tmp_path / "bootstrap.lock.json"
    bootstrap.write_text(json.dumps(document))
    sources = tmp_path / "sources.lock.json"
    sources.write_text(json.dumps({"inputs": []}))
    name = repository(("build", "python"), "laputa-systems/cmake-build")
    install_lock(monkeypatch, approved_lock())
    assert musl._linux_musl_toolchain_findings(tmp_path, name) == []
    bootstrap.write_text(json.dumps(document).replace(json.dumps([base_url, community]), json.dumps([base_url])))
    undeclared = messages(musl._linux_musl_toolchain_findings(tmp_path, name))
    assert any("APK aws-lc must use its stable repository URL" in message for message in undeclared)
    bootstrap.write_text(json.dumps(document))

    dockerfile.write_text("FROM alpine:edge\n" + install.replace("/dev/null", "/etc/apk/repositories"))
    section = document["targets"]["aarch64-unknown-linux-musl"]
    section["packages"][0]["url"] = f"{base_url.replace('v3.24', 'edge')}/aarch64/musl-1.2.6-r3.apk"
    bootstrap.write_text(json.dumps(document))
    sources.write_text(json.dumps({"inputs": [{"name": "openssl-test-aarch64"}]}))
    findings = messages(musl._linux_musl_toolchain_findings(tmp_path, name))
    assert any("stable repository URL" in message for message in findings)
    assert "remove openssl-test-aarch64 from ordinary CMake qualification" in findings
    assert any("Alpine edge is not approved" in message for message in findings)
    assert any("/tmp/apks/*.apk" in message for message in findings)
    assert musl._linux_musl_toolchain_fix(tmp_path, name) == {}


def _chromium(root: Path, release: str = "3.24.2", musl_dev: str = "1.2.6-r3") -> None:
    (root / "config").mkdir(parents=True, exist_ok=True)
    document = {"base_release": release, "world": [f"musl-dev={musl_dev}"]}
    (root / "config" / "packages.amd64.lock").write_text(json.dumps(document), encoding="utf-8")
    (root / "Dockerfile").write_text(
        f"ARG BASE_IMAGE=alpine@{STABLE_INDEX}\n"
        "ARG GLIBC_IMAGE=debian@sha256:" + "a" * 64 + "\n"
        "FROM ${GLIBC_IMAGE} AS compiler-host-runtime\n"
        "FROM ${BASE_IMAGE}\n"
        f"RUN apk add --no-cache musl-dev={musl_dev}\n"
        "RUN ln -s x86_64-unknown-linux-gnu /opt/compiler\n",
        encoding="utf-8",
    )


def test_chromium_build_adapter_checks_lock_and_base_image(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    root = tmp_path / "repo"
    root.mkdir()
    _chromium(root)
    name = repository(("build", "python"), "laputa-systems/chromium-build")
    install_lock(monkeypatch, approved_lock())

    assert musl._linux_musl_toolchain_findings(root, name) == []

    _chromium(root, release="3.24.1", musl_dev="1.2.6-r2")
    findings = musl._linux_musl_toolchain_findings(root, name)

    assert any("base_release" in message for message in messages(findings))
    assert any("package lock musl-dev" in message for message in messages(findings))
    assert any("Dockerfile musl-dev" in message for message in messages(findings))


def test_chromium_offline_apk_install_requires_stable_locked_musl(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    _chromium(tmp_path)
    name = repository(("build", "python"), "laputa-systems/chromium-build")
    install_lock(monkeypatch, approved_lock())
    dockerfile = tmp_path / "Dockerfile"
    offline = (
        "RUN --network=none --mount=type=bind,from=locked-apks,target=/locked-apks set -eux; "
        'set -- /locked-apks/*.apk; apk add --no-cache --repositories-file /dev/null "$@"'
    )
    source = dockerfile.read_text().replace("RUN apk add --no-cache musl-dev=1.2.6-r3", offline)
    dockerfile.write_text(source)
    lock = tmp_path / "config/packages.amd64.lock"
    resolved = ["musl-1.2.6-r3", "musl-dev-1.2.6-r3"]
    archives = {
        package: {
            "url": f"https://dl-cdn.alpinelinux.org/alpine/v3.24/main/x86_64/{package}.apk",
            "sha256": "a" * 64,
            "sha512": "b" * 128,
            "size": 101,
        }
        for package in resolved
    }
    document = {"base_release": "3.24.2", "world": ["musl-dev=1.2.6-r3"], "resolved": resolved, "archives": archives}
    lock.write_text(json.dumps(document))

    assert musl._linux_musl_toolchain_findings(tmp_path, name) == []

    for replacement in (
        source.replace("--network=none", "--network=default"),
        source.replace("from=locked-apks", "from=other"),
        source.replace("/dev/null", "/etc/apk/repositories"),
        source.replace("apk add --no-cache", "apk add --allow-untrusted --no-cache"),
        source + "RUN apk add musl-dev=1.2.6-r3\n",
    ):
        dockerfile.write_text(replacement)
        assert "builder APKs must be installed offline from locked-apks" in messages(
            musl._linux_musl_toolchain_findings(tmp_path, name)
        )

    for edge in (
        "FROM alpine:edge AS extra\n",
        "RUN echo 'https://dl-cdn.alpinelinux.org/alpine/edge/main' > /etc/apk/repositories\n",
    ):
        dockerfile.write_text(source + edge)
        assert "Alpine edge is not approved" in messages(musl._linux_musl_toolchain_findings(tmp_path, name))

    dockerfile.write_text(source)
    for invalid in (
        {**document, "resolved": ["musl-1.2.6-r3"]},
        {**document, "archives": {"musl-1.2.6-r3": archives["musl-1.2.6-r3"]}},
    ):
        lock.write_text(json.dumps(invalid))
        assert "offline package lock must resolve and archive musl-dev-1.2.6-r3" in messages(
            musl._linux_musl_toolchain_findings(tmp_path, name)
        )

    original = archives["musl-dev-1.2.6-r3"]
    for bad_field in (
        {"sha512": "bad"},
        {"url": "https://dl-cdn.alpinelinux.org/alpine/edge/main/x86_64/musl-dev-1.2.6-r3.apk"},
    ):
        archives["musl-dev-1.2.6-r3"] = {**original, **bad_field}
        lock.write_text(json.dumps(document))
        assert "offline package lock needs a verified stable APK for musl-dev-1.2.6-r3" in messages(
            musl._linux_musl_toolchain_findings(tmp_path, name)
        )


def _node_workflow(root: Path, packages: str) -> None:
    workflows = root / ".github" / "workflows"
    workflows.mkdir(parents=True, exist_ok=True)
    (workflows / "build.yml").write_text(
        "name: build\n"
        "on: push\n"
        "env:\n"
        f"  ALPINE_AMD64: alpine@{STABLE_AMD64}\n"
        "jobs:\n"
        "  build:\n"
        "    runs-on: ubuntu-latest\n"
        "    steps:\n"
        "      - run: |\n"
        "          docker run --rm alpine sh -ec '\n"
        f"            apk add --no-cache {packages}\n"
        "          '\n",
        encoding="utf-8",
    )


def test_node_build_adapter_checks_and_fixes_the_workflow(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    root = tmp_path / "repo"
    root.mkdir()
    _node_workflow(root, "bash musl-dev")
    name = repository(("build", "python"), "laputa-systems/node-build")
    install_lock(monkeypatch, approved_lock())

    findings = musl._linux_musl_toolchain_findings(root, name)
    assert any("bash must be pinned" in message for message in messages(findings))
    assert all(finding.fixable for finding in findings)

    plan = musl._linux_musl_toolchain_fix(root, name)
    for relative, source in plan.items():
        (root / relative).write_text(source, encoding="utf-8")
    assert musl._linux_musl_toolchain_findings(root, name) == []

    _node_workflow(root, "bash clang")
    findings = musl._linux_musl_toolchain_findings(root, name)
    assert any("clang is not in musl-toolchain.toml" in message for message in messages(findings))
    assert not any(finding.fixable for finding in findings)
    assert musl._linux_musl_toolchain_fix(root, name) == {}


def test_zzz_adapter_requires_and_adds_the_checksum(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    root = tmp_path / "repo"
    workflows = root / ".github" / "workflows"
    workflows.mkdir(parents=True)
    workflow = (
        "name: release\non: push\njobs:\n  build:\n    runs-on: ubuntu-latest\n    steps:\n"
        "      - name: Download zig\n"
        "        run: curl -fsSL https://ziglang.org/download/0.16.0/zig-x86_64-linux-0.16.0.tar.xz | tar xJ\n"
    )
    (workflows / "release.yml").write_text(workflow, encoding="utf-8")
    name = repository(("tool", "linux"), "laputa-systems/zzz")
    install_lock(monkeypatch, approved_lock())

    findings = musl._linux_musl_toolchain_findings(root, name)
    assert messages(findings) == ["Zig archive download must verify the approved sha256 checksum"]
    assert findings[0].fixable is True

    plan = musl._linux_musl_toolchain_fix(root, name)
    for relative, source in plan.items():
        (root / relative).write_text(source, encoding="utf-8")
    assert musl._linux_musl_toolchain_findings(root, name) == []


def test_git_build_adapter_requires_exact_packages(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    root = bare_repo(
        tmp_path,
        f"FROM alpine:latest@{STABLE_INDEX}\nRUN apk add --no-cache bash\n",
    )
    name = repository(("tool", "c"), "laputa-systems/git-build")
    install_lock(monkeypatch, approved_lock())

    findings = musl._linux_musl_toolchain_findings(root, name)
    assert messages(findings) == ["package bash must be pinned as bash=5.3.9-r1"]
    assert findings[0].fixable is True

    plan = musl._linux_musl_toolchain_fix(root, name)
    for relative, source in plan.items():
        (root / relative).write_text(source, encoding="utf-8")
    assert musl._linux_musl_toolchain_findings(root, name) == []


def test_private_repository_is_not_flagged(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    root = approved_repo(tmp_path)
    (root / "Dockerfile").write_text("FROM alpine:edge\n", encoding="utf-8")
    install_lock(monkeypatch, approved_lock(False))

    private = Repository(RepoId("acme", "demo"), ("tool",), private=True)
    assert musl._linux_musl_toolchain_findings(root, private) == []


FLEET_ROOT = "oci.17166969.xyz/fleet/alpine"
FLEET_DIGEST = "sha256:" + "8" * 64
STOCK_PREFIX = "stock Alpine base"


def fleet_lock(exemptions: str = "") -> musl.MuslToolchain:
    source = (FIXTURES / "lock.toml").read_text(encoding="utf-8")
    source += f'\n[alpine_image]\nreference = "{FLEET_ROOT}"\ndigest = "{FLEET_DIGEST}"\n'
    return musl._parse_musl_toolchain(source + exemptions)


def stock_findings(findings: list[Finding]) -> list[Finding]:
    return [finding for finding in findings if finding.message.startswith(STOCK_PREFIX)]


def test_stock_alpine_base_is_reported_when_a_fleet_root_is_approved(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    root = bare_repo(tmp_path, f"FROM alpine:3.24.2@{STABLE_INDEX}\nRUN apk add --no-cache bash=5.3.9-r1\n")
    install_lock(monkeypatch, fleet_lock())

    findings = musl._linux_musl_toolchain_findings(root, repository())

    assert [(finding.file, finding.line, finding.severity, finding.fixable) for finding in findings] == [
        ("Dockerfile", 2, "warning", False)
    ]
    assert f"{FLEET_ROOT}@{FLEET_DIGEST}" in findings[0].message
    assert "libssl3 and libcrypto3" in findings[0].message


def test_stock_alpine_platform_stage_is_reported(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    root = bare_repo(tmp_path, f"FROM --platform=linux/amd64 alpine@{STABLE_AMD64} AS build\n")
    install_lock(monkeypatch, fleet_lock())

    assert len(stock_findings(musl._linux_musl_toolchain_findings(root, repository()))) == 1


def test_fleet_root_and_canonical_image_are_not_stock(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    root = bare_repo(
        tmp_path,
        f"FROM {FLEET_ROOT}@{FLEET_DIGEST} AS base\nFROM base\nRUN apk add --no-cache bash=5.3.9-r1\n",
    )
    install_lock(monkeypatch, fleet_lock())

    assert musl._linux_musl_toolchain_findings(root, repository()) == []


def test_stock_alpine_exemption_names_repository_and_path(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    root = bare_repo(tmp_path, f"FROM alpine:3.24.2@{STABLE_INDEX}\n")
    (root / "peer.Dockerfile").write_text(f"# musl peer\nFROM alpine:3.24.2@{STABLE_INDEX}\n", encoding="utf-8")
    exemption = (
        '\n[[stock_alpine_exemptions]]\nrepository = "acme/demo"\npaths = ["peer.Dockerfile"]\n'
        'reason = "interop peer"\n'
    )
    install_lock(monkeypatch, fleet_lock(exemption))

    findings = musl._linux_musl_toolchain_findings(root, repository())

    assert [finding.file for finding in stock_findings(findings)] == ["Dockerfile"]
    assert [(finding.severity, finding.message) for finding in findings if finding.severity == "info"] == [
        ("info", "1 stock Alpine finding exempted under peer.Dockerfile: interop peer")
    ]
    other = musl._linux_musl_toolchain_findings(root, repository(name="acme/other"))
    assert [finding.file for finding in stock_findings(other)] == ["Dockerfile", "peer.Dockerfile"]


def test_stale_stock_alpine_exemption_is_reported(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    root = bare_repo(tmp_path, f"FROM {FLEET_ROOT}@{FLEET_DIGEST}\n")
    exemption = (
        '\n[[stock_alpine_exemptions]]\nrepository = "acme/demo"\npaths = ["Dockerfile"]\nreason = "peer"\n'
    )
    install_lock(monkeypatch, fleet_lock(exemption))

    findings = musl._linux_musl_toolchain_findings(root, repository())

    assert [(finding.severity, finding.message) for finding in findings] == [
        ("warning", "stale stock Alpine exemption under Dockerfile: it exempts no finding; remove it (peer)")
    ]


@pytest.mark.parametrize(
    "entry",
    [
        'repository = "acme"\npaths = ["Dockerfile"]\nreason = "r"',
        'repository = "acme/demo"\npaths = []\nreason = "r"',
        'repository = "acme/demo"\npaths = ["../Dockerfile"]\nreason = "r"',
        'repository = "acme/demo"\npaths = ["Dockerfile"]',
    ],
)
def test_invalid_stock_alpine_exemption_is_rejected(entry: str) -> None:
    with pytest.raises(ValueError, match="stock_alpine_exemptions"):
        fleet_lock(f"\n[[stock_alpine_exemptions]]\n{entry}\n")


def test_stock_alpine_exemptions_round_trip() -> None:
    lock = fleet_lock(
        '\n[[stock_alpine_exemptions]]\nrepository = "acme/demo"\npaths = ["a.Dockerfile", "b/Dockerfile"]\n'
        'reason = "interop peer"\n'
    )

    assert musl._parse_musl_toolchain(musl.render_musl_toolchain(lock)) == lock


def test_python_build_stock_bootstrap_base_is_reported(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    root = tmp_path / "repo"
    root.mkdir()
    _python_lock(root)
    install_lock(monkeypatch, fleet_lock())

    findings = musl._linux_musl_toolchain_findings(root, repository(("build",), "laputa-systems/python-build"))

    assert [(finding.file, finding.severity) for finding in findings] == [("bootstrap.lock.json", "warning")]


def test_chromium_build_accepts_the_fleet_root_and_reports_stock(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    root = tmp_path / "repo"
    root.mkdir()
    _chromium(root)
    name = repository(("build",), "laputa-systems/chromium-build")
    install_lock(monkeypatch, fleet_lock())

    assert [(finding.file, finding.severity) for finding in musl._linux_musl_toolchain_findings(root, name)] == [
        ("Dockerfile", "warning")
    ]

    dockerfile = root / "Dockerfile"
    dockerfile.write_text(
        dockerfile.read_text(encoding="utf-8").replace(f"alpine@{STABLE_INDEX}", f"{FLEET_ROOT}@{FLEET_DIGEST}"),
        encoding="utf-8",
    )

    assert musl._linux_musl_toolchain_findings(root, name) == []
