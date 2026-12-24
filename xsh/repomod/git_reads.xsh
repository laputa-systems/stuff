##! What repomod's rules and inventories read from a checkout through Git.

use stdlib.git

## The full ID of the commit that origin's default branch names.
export proc default_commit(root: Path) [process, error] -> Result[Str, Error] {
  git.commit_id(root, "refs/remotes/origin/HEAD")
}

## The paths git ls-files prints for these arguments. One that is not UTF-8 fails the listing, so a rule
## never passes a checkout without having seen every name.
export proc listed(root: Path, args: List[Str] = []) [process, error] -> Result[List[Str], Error] {
  let names = git.files(root, args)?
  fail f"git ls-files returned a path that is not UTF-8: {names.undecodable[0].decode_lossy()}" unless names.undecodable.is_empty()
  Ok(names.paths)
}
