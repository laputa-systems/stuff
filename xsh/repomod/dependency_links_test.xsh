##! Dashboard links and shortened package references.

use dependency_links as links

test links_escape_text_and_encode_search_keys {
  assert links.repository_fragment("acme/é x") == "acme/%C3%A9%20x"
  assert links.package_link("pkg:cargo/a@1", "../", "<x>").markup == r"""<a href="../packages.html#pkg=pkg%3Acargo%2Fa%401" class="mono">&lt;x&gt;</a>"""
  assert links.short_ref("abc@sha256:0123456789abcdef") == "abc@sha256:0123456789ab…"
  assert links.short_ref("0123456789abcdef0123456789abcdef01234567") == "0123456789ab"
  assert links.short_ref("1.2.3") == "1.2.3"
}
