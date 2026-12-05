from __future__ import annotations

from pathlib import Path

import pytest

from repomod.rules import rules
from repomod.types import Finding, RepoId, Repository

_RULE = "test-network-isolation"
_WORKFLOW = ".github/workflows/ci.yml"


def _workflow(root: Path, steps: str, *, job: str = "test", extra: str = "") -> None:
    path = root / ".github" / "workflows" / "ci.yml"
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(
        f"on: pull_request\njobs:\n  {job}:\n    runs-on: ubuntu-26.04\n{extra}    steps:\n"
        "      - uses: actions/checkout@pin\n" + steps,
        encoding="utf-8",
    )


def _makefile(root: Path, source: str) -> None:
    root.joinpath("Makefile").write_text(source, encoding="utf-8")


def _script(root: Path, relative: str, source: str) -> None:
    path = root / relative
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(source, encoding="utf-8")


def _findings(root: Path) -> list[Finding]:
    rule = next(rule for rule in rules() if rule.id == _RULE)
    return rule.check(root, Repository(RepoId("owner", "repo"), ("tool", "rust")))


def test_make_test_without_a_network_denial_is_reported(tmp_path: Path) -> None:
    _workflow(tmp_path, "      - run: make test\n")
    _makefile(tmp_path, "test:\n\tcargo test --locked\n")

    findings = _findings(tmp_path)

    assert [(item.rule, item.kind, item.severity, item.file) for item in findings] == [
        (_RULE, "violation", "warning", _WORKFLOW)
    ]
    assert "job 'test' runs tests with network access" in findings[0].message
    assert "Makefile runs 'cargo test --locked'" in findings[0].message


@pytest.mark.parametrize(
    "recipe",
    [
        "\tunshare -rn cargo test --locked",
        "\tunshare --user --map-root-user --net cargo test --locked",
        "\tunshare -U --propagation private -n cargo test --locked",
        "\tsudo unshare -n sudo -u runner cargo test --locked",
        "\tdocker run --rm --network none -v $(CURDIR):/src image cargo test --locked",
        "\t$(DOCKER) run --rm --network=none image cargo test --locked",
        "\tpodman run --rm --net none image cargo test --locked",
        "\tsandbox-exec -n no-network cargo test --locked",
        "\tsandbox-exec -p '(version 1)(allow default)(deny network*)' cargo test --locked",
        "\tbwrap --unshare-all --ro-bind / / cargo test --locked",
        "\tmkdir -p .work/tmp\n\tdocker run --rm --network none image sh -c 'cargo test'\n\trm -rf .work/tmp/x",
    ],
)
def test_an_os_network_denial_isolates_the_test_target(tmp_path: Path, recipe: str) -> None:
    _workflow(tmp_path, "      - run: make test\n")
    _makefile(tmp_path, f"DOCKER ?= docker\n\ntest:\n{recipe}\n")

    assert _findings(tmp_path) == []


@pytest.mark.parametrize(
    ("recipe", "shown"),
    [
        ("\tunshare -Ur cargo test", "unshare -Ur cargo test"),
        ("\tdocker run --rm image cargo test", "docker run --rm image cargo test"),
        ("\tdocker run --rm --network host image cargo test", "docker run --rm --network host image cargo test"),
        ("\tdocker exec builder cargo test", "docker exec builder cargo test"),
        ("\tsandbox-exec -p '(version 1)(allow default)' cargo test", "sandbox-exec -p (version 1)(allow default)"),
        (
            "\tsandbox-exec -p '(version 1)(deny network-outbound (literal \"/var/run/docker.sock\"))' cargo test",
            "sandbox-exec -p",
        ),
        ("\tbwrap --unshare-all --share-net cargo test", "bwrap --unshare-all --share-net cargo test"),
    ],
)
def test_wrappers_that_keep_the_network_are_reported(tmp_path: Path, recipe: str, shown: str) -> None:
    _workflow(tmp_path, "      - run: make test\n")
    _makefile(tmp_path, f"test:\n{recipe}\n")

    findings = _findings(tmp_path)

    assert len(findings) == 1
    assert f"Makefile runs '{shown}" in findings[0].message


def test_every_command_reached_from_the_test_target_needs_a_denial(tmp_path: Path) -> None:
    _workflow(tmp_path, "      - run: make test-ci\n")
    _makefile(
        tmp_path,
        "test-ci: fixtures\n\t@echo testing\n\t$(MAKE) unit\n\n"
        "unit:\n\tunshare -rn cargo test --offline\n\n"
        "fixtures:\n\tpnpm install --frozen-lockfile\n\n"
        "lint:\n\tcargo clippy\n",
    )

    findings = _findings(tmp_path)

    assert len(findings) == 1
    assert "Makefile runs 'pnpm install --frozen-lockfile'" in findings[0].message
    assert "more" not in findings[0].message


def test_a_wrapper_script_that_denies_its_arguments_isolates_the_call(tmp_path: Path) -> None:
    _workflow(tmp_path, "      - run: make test\n")
    _makefile(tmp_path, "test:\n\tcd app && ../scripts/offline-run.sh node --test test/*.ts\n")
    _script(
        tmp_path,
        "scripts/offline-run.sh",
        "#!/bin/sh\nset -eu\n"
        "die() { echo \"$*\" >&2; exit 2; }\n"
        "[ \"$#\" -gt 0 ] || die 'usage: offline-run.sh <command>'\n"
        "cat >&2 <<'EOF'\nnetwork denied for:\ncurl https://example.invalid\nEOF\n"
        "profile='(version 1)\n(allow default)\n(deny network-outbound)\n"
        "(allow network-outbound (remote ip \"localhost:*\"))'\n"
        "case \"$(uname -s)\" in\n"
        "  Darwin) exec sandbox-exec -p \"$profile\" \"$@\" ;;\n"
        "  Linux|FreeBSD) exec unshare --user --map-root-user --net \\\n"
        "    sh -c 'ip link set lo up; exec \"$@\"' x \"$@\" ;;\n"
        "  *) die \"no network sandbox on $(uname -s)\" ;;\n"
        "esac\n",
    )

    assert _findings(tmp_path) == []


def test_a_wrapper_script_that_runs_its_arguments_directly_is_reported(tmp_path: Path) -> None:
    _workflow(tmp_path, "      - run: make test\n")
    _makefile(tmp_path, "test:\n\tsh scripts/with-env.sh cargo test\n")
    _script(tmp_path, "scripts/with-env.sh", "#!/bin/sh\nexport RUST_BACKTRACE=1\nexec \"$@\"\n")

    findings = _findings(tmp_path)

    assert len(findings) == 1
    assert "Makefile runs 'cargo test'" in findings[0].message


def test_a_denial_around_the_workflow_step_isolates_it(tmp_path: Path) -> None:
    _workflow(
        tmp_path,
        "      - run: sudo sysctl -w kernel.apparmor_restrict_unprivileged_userns=0\n"
        "      - run: unshare -rn make test\n",
    )
    _makefile(tmp_path, "test:\n\tcargo test --offline\n")

    assert _findings(tmp_path) == []


def test_direct_runners_are_reported_and_jobs_without_tests_are_ignored(tmp_path: Path) -> None:
    _workflow(
        tmp_path,
        "      - run: cargo build --release\n"
        "      - run: |\n          cd crates/app\n          cargo nextest run --locked\n",
    )
    other = tmp_path / ".github" / "workflows" / "build.yml"
    other.write_text(
        "on: push\njobs:\n  build:\n    runs-on: ubuntu-26.04\n    steps:\n      - run: cargo build\n",
        encoding="utf-8",
    )

    findings = _findings(tmp_path)

    assert [(item.file, item.severity) for item in findings] == [(_WORKFLOW, "warning")]
    assert f"{_WORKFLOW} runs 'cargo nextest run --locked'" in findings[0].message


def test_conditional_recipes_need_a_denial_in_every_branch(tmp_path: Path) -> None:
    _workflow(tmp_path, "      - run: make test\n")
    isolated = (
        "test:\nifeq ($(shell uname -s),Darwin)\n\tsandbox-exec -n no-network cargo test\n"
        "else\n\tunshare -rn cargo test\nendif\n"
    )
    _makefile(tmp_path, isolated)
    assert _findings(tmp_path) == []

    _makefile(tmp_path, isolated.replace("\tunshare -rn cargo test", "\tcargo test"))
    findings = _findings(tmp_path)
    assert len(findings) == 1
    assert "Makefile runs 'cargo test'" in findings[0].message


def test_the_step_working_directory_selects_its_makefile(tmp_path: Path) -> None:
    _workflow(tmp_path, "      - run: make test\n        working-directory: agent\n")
    _makefile(tmp_path, "test:\n\tunshare -rn cargo test\n")
    (tmp_path / "agent").mkdir()
    (tmp_path / "agent" / "Makefile").write_text("test:\n\tgo test ./...\n", encoding="utf-8")

    findings = _findings(tmp_path)

    assert len(findings) == 1
    assert "agent/Makefile runs 'go test ./...'" in findings[0].message


def test_a_test_target_without_a_readable_recipe_is_reported(tmp_path: Path) -> None:
    _workflow(tmp_path, "      - run: make test\n")
    _makefile(tmp_path, "include tests.mk\n\nlint:\n\tcargo clippy\n")

    findings = _findings(tmp_path)

    assert len(findings) == 1
    assert "make test (no readable recipe)" in findings[0].message


def test_scripts_outside_the_repository_are_not_followed(tmp_path: Path) -> None:
    root = tmp_path / "repo"
    outside = tmp_path / "outside"
    outside.mkdir()
    (outside / "offline.sh").write_text("#!/bin/sh\nexec unshare -rn \"$@\"\n", encoding="utf-8")
    root.mkdir()
    (root / "scripts").symlink_to(outside, target_is_directory=True)
    _workflow(root, "      - run: make test\n")
    _makefile(root, "test:\n\tsh scripts/offline.sh cargo test\n")

    findings = _findings(root)

    assert len(findings) == 1
    assert "Makefile runs 'sh scripts/offline.sh cargo test'" in findings[0].message
