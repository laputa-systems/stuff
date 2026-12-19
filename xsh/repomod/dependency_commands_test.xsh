##! Command inventory selection and source attribution.

use command_scan as scan
use command_surface as surface
use dependency_commands as commands
use git_tree

test selects_only_candidate_blobs {
  let entries: List[git_tree.TreeEntry] = [
    {path: "Makefile", object_id: "a", kind: "blob", executable: false},
    {path: "bin/runner", object_id: "b", kind: "blob", executable: false},
    {path: "vendor/test.sh", object_id: "c", kind: "blob", executable: false},
    {path: "bin/script.sh", object_id: "d", kind: "symlink", executable: false},
    {path: "file.rs", object_id: "e", kind: "blob", executable: false},
  ]
  assert [item.path for item in commands.select(entries)] == ["Makefile", "bin/runner"]
}

test classifies_blobs_and_non_utf8 [error] {
  let entries: List[git_tree.TreeEntry] = [
    {path: "scripts/good.sh", object_id: "a", kind: "blob", executable: false},
    {path: "bin/runner", object_id: "b", kind: "blob", executable: false},
    {path: "bin/plain", object_id: "c", kind: "blob", executable: false},
    {path: "Makefile", object_id: "bad", kind: "blob", executable: false},
    {path: "bin/unknown", object_id: "bad", kind: "blob", executable: false},
    {path: "missing.sh", object_id: "missing", kind: "blob", executable: false},
  ]
  let bad = bytes.from_ints([255])?
  let blobs: Map[Str, Bytes] = {
    a: bytes.from_text("echo hi\n"),
    b: bytes.from_text("#!/usr/bin/env bash\ngit status\n"),
    c: bytes.from_text("not shell"),
    bad,
  }
  let found = commands.repository_files(entries, blobs)
  assert [item.path for item in found.files] == ["scripts/good.sh", "bin/runner"]
  assert found.inputs == ["scripts/good.sh", "bin/runner", "Makefile"]
  assert found.issues.len() == 1 and found.issues[0].kind == "non_utf8" and found.issues[0].path == "Makefile"
}

test stored_scanner_fixture_inventory [fs, error] { |ctx|
  let root = ctx.file.parent().parent().parent()
  let text = "helper() {\n  rg -n pattern src\n}\nfunction other() {\n  jq . config\n}\nhelper\nother\nexternal-cmd --flag\n"
  let files: List[surface.SurfaceFile] = [{path: "build.sh", kind: "shell", text}]
  let assembly = surface.assemble(files)?
  let matches = scan.matches_from_json((root / "tests/repomod/fixtures/deps_commands/functions.json").read_text()?)?
  let result = commands.inventory(assembly, matches)?
  assert [item.name for item in result.components] == ["external-cmd", "jq", "rg"]
  assert [item.id for item in result.instances] == [
    "pkg:command/external-cmd#shell",
    "pkg:command/jq#shell",
    "pkg:command/rg#shell",
  ]
  assert result.arguments.get("pkg:command/rg#shell")? == ["-n pattern src"]
  assert result.arguments.get("pkg:command/external-cmd#shell")? == ["--flag"]
}

test scanner_attribution_and_distinct_arguments [fs, process, env, error] { |ctx|
  let root = ctx.file.parent().parent().parent()
  let files: List[surface.SurfaceFile] = [
    {
      path: "Makefile",
      kind: "makefile",
      text: "all:\n\tgit status\n\tgit status\n\tgit log\n",
    },
    {
      path: "build.sh",
      kind: "shell",
      text: "git status\nrg pattern\ntrue\n",
    },
    {
      path: ".github/workflows/ci.yml",
      kind: "workflow",
      text: "jobs:\n  build:\n    steps:\n      - run: git status\n",
    },
  ]
  env ({REPOMOD_CATALOG: f"{root}/fleet/catalog.toml"}) {
    let result = commands.extract(files)?
    assert [item.name for item in result.components] == ["git", "rg", "true"]
    assert [item.id for item in result.instances] == [
      "pkg:command/git#makefile",
      "pkg:command/git#shell",
      "pkg:command/git#workflow",
      "pkg:command/rg#shell",
      "pkg:command/true#shell",
    ]
    assert result.arguments.get("pkg:command/git#makefile")? == ["log", "status"]
    assert result.arguments.get("pkg:command/git#workflow")? == ["status"]
    assert result.arguments.get("pkg:command/true#shell")?.is_empty()
  }?
}

test empty_input_needs_no_scanner [fs, process, env, error] {
  env ({REPOMOD_AST_GREP: "/not/a/tool"}) {
    let result = commands.extract([])?
    assert result.components.is_empty() and result.instances.is_empty() and result.arguments.is_empty()
  }?
}

test all_stored_parser_fixtures [fs, error] { |ctx|
  let root = ctx.file.parent().parent().parent()
  let cases = [
    {
      name: "heredocs",
      path: "scripts/deploy.sh",
      kind: "shell",
      text: "cat > out.txt <<EOF\n$(date)\nEOF\ncat <<'EOT'\nraw \$HOME text\nEOT\ntee log | gzip > log.gz\n",
      expected: [
        "cat",
        "date",
        "gzip",
        "tee",
      ],
    },
    {
      name: "functions",
      path: "build.sh",
      kind: "shell",
      text: "helper() {\n  rg -n pattern src\n}\nfunction other() {\n  jq . config\n}\nhelper\nother\nexternal-cmd --flag\n",
      expected: [
        "external-cmd",
        "jq",
        "rg",
      ],
    },
    {
      name: "pipelines",
      path: "ci.sh",
      kind: "shell",
      text: "echo \"x\" | jaq . | sponge result\ngit status | tee state.log\nVAR=1 cmd arg | wc -l\n",
      expected: [
        "cmd",
        "echo",
        "git",
        "jaq",
        "sponge",
        "tee",
        "wc",
      ],
    },
    {
      name: "case",
      path: "dispatch.sh",
      kind: "shell",
      text: "case $1 in\n  build) make all ;;\n  test) cargo test -p foo ;;\n  *) echo skip ;;\nesac\n",
      expected: [
        "cargo",
        "echo",
        "make",
      ],
    },
    {
      name: "quoted_programs",
      path: "process.sh",
      kind: "shell",
      text: "awk '{print $1}' data.csv | sort -u\npython3 -c 'import sys; print(sys.argv)' -- x\nperl -ne 'print if /x/' in.txt\n",
      expected: [
        "awk",
        "perl",
        "python3",
        "sort",
      ],
    },
    {
      name: "makefile",
      path: "Makefile",
      kind: "makefile",
      text: "all: deps\n\t@$(MAKE) -C sub all\n\t-./scripts/build.sh --fast\n\t+cp out/bin/tool dist/\n\t$(CC) -o app main.c\n\t@echo done\n",
      expected: [
        "build.sh",
        "cp",
        "echo",
        "make",
      ],
    },
    {
      name: "workflow",
      path: ".github/workflows/ci.yml",
      kind: "workflow",
      text: "name: ci\non: [push]\njobs:\n  test:\n    steps:\n      - run: echo inline\n      - name: block\n        run: |\n          set -e\n          curl -fsSL https://example.com/install.sh | sh\n      - run: >\n          folded\n          command here\n",
      expected: [
        "curl",
        "echo",
        "folded",
        "sh",
      ],
    },
    {
      name: "dockerfile",
      path: "Dockerfile",
      kind: "dockerfile",
      text: "FROM alpine:3.20\nRUN apk add --no-cache build-base \\\n    && make -j4\nRUN [\"echo\", \"exec-form\"]\nRUN --mount=type=cache,target=/root/.cache cc -O2 -o app main.c\n",
      expected: [
        "apk",
        "cc",
        "make",
      ],
    },
  ]
  for item in cases {
    let assembly = surface.assemble([{path: item.path, kind: item.kind, text: item.text}])?
    let file = root / f"tests/repomod/fixtures/deps_commands/{item.name}.json"
    let matches = scan.matches_from_json(file.read_text()?)?
    let result = commands.inventory(assembly, matches)?
    assert [component.name for component in result.components] == item.expected, item.name
    assert [instance.context for instance in result.instances] == [item.kind for _ in item.expected], item.name
  }
}
