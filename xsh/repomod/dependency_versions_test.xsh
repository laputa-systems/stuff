##! Python version ordering and specifier semantics.

use dependency_versions

test ordered_versions {
  let items = ["1.0.dev1", "1.0a1", "1.0b1", "1.0rc1", "1.0", "1.0+local", "1.0.post1", "1!0.1"]
  for index in range(items.len() - 1) { assert dependency_versions.order(items[index], items[index + 1]) == -1 }
  assert dependency_versions.order("1.0", "1.0.0") == 0
  assert dependency_versions.order("bad", "1.0") == null
}

test specifiers {
  assert dependency_versions.satisfies("1.4.9", "~=1.4.5")?
  assert !dependency_versions.satisfies("1.5", "~=1.4.5")?
  assert dependency_versions.satisfies("1.2.3", "==1.2.*")?
  assert !dependency_versions.satisfies("1.3", "==1.2.*")?
  assert dependency_versions.satisfies("1.2+linux", "==1.2")?
  assert !dependency_versions.satisfies("1.2.post1", ">1.2")?
  assert !dependency_versions.satisfies("1.2rc1", "<1.2")?
  assert !dependency_versions.satisfies("bad", ">=1")?
  assert dependency_versions.satisfies("bad", "===bad")?
  assert !dependency_versions.satisfies("other", "===bad")?
  assert dependency_versions.satisfies("bad", "")?
}
