##! Native operational command policy tests.

use fleet.intent
use status
use tools

test substitutes_in_policy_order [error] {
  let source = """
    version = 1
    [producers."owned/z"]
    label = "First"
    packages.apk = ["^python3-.*$"]
    [producers."owned/a"]
    label = "Second"
    packages.apk = ["python3-pip"]
    """
  let matches = tools.substitute(source, "Python3-Pip")?
  assert [item.producer for item in matches] == ["owned/z", "owned/a"]
  assert [item.matched for item in matches] == ["python3-pip", "python3-pip"]
  assert tools.substitute(source, "absent")?.is_empty()
}

test status_filters [error] {
  let clean: intent.Object = {dirty: false, ci_state: "passed"}
  let failure: intent.Object = {dirty: true, ci_state: "failed"}
  let exempt: intent.Object = failure.set("ci_exempt", true)
  assert status.matches(failure, true, true)
  assert ! status.matches(clean, true, false)
  assert ! status.matches(exempt, false, true)
}
