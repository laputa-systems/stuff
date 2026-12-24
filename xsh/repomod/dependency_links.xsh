##! Shared links for the dependency dashboard.

use dependency_model as model
use dependency_ui as ui

## URL fragment for a package search.
export pure fragment(purl: Str) -> Str { model.quote(purl, false) }

## URL fragment retaining the separator in an owner/repository name.
export pure repository_fragment(name: Str) -> Str { model.quote(name, true) }

## Link to a repository page from a dashboard page.
export pure repo_link(name: Str, prefix: Str) -> ui.Html {
  let escaped = ui.escape(name)
  ui.html("<a href=\"{}repos/{}/index.html\" class=\"mono\">{}</a>", [ui.escape(prefix), escaped, escaped])
}

## Link to a package by its full identity.
export pure package_link(purl: Str, prefix: Str, text: Str) -> ui.Html {
  ui.html(
    "<a href=\"{}packages.html#pkg={}\" class=\"mono\">{}</a>",
    [ui.escape(prefix), ui.escape(fragment(purl)), ui.escape(text)],
  )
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
