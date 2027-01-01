#!/bin/sh
# Layout check over the dashboard preview: renders it, serves it, and checks
# every page at 390 and 1440 px in a real browser. It fails on horizontal
# page overflow, an empty state shown beside matching rows, a panel title
# overlapping its meta, clipped headings or links, and an empty code history chart. Wide lookup tables may
# scroll inside their own region. Needs srv and agent-browser.
set -eu

port=${PORT:-8797}
root=$(cd "$(dirname "$0")/.." && pwd)
out="$root/.work/preview/layout-check"
session="stuff-layout-check-$$"

cd "$root"
TMPDIR="$root/.work/tmp" sh fleet/xsh xsh/repomod/preview.xsh --out "$out" >/dev/null
srv -p "$port" "$out" >/dev/null 2>&1 &
server=$!
trap 'kill "$server" 2>/dev/null; agent-browser --session "$session" close >/dev/null 2>&1 || true' EXIT INT TERM
sleep 1

probe='(() => {
  const found = [];
  const root = document.documentElement;
  if (root.scrollWidth > root.clientWidth + 1) found.push("page overflows to " + root.scrollWidth + "px");
  for (const empty of document.querySelectorAll("[data-empty]")) {
    const scope = empty.closest("[data-table-scope]");
    const shown = scope && [...scope.querySelectorAll("[data-item], tbody tr")].some((item) => item.offsetParent !== null);
    if (!empty.hidden && empty.offsetParent !== null && shown) found.push("empty state beside rows");
  }
  for (const head of document.querySelectorAll(".ui-panel-head")) {
    const title = head.querySelector(".ui-panel-title h2");
    const meta = head.querySelector(".ui-panel-meta");
    if (!title || !meta || meta.offsetParent === null) continue;
    const a = title.getBoundingClientRect();
    const b = meta.getBoundingClientRect();
    if (a.right > b.left + 1 && b.right > a.left + 1 && a.bottom > b.top + 1 && b.bottom > a.top + 1) {
      found.push("panel title overlaps meta: " + title.textContent.trim());
    }
  }
  for (const text of document.querySelectorAll("h1, h2, h3, a")) {
    if (text.offsetParent === null || getComputedStyle(text).overflow === "visible") continue;
    if (text.scrollWidth > text.clientWidth + 1) found.push("clipped: " + text.textContent.trim().slice(0, 40));
  }
  const chart = document.querySelector("[data-trend-chart]");
  const tierBar = document.getElementById("tier-filter");
  if (tierBar) {
    const first = tierBar.querySelector("button[data-tier=\"1\"]");
    const second = tierBar.querySelector("button[data-tier=\"2\"]");
    const third = tierBar.querySelector("button[data-tier=\"3\"]");
    const reset = tierBar.querySelector("button[data-tier-reset]");
    if (first?.getAttribute("aria-pressed") !== "true" || second?.getAttribute("aria-pressed") !== "true" ||
        third?.getAttribute("aria-pressed") !== "false") found.push("wrong default tiers");
    first.click();
    second.click();
    if (new URLSearchParams(location.search).get("tier") !== "") found.push("empty selection did not persist");
    third.click();
    if (third.getAttribute("aria-pressed") !== "true") found.push("tier 3 did not opt in");
    reset.click();
    if (first.getAttribute("aria-pressed") !== "true" || second.getAttribute("aria-pressed") !== "true" ||
        third.getAttribute("aria-pressed") !== "false" || new URLSearchParams(location.search).has("tier")) found.push("tier reset failed");
  }
  if (chart && !chart.querySelector("path")) found.push("no code history drawn");
  if (chart) {
    const headline = document.querySelector(".line-summary strong");
    const tier = document.querySelector("button[data-tier=\"2\"]");
    const third = document.querySelector("button[data-tier=\"3\"]");
    const reset = document.querySelector("button[data-tier-reset]");
    const history = document.querySelector("[data-trend-summary]");
    const before = history.textContent;
    const initial = "1,292,328 code lines in 1 repository";
    if (headline?.textContent !== initial) found.push("wrong default desktop total");
    if (document.querySelector("button[data-tier=\"1\"]")?.getAttribute("aria-pressed") !== "true" ||
        tier?.getAttribute("aria-pressed") !== "true" || third?.getAttribute("aria-pressed") !== "false") found.push("wrong default tiers");
    third.click();
    if (headline?.textContent !== "1,346,501 code lines in 3 repositories" || history.textContent === before ||
        document.querySelectorAll("#repositories [data-item]:not([hidden])").length !== 3) found.push("tier 3 did not expand Lines");
    reset.click();
    if (headline?.textContent !== initial || tier.getAttribute("aria-pressed") !== "true" || third.getAttribute("aria-pressed") !== "false") found.push("tier reset lost default desktop selection");
  }
  return found.join("; ");
})()'

count=0
failed=0
for width in 390 1440; do
  agent-browser --session "$session" set viewport "$width" 900 >/dev/null
  for file in "$out"/*.html "$out"/repos/laputa-systems/xsh/index.html; do
    page=${file#"$out"/}
    page=${page%.html}
    count=$((count + 1))
    url="http://127.0.0.1:$port/$page.html"
    if ! navigation=$(agent-browser --session "$session" open "$url" 2>&1); then
      case "$navigation" in
        *net::ERR_ABORTED*) agent-browser --session "$session" open "$url" >/dev/null ;;
        *) printf '%s\n' "$navigation" >&2; exit 1 ;;
      esac
    fi
    agent-browser --session "$session" wait --load networkidle >/dev/null
    result=$(agent-browser --session "$session" eval "$probe")
    result=$(printf '%s' "$result" | tr -d '"')
    if [ -n "$result" ]; then
      echo "$width $page: $result"
      failed=1
    fi
  done
done
[ "$failed" -eq 0 ] && echo "layout check passed: $((count / 2)) pages at 390 and 1440 px"
exit "$failed"
