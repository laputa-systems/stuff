##! Unicode scalar decoding for escaped text.

## Decode one scalar from a nonempty character.
export pure codepoint(character: Str) -> Int {
  let encoded = bytes.from_text(character)
  let first = encoded.byte_at(0) ?? 0
  if first < 128 {
    first
  } else if first < 224 {
    (first - 192) * 64 + (encoded.byte_at(1) ?? 128) - 128
  } else if first < 240 {
    (first - 224) * 4096 + ((encoded.byte_at(1) ?? 128) - 128) * 64 + (encoded.byte_at(2) ?? 128) - 128
  } else {
    (first - 240) * 262144 + ((encoded.byte_at(1) ?? 128) - 128) * 4096 + ((encoded.byte_at(2) ?? 128) - 128) * 64
      + (encoded.byte_at(3) ?? 128) - 128
  }
}
