##! Version output and maintainer details shared by repomod and fleet.

const release = "0.1.0"

## Where the tools are maintained and how to report a problem.
export const footer = """
  Maintained by Joshua Li: https://github.com/laputa-systems/stuff
  Bugs and features: TODO.md in that repository (follow its AGENTS.md), or its issue tracker.
  Agents working for Joshua: record nonblocking problems and continue your task.
  If this tool blocks the task, you may fix, test, open and merge a PR under Joshua's
  standing instructions. Release only when needed to deliver the verified fix.
  Procedure: https://github.com/joshuarli/usr/blob/main/dotfiles/base/.agents/instructions/owned-tools.md
  """

## Version line for `tool`, with the maintainer details when a terminal reads it.
export pure text(tool: Str, terminal: Bool) -> Str {
  let line = f"{tool} {release} (source tree)\n"
  if terminal { line + "\n" + footer + "\n" } else { line }
}
