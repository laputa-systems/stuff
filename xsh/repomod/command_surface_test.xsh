##! Command extraction and byte-accurate source mapping.

use command_surface

test path_selection {
  for path in [
    "Makefile",
    "src/build.mk",
    "Dockerfile.dev",
    "foo.Containerfile",
    ".github/workflows/ci.yml",
    "bin/build",
    "test.sh",
  ] {
    assert command_surface.candidate_path(path), path
  }

  for path in ["vendor/Makefile", "a/testdata/run.sh", "a/node_modules/build", "src/main.rs"] {
    assert ! command_surface.candidate_path(path), path
  }

  assert command_surface.surface_file("bin/build", "#!/usr/bin/env bash\necho ok\n") != null
  assert command_surface.surface_file("bin/build", "echo ok\n") == null
  assert command_surface.surface_file("vendor/x.sh", "echo ok") == null
  assert command_surface.surface_file(".github/workflows/sub/ci.yml", "run: x") == null
}

test make_and_docker_locations [error] {
  let make = "all:\n\t@+$(MAKE) -C sub \\\n\t  all\n\t\${TOOL} -o $(OUT)\n"
  assert command_surface.located("makefile", "Makefile", make)? == [
    {text: "make -C sub  all", line: 2},
    {text: "\$MAKEVAR -o \$MAKEVAR", line: 4},
  ]
  let joined = "FLAGS = --one \\\n\t--two \\\n\t--three\nall: a \\\n\tb\n\techo made\n"
  assert command_surface.located("makefile", "Makefile", joined)? == [{text: "echo made", line: 6}]
  let docker = "FROM base\nRUN --mount=type=cache \\\n  echo hello\nRUN [\"echo\", \"ignored\"]\nrun echo end\n"
  assert command_surface.located("dockerfile", "Dockerfile", docker)? == [
    {text: "echo hello", line: 2},
    {text: "echo end", line: 5},
  ]
}

test yaml_scalars_aliases_and_locations [error] {
  let input = "jobs:\n  build:\n    steps:\n      - run: echo one\n      - run: |\n          echo two\n          make three\n      - run:\n          echo four\n"
  assert command_surface.located("workflow", "ci.yml", input)? == [
    {text: "echo one", line: 4},
    {text: "echo two\nmake three\n", line: 6},
    {text: "echo four", line: 9},
  ]
  let aliases = "x: &x {run: echo hi}\ny: *x\nz:\n  <<: *x\n  foo: yes\n"
  assert command_surface.located("workflow", "ci.yml", aliases)? == [
    {text: "echo hi", line: 1},
    {text: "echo hi", line: 1},
    {text: "echo hi", line: 1},
  ]
  let types = "a: {run: true}\nb: {run: 42}\nc: {run: yes}\nd: {run: !custom text}\ne: {run: 'true'}\nf: {run: 2026-01-01}\n"
  assert command_surface.fragments("workflow", "ci.yml", types)? == ["yes", "true"]
  assert command_surface.fragments("workflow", "ci.yml", "run: first\n\"run\": second\n")?.is_empty()
  assert command_surface.fragments("workflow", "ci.yml", "run: [broken\n")?.is_empty()
}

test assembly_uses_utf8_offsets_and_sorted_paths [error] {
  let assembled = command_surface.assemble(
    [
      {path: "z.sh", kind: "shell", text: "écho\n"},
      {path: "a.mk", kind: "makefile", text: "all:\n\techo one\n\techo two\n"},
      {path: "empty.sh", kind: "shell", text: " \n"},
    ],
  )?
  assert assembled.data == bytes.from_text("echo one\necho two\n\nécho\n\n")
  assert assembled.spans == [
    {path: "a.mk", kind: "makefile", start: 0, end: 19},
    {path: "z.sh", kind: "shell", start: 19, end: 26},
  ]
  assert assembled.marks == [{offset: 0, line: 2}, {offset: 9, line: 3}, {offset: 19, line: 1}]
}
