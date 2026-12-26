##! Inline Markdown and visibility redaction for fleet dashboard text.
use dependency_ui as ui

## Repository names a dashboard may print, and the owners whose other names it must withhold.
export type Visibility = {shown: Set[Str], owners: Set[Str]}

const site = "https://github.com/laputa-systems/stuff/blob/main/"

## Build a visibility rule from the repositories confirmed visible and every catalogued name.
export pure visibility(shown: List[Str], catalogued: List[Str]) -> Visibility {
  Visibility(
    shown: set.from([name.lower() for name in shown]),
    owners: set.from([name.split("/")[0].lower() for name in catalogued]),
  )
}

pure tokens(text: Str) -> List[Str] {
  let parts = rx"[^A-Za-z0-9_./@-]+".replace(text.lower(), with: " ").split(" ")
  collect {
    for part in parts {
      let segments = part.split("/")
      for index in range(segments.len() - 1) {
        let name = rx"(?:[.]git)?[.]*$".replace(segments[index + 1], with: "")
        yield segments[index] + "/" + name when name != ""
      }
    }
  }
}

## Whether text names a repository under a catalogued owner that is not confirmed visible.
export pure names_hidden(text: Str, rule: Visibility) -> Bool {
  for token in tokens(text) {
    return true when token.split("/")[0] in rule.owners and token not in rule.shown
  }

  false
}

## Replace each hidden repository name, and any URL that contains one, before text is rendered.
export pure redact(text: Str, rule: Visibility) -> Str {
  return text unless names_hidden(text, rule)
  var output = text
  for hit in rx"""https?://[^\s)\]>"'`]+""".find(text) {
    output = output.replace(hit.text, with: "(source not shown)") when names_hidden(hit.text, rule)
  }

  for hit in rx"[A-Za-z0-9][A-Za-z0-9-]*/[A-Za-z0-9_.-]+".find(output) {
    output = output.replace(hit.text, with: "a repository not shown") when names_hidden(hit.text, rule)
  }

  if names_hidden(output, rule) { "(text withheld: it names a repository not shown)" } else { output }
}

pure resolve(target: Str, document: Str) -> Str {
  return target when target.starts_with("https://")
  return site + document + target when target.starts_with("#")
  let fields = target.split("#")
  let base = document.split("/")
  var parts = base[..base.len() - 1]
  for part in fields[0].split("/") {
    if part == ".." {
      parts = if parts.is_empty() { parts } else { parts[..parts.len() - 1] }
    } else if part not in ["", "."] {
      parts += [part]
    }
  }

  site + parts.join("/") + (if fields.len() > 1 { "#" + fields[1..].join("#") } else { "" })
}

## Render an external link, or plain text when the address is not HTTPS.
export pure link(label: Str, url: Str) -> Str {
  return ui.escape(label) unless url.starts_with("https://")
  f"<a href=\"{ui.escape(url)}\">{ui.escape(label)}</a>"
}

## Render inline Markdown as escaped HTML, resolving links from a repository document path.
export pure inline(text: Str, document: Str) -> Str {
  let pattern = rx"`([^`]+)`|\[([^\]]+)\]\(([^)\s]+)\)|\*\*([^*]+)\*\*"
  var rest = text
  var output = ""
  while true {
    let found = pattern.captures(rest)
    break when found.is_empty()
    let pieces = rest.split(found[0])
    output += ui.escape(pieces[0])
    rest = pieces[1..].join(found[0])
    output += if found[0].starts_with("`") {
      f"<code>{ui.escape(found[1])}</code>"
    } else if found[0].starts_with("[") {
      link(found[2].replace("`", with: ""), resolve(found[3], document))
    } else {
      f"<strong>{ui.escape(found[4])}</strong>"
    }
  }

  output + ui.escape(rest)
}

## Drop Markdown markers, leaving the readable words.
export pure plain(text: Str) -> Str {
  var output = text
  while true {
    let found = rx"\[([^\]]+)\]\([^)\s]+\)".captures(output)
    break when found.is_empty()
    output = output.replace(found[0], with: found[1])
  }

  output.replace("`", with: "").replace("**", with: "")
}
