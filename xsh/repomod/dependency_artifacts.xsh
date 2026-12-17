##! Discover literal artifact downloads in shell command text.

## A download URL, its command-level checksum evidence and dynamic status.
export type Artifact = {url: Str, pinned: Bool, dynamic: Bool}

## One continued command and its first source line.
export type LogicalCommand = {text: Str, line: Int}

pure lines(text: Str) -> List[Str] {
  rx"(?u)\r\n|[\n\r\x0b\x0c\x1c-\x1e\x{85}\x{2028}\x{2029}]".replace(text, with: "\n").split("\n")
}

## Join backslash-continued lines and preserve the first line number.
export pure logical_commands(text: Str) -> List[LogicalCommand] {
  var result: List[LogicalCommand] = []
  var pending = []
  var start = 1
  let rows = lines(text)
  for index, row in rows {
    break when index == rows.len() - 1 and row == ""
    if pending.is_empty() { start = index + 1 }
    let raw = rx"(?u)\s+$".replace(row, with: "")
    if raw.ends_with("\\") {
      pending += [raw[..raw.count_chars() - 1]]
      continue
    }

    pending += [raw]
    result += [LogicalCommand([part.trim() for part in pending].join(" "), start)]
    pending = []
  }

  if ! pending.is_empty() { result += [LogicalCommand([part.trim() for part in pending].join(" "), start)] }
  result
}

pure hex(value: Int) -> Bool {
  (value >= 48 and value <= 57) or (value >= 65 and value <= 70) or (value >= 97 and value <= 102)
}

pure pinned(command: Str) -> Bool {
  let hits = rx"[0-9A-Fa-f]{64}".find(command)
  let bytes = bytes.from_text(command)
  for hit in hits {
    let before = if hit.start > 0 { bytes.byte_at(hit.start - 1) ?? -1 } else { -1 }
    let after = bytes.byte_at(hit.end) ?? -1
    return true when ! hex(before) and ! hex(after)
  }

  false
}

## Return unique HTTPS URLs, excluding shell-escaped URL fragments.
export pure find_artifacts(command: Str) -> List[Artifact] {
  let delimiter = " \t\r\n\"'`\\;|&<>()[]"
  var seen: Set[Str] = set.from([])
  var index = 0
  let result: List[Artifact] = collect {
    while index < command.count_chars() {
      guard let found = command[index..].find("https://") else { break }
      let start = index + found
      var end = start
      while end < command.count_chars() and command[end..end + 1] not in delimiter { end += 1 }
      if end < command.count_chars() and command[end..end + 1] == "\\" {
        index = end
        continue
      }

      var url = command[start..end]
      while url != "" and url[-1..] in [".", ",", ":"] { url = url[..url.count_chars() - 1] }
      if url != "" and url not in seen {
        seen = seen.add(url)
        yield Artifact(url:, pinned: pinned(command), dynamic: "$" in url)
      }

      index = if end > start { end } else { start + 1 }
    }
  }
  result
}
