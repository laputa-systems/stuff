##! Read fleet/policy/language-policy.toml: role exceptions for the inventory and the migrated
##! surfaces the legacy-scripting rule enforces.

use fleet.intent
use language_class as class

## A repository, or paths of one, that is XSH-first. The scripting present at the baseline commit may
## remain until it is ported; an empty baseline allows none.
export type Surface = {repository: Str, paths: List[Str], baseline: Str, reason: Str}

## The reviewed disposition of a Rust file, or unknown when unreviewed.
export enum RustKind: Str { Native = "native", Transitional = "transitional", Oracle = "oracle", Generated = "generated", Unknown = "unknown" }
## An exact Rust source path and its disposition.
export type RustDisposition = {repository: Str, path: Str, disposition: RustKind, reason: Str}
## The language policy.
export type Policy = {exceptions: List[class.Exception], migrated: List[Surface], rust_dispositions: List[RustDisposition]}

type RawException = {repository: Str, path: Str, role: Str, reason: Str}
type RawRustDisposition = {repository: Str, path: Str, disposition: Str, reason: Str}

const repository_name = rx"^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$"

## The policy beside a catalog, regardless of the calling directory.
export pure policy_file(catalog: Path) -> Path {
  catalog.parent() / "policy" / "language-policy.toml"
}

pure exception(raw: RawException) -> Result[class.Exception, Error] {
  fail f"language-policy.toml: unknown role {raw.role} for {raw.repository} {raw.path}" when class.parse_role(raw.role) == null
  fail f"language-policy.toml: {raw.repository} is not an owner/name repository" unless repository_name.matches(
    raw.repository,
  )
  fail f"language-policy.toml: the exception for {raw.repository} {raw.path} needs a reason" when raw.reason.trim() == ""
  fail f"language-policy.toml: {raw.path} is not a valid glob" unless class.valid_glob(raw.path)
  Ok(
    class.Exception(
      repository: raw.repository,
      path: raw.path,
      role: class.parse_role(raw.role) ?? .Orchestration,
      reason: raw.reason,
    ),
  )
}

## Validate and decode the policy document.
export pure parse(source: Str) -> Result[Policy, Error] {
  let document = toml.decode(source) ?? { fail f"cannot load language-policy.toml: {.message}" }
  let object = document.require(intent.Object)?
  let unknown = [item.key for item in object if item.key not in ["version", "exception", "migrated", "rust_disposition"]]
  fail f"language-policy.toml: unknown keys {unknown.join(", ")}" unless unknown.is_empty()
  fail "language-policy.toml: version must be 1" unless intent.field(object, "version") == 1
  let raw: List[RawException] = if intent.field(object, "exception") == null {
    []
  } else {
    intent.field(object, "exception").require()?
  }
  let exceptions: List[class.Exception] = [exception(item)? for item in raw]
  let migrated: List[Surface] = if intent.field(object, "migrated") == null {
    []
  } else {
    intent.field(object, "migrated").require()?
  }
  for surface in migrated {
    fail f"language-policy.toml: {surface.repository} is not an owner/name repository" unless repository_name.matches(
      surface.repository,
    )
    fail f"language-policy.toml: the migrated surface {surface.repository} needs paths" when surface.paths.is_empty()
    fail f"language-policy.toml: the migrated surface {surface.repository} needs a reason" when surface.reason.trim() == ""
    for pattern in surface.paths {
      fail f"language-policy.toml: {pattern} is not a valid glob" unless class.valid_glob(pattern)
    }
  }

  let raw_rust: List[RawRustDisposition] = if intent.field(object, "rust_disposition") == null {
    []
  } else {
    intent.field(object, "rust_disposition").require_exact()?
  }
  var seen: List[Str] = []
  var rust_dispositions: List[RustDisposition] = []
  for item in raw_rust {
    fail f"language-policy.toml: invalid repository {item.repository}" unless repository_name.matches(item.repository)
    fail f"language-policy.toml: invalid Rust path {item.path}" unless rx"^[A-Za-z0-9_.-]+(?:/[A-Za-z0-9_.-]+)*\.rs$".matches(item.path)
    fail f"language-policy.toml: invalid Rust path {item.path}" unless [part for part in item.path.split("/") if part in [".", ".."]].is_empty()
    let disposition: RustKind = match item.disposition {
      "native" => .Native,
      "transitional" => .Transitional,
      "oracle" => .Oracle,
      "generated" => .Generated,
      else => { fail f"language-policy.toml: invalid Rust disposition {item.disposition}" },
    }
    fail f"language-policy.toml: {item.repository} {item.path} needs a reason" when item.reason.trim() == ""
    let key = f"{item.repository}\0{item.path}"
    fail f"language-policy.toml: duplicate Rust disposition for {item.repository} {item.path}" when key in seen
    seen += [key]
    rust_dispositions += [{repository: item.repository, path: item.path, disposition, reason: item.reason}]
  }
  Ok(Policy(exceptions:, migrated:, rust_dispositions:))
}

## Return the explicit Rust disposition for an exact repository and source path, or unknown.
export pure rust_disposition(policy: Policy, repository: Str, path: Str) -> RustKind {
  for item in policy.rust_dispositions {
    return item.disposition when item.repository == repository and item.path == path
  }
  .Unknown
}

## Read the policy file.
export proc load(file: Path) [fs, error] -> Result[Policy, Error] {
  let source = file.read_text() ?? { fail f"cannot read language-policy.toml: {.message}" }
  parse(source)
}

## The role exceptions that apply to one repository.
export pure context(policy: Policy, repository: Str, tags: List[Str]) -> class.Context {
  class.Context(
    repository:,
    tags:,
    exceptions: [
      item
      for item in policy.exceptions
      if item.repository == repository
    ],
  )
}
