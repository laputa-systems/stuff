##! Decode external tool output for policy diagnostics.

## Replace invalid UTF-8 sequences while retaining valid text.
export pure lossy(input: Bytes) -> Str {
  if let Ok(text) = input.utf8() { return text }
  var result = ""
  var offset = 0
  while offset < input.len() {
    let first = input.byte_at(offset) ?? 0
    let count = if first < 128 {
      1
    } else if first >= 194 and first <= 223 {
      2
    } else if first >= 224 and first <= 239 {
      3
    } else if first >= 240 and first <= 244 {
      4
    } else {
      0
    }
    if count == 0 {
      result += "�"
      offset += 1
      continue
    }

    var end = offset + 1
    while end < input.len() and end < offset + count {
      let current = input.byte_at(end) ?? 0
      break when current < 128 or current > 191
      if end == offset + 1 and ((first == 224 and current < 160) or (first == 237 and current >= 160) or (first == 240 and current < 144) or (first == 244 and current >= 144)) {
        break
      }

      end += 1
    }

    if end == offset + count {
      result += input[offset..end].utf8() ?? "�"
    } else {
      result += "�"
    }

    offset = end
  }

  result
}
