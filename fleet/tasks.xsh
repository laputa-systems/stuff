use task_runner

let root = process.script_path()?.resolve()?.parent().parent()

let catalog = task_runner.Catalog(
  steps: [
    task_runner.Step(name: "clippy", needs: [], resources: ["cargo-target"], effects: [.Write],
                     action: .Argv(["cargo", "clippy", "--locked", "--all-targets", "--", "-D", "warnings"])),
    task_runner.Step(name: "repomod-ruff", needs: [], resources: ["uv-environment"], effects: [.Write, .Network],
                     action: .Argv(["uv", "run", "--group", "dev", "--quiet", "ruff", "check", "repomod", "tests/repomod", "bench"])),
    task_runner.Step(name: "repomod-ty", needs: ["repomod-ruff"], resources: ["uv-environment"], effects: [.Write, .Network],
                     action: .Argv(["uv", "run", "--group", "dev", "--quiet", "ty", "check"])),
    task_runner.Step(name: "ts-install", needs: [], resources: ["worker-dependencies"], effects: [.Write, .Network],
                     action: .Argv(["pnpm", "--dir", "crates/stuff-worker", "install", "--frozen-lockfile"])),
    task_runner.Step(name: "ts-lint-run", needs: ["ts-install"], resources: ["worker-dependencies"], effects: [.Write],
                     action: .Argv(["pnpm", "--dir", "crates/stuff-worker", "run", "lint"])),
  ],
  tasks: [
    task_runner.Task(name: "clippy", summary: "lint the Rust workspace with warnings denied", targets: ["clippy"]),
    task_runner.Task(name: "repomod-lint", summary: "ruff check, then ty check", targets: ["repomod-ty"]),
    task_runner.Task(name: "ts-lint", summary: "install the Worker dependencies, then lint the Worker TypeScript", targets: ["ts-lint-run"]),
    task_runner.Task(name: "lint", summary: "clippy, repomod-lint and ts-lint", targets: ["clippy", "repomod-ty", "ts-lint-run"]),
  ],
)

let interrupted = fs.temp_sibling(fp"{env.get_or("TMPDIR", "/tmp")?}/stuff-tasks")?
defer task_runner.reraise(interrupted)

on SIGHUP [fs, process, error] {
  interrupted.write("HUP")
  exit 129
}

on SIGINT [fs, process, error] {
  interrupted.write("INT")
  exit 130
}

on SIGQUIT [fs, process, error] {
  interrupted.write("QUIT")
  exit 131
}

on SIGTERM [fs, process, error] {
  interrupted.write("TERM")
  exit 143
}

proc apply(name: Str) {
  task_runner.execute(catalog, root, name)
}

exit task_runner.run_cli(catalog, root, args, apply)?
