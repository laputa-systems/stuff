##! Shared links for the dependency dashboard.

use dependency_model as model
use dependency_ui as ui

## URL fragment for a package search.
export pure fragment(purl: Str) -> Str { model.quote(purl, false) }

## URL fragment retaining the separator in an owner/repository name.
export pure repository_fragment(name: Str) -> Str { model.quote(name, true) }

## Link to a repository page from a dashboard page.
export pure repo_link(name: Str, prefix: Str) -> Str {
  let escaped = ui.escape(name)
  f"<a href=\"{prefix}repos/{escaped}/index.html\" class=\"mono\">{escaped}</a>"
}

## Link to a package by its full identity.
export pure package_link(purl: Str, prefix: Str, text: Str) -> Str {
  f"<a href=\"{prefix}packages.html#pkg={fragment(purl)}\" class=\"mono\">{ui.escape(text)}</a>"
}

## Shorten commit hashes and image digests for display.
export pure short_ref(version: Str) -> Str {
  if "@sha256:" in version {
    let parts = version.split("@sha256:")
    let digest = parts[1..].join("@sha256:")
    let short = if digest.count_chars() <= 12 { digest } else { digest[..12] }
    return parts[0] + "@sha256:" + short + "…"
  }

  if rx"^[0-9a-f]{40}$".matches(version) { version[..12] } else { version }
}
