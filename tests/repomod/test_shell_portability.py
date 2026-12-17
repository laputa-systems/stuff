from __future__ import annotations

import os
from pathlib import Path

import pytest

from repomod.dependencies import commands

FIXTURES = Path(__file__).parent / "fixtures" / "shell_portability"
AST_GREP = os.environ.get("REPOMOD_AST_GREP")

AUDIT_SCRIPT = """\
#!/bin/sh
shasum -a 256 file
md5 file
md5sum file
nproc
flock /tmp/lock -c true
getopt -o ab file
tac file
which git
stat -c %s file
stat -f file
sed -i 's/a/b/' file
sed -i.bak 's/a/b/' file
grep -P 'pat' file
grep '\\s' file
grep -E 'a\\|b' file
sed 's/\\w/x/g' file
sed 's/a\\+b/c/' file
sed 's/a\\?b/c/' file
date -d tomorrow +%s
date -j 100
date -v+1d
date +%N
find . -printf '%p\\n'
find . -regextype posix-extended -name x
sort -V file
du -b file
readlink -e link
readlink -m link
cp --reflink=auto a b
cp -T a b
mv -T a b
ln -r a b
install -D a /dst
tail -r file
echo -e 'x'
echo -n 'x'
openssl dgst -sha256 file
sysctl -n hw.ncpu
sha256sum file
sed -E 's/a/b/' file
grep -E 'pat' file
printf '%s\\n' x
stat file
echo "shasum is only mentioned here"
"""

CASES: dict[str, list[commands.SurfaceFile]] = {
    "audit": [
        commands.SurfaceFile("scripts/audit.sh", commands.KIND_SHELL, AUDIT_SCRIPT)
    ],
    "lines": [
        commands.SurfaceFile(
            "scripts/deep.sh",
            commands.KIND_SHELL,
            "#!/bin/sh\n"
            "true\n"
            "if true; then\n"
            "  shasum -a 256 nested/file\n"
            "fi\n"
            "stat -c %s other\n",
        )
    ],
    "workflow": [
        commands.SurfaceFile(
            ".github/workflows/ci.yml",
            commands.KIND_WORKFLOW,
            "name: ci\n"
            "on: [push]\n"
            "jobs:\n"
            "  fixed:\n"
            "    runs-on: ubuntu-latest\n"
            "    steps:\n"
            "      - run: |\n"
            "          shasum -a 256 x\n"
            "  matrix:\n"
            "    runs-on: ${{ matrix.os }}\n"
            "    steps:\n"
            "      - run: stat -c %s f\n",
        )
    ],
    "makefile": [
        commands.SurfaceFile(
            "Makefile",
            commands.KIND_MAKEFILE,
            "all: deps\n"
            "\t@echo building\n"
            "\tshasum -a 256 dist/app\n"
            "\tcp -T dist/app /out/\n",
        )
    ],
    "continued_recipe": [
        commands.SurfaceFile(
            "Makefile",
            commands.KIND_MAKEFILE,
            "check:\n"
            "\t@test -f \"$(OUT)\" || { echo 'build first' >&2; exit 1; }; \\\n"
            "\t  if [ -n \"$(VAR)\" ]; then printf '%s\\n' \"$(VAR)\"; fi\n",
        )
    ],
    "dockerfile": [
        commands.SurfaceFile(
            "Dockerfile",
            commands.KIND_DOCKERFILE,
            "FROM alpine:3.20\n"
            "RUN apk add --no-cache make \\\n"
            "    && shasum -a 256 /src\n",
        )
    ],
}


def _sites(case: str) -> tuple[commands.CallSite, ...]:
    assembly = commands.assemble(CASES[case])
    data = (FIXTURES / f"{case}.json").read_bytes()
    return commands.sites(assembly, commands.matches_from_json(data))


def test_syntax_only() -> None:
    for name in CASES:
        _sites(name)


def test_shell_call_sites_carry_path_line_name_and_arguments() -> None:
    sites = _sites("lines")
    assert [
        (site.name, site.line, site.arguments)
        for site in sites
        if site.name in {"shasum", "stat"}
    ] == [
        ("shasum", 4, ("-a", "256", "nested/file")),
        ("stat", 6, ("-c", "%s", "other")),
    ]
    assert {site.path for site in sites} == {"scripts/deep.sh"}
    assert {site.kind for site in sites} == {commands.KIND_SHELL}


def test_workflow_call_sites_and_run_block_lines() -> None:
    sites = _sites("workflow")
    assert [(site.name, site.line, site.arguments) for site in sites] == [
        ("shasum", 8, ("-a", "256", "x")),
        ("stat", 12, ("-c", "%s", "f")),
    ]
    assert {site.kind for site in sites} == {commands.KIND_WORKFLOW}


def test_makefile_call_sites() -> None:
    sites = _sites("makefile")
    assert [(site.name, site.line, site.arguments) for site in sites] == [
        ("echo", 2, ("building",)),
        ("shasum", 3, ("-a", "256", "dist/app")),
        ("cp", 4, ("-T", "dist/app", "/out/")),
    ]
    assert {site.kind for site in sites} == {commands.KIND_MAKEFILE}


def test_continued_recipe_ends_arguments_at_the_command_boundary() -> None:
    sites = _sites("continued_recipe")
    assert [(site.name, site.arguments) for site in sites if site.name == "echo"] == [
        ("echo", ("build first", ">&", "2")),
    ]


def test_dockerfile_call_sites() -> None:
    sites = _sites("dockerfile")
    assert [(site.name, site.line, site.arguments) for site in sites] == [
        ("apk", 2, ("add", "--no-cache", "make")),
        ("shasum", 2, ("-a", "256", "/src")),
    ]
    assert {site.kind for site in sites} == {commands.KIND_DOCKERFILE}


@pytest.mark.skipif(AST_GREP is None, reason="REPOMOD_AST_GREP is not set")
def test_real_ast_grep_call_sites() -> None:
    files = CASES["lines"] + CASES["workflow"] + CASES["makefile"] + CASES["dockerfile"]
    sites = commands.call_sites(files)
    assert ("shasum", "scripts/deep.sh", 4) in {
        (site.name, site.path, site.line) for site in sites
    }
    assert ("shasum", ".github/workflows/ci.yml", 8) in {
        (site.name, site.path, site.line) for site in sites
    }
