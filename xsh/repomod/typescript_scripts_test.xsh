##! Package script parsing and source-preserving repairs.

use fleet.intent
use typescript_scripts

test commands_and_check_expansion [error] {
  assert typescript_scripts.commands("A=1 npm run lint && echo 'npm run x'; pnpm exec tsrs --noEmit")? == [
    ["A=1", "npm", "run", "lint"],
    ["echo", "npm run x"],
    ["pnpm", "exec", "tsrs", "--noEmit"],
  ]
  assert typescript_scripts.commands("echo hello#note\nnpm run test")? == [["echo", "hello", "npm", "run", "test"]]
  assert typescript_scripts.typecheck("pnpm exec tsrs --noEmit")?
  assert ! typescript_scripts.typecheck("echo tsrs --noEmit")?
  let scripts: intent.Object = {
    check: "pnpm run check:web",
    "check:web": "pnpm run lint && pnpm run typecheck && pnpm run check",
  }
  let expanded = typescript_scripts.expanded(scripts)? ?? ""
  assert typescript_scripts.check_command(expanded)?
  assert typescript_scripts.forbidden("A=1 npm run lint && echo 'npm run test'")? == [["npm", "yes"]]
}

test npm_repairs_only_script_values [error] {
  let source = "{\n  \"description\": \"npm run here\",\n  \"scripts\": {\"check\": \"npm run lint && npm run typecheck\", \"message\": \"echo 'npm run lint'\"}\n}\n"
  let expected = source.replace(
    "\"npm run lint && npm run typecheck\"",
    with: "\"pnpm run lint && pnpm run typecheck\"",
  )
  assert typescript_scripts.repair(source)? == expected
}
