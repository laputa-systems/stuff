use observers

test tickets_need_word_boundaries [error] {
  let found = observers.tickets("USR-115 and (STUFF-2), xUSR-1, USR-3x, A_B-1, AB-1-CD-2, _ZZ-4 PR-77.")?
  assert found == ["USR-115", "STUFF-2", "AB-1", "CD-2", "PR-77"]
  assert observers.tickets("no tickets here")?.is_empty()
}
