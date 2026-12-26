"use strict";

(() => {
    const data = window.fleetStack;
    const ties = document.getElementById("stack-ties");
    const panel = document.getElementById("stack-panel");
    const chips = Array.from(document.querySelectorAll<HTMLElement>(".stack-chip[data-repo]"));
    const map = document.querySelector<HTMLElement>(".bands");
    if (data === undefined || ties === null || panel === null || map === null) {
        return;
    }
    const { links, labels, pages } = data;
    const shown = new Set(Object.keys(labels));
    const known = new Set(pages);
    let pinned: string | null = null;

    function visibleLinks(): FleetStackLink[] {
        return links.filter((link) => shown.has(link.tie));
    }
    function short(name: string): string {
        return name.split("/").at(-1) ?? name;
    }
    function trace(name: string | null): void {
        const providers = new Set<string>();
        const consumers = new Set<string>();
        for (const link of name === null ? [] : visibleLinks()) {
            if (link.consumer === name) {
                providers.add(link.provider);
            }
            if (link.provider === name) {
                consumers.add(link.consumer);
            }
        }
        map?.classList.toggle("tracing", name !== null);
        for (const chip of chips) {
            const repo = chip.dataset["repo"] ?? "";
            chip.classList.toggle("traced", repo === name);
            chip.classList.toggle("provides", providers.has(repo));
            chip.classList.toggle("consumes", consumers.has(repo));
            if (pinned !== null && repo === pinned) {
                chip.setAttribute("aria-current", "true");
            }
            else {
                chip.removeAttribute("aria-current");
            }
        }
    }
    function group(title: string, name: string, provides: boolean): HTMLElement[] {
        const found = visibleLinks().filter((link) => (provides ? link.provider : link.consumer) === name);
        if (found.length === 0) {
            return [];
        }
        const heading = document.createElement("h4");
        heading.textContent = title;
        const list = document.createElement("ul");
        for (const link of found) {
            const item = document.createElement("li");
            const mark = document.createElement("span");
            mark.className = "tie tie-" + link.tie;
            mark.title = labels[link.tie] ?? link.tie;
            const other = document.createElement("button");
            other.type = "button";
            other.className = "stack-other";
            other.textContent = short(provides ? link.consumer : link.provider);
            other.addEventListener("click", () => pin(provides ? link.consumer : link.provider));
            const note = document.createElement("span");
            note.className = "line-detail";
            note.textContent = [labels[link.tie] ?? link.tie, ...link.products].join(" · ");
            item.append(mark, other, note);
            list.append(item);
        }
        return [heading, list];
    }
    function describe(): void {
        if (panel === null) {
            return;
        }
        panel.hidden = pinned === null;
        if (pinned === null) {
            panel.replaceChildren();
            return;
        }
        const head = document.createElement("header");
        const title = document.createElement("a");
        title.textContent = short(pinned);
        title.href = known.has(pinned) ? "repos/" + pinned + "/index.html" + window.location.search : "https://github.com/" + pinned;
        const close = document.createElement("button");
        close.type = "button";
        close.className = "ui-btn ui-btn-small";
        close.textContent = "Clear";
        close.addEventListener("click", () => pin(null));
        head.append(title, close);
        const body = [...group("Builds on", pinned, false), ...group("Used by", pinned, true)];
        if (body.length === 0) {
            const none = document.createElement("p");
            none.className = "zero";
            none.textContent = "No relationship of the kinds shown.";
            body.push(none);
        }
        panel.replaceChildren(head, ...body);
    }
    function pin(name: string | null): void {
        pinned = name;
        const hash = name === null ? "" : "#repo=" + name;
        window.history.replaceState(null, "", window.location.pathname + window.location.search + hash);
        trace(pinned);
        describe();
    }
    function readHash(): void {
        const name = /^#repo=([\w.-]+\/[\w.-]+)$/.exec(window.location.hash)?.[1] ?? null;
        pinned = name !== null && chips.some((chip) => chip.dataset["repo"] === name) ? name : null;
        trace(pinned);
        describe();
    }

    for (const chip of chips) {
        const name = chip.dataset["repo"] ?? "";
        const enter = (): void => trace(name);
        const leave = (): void => trace(pinned);
        chip.addEventListener("mouseenter", enter);
        chip.addEventListener("focus", enter);
        chip.addEventListener("mouseleave", leave);
        chip.addEventListener("blur", leave);
        chip.addEventListener("click", (event) => {
            if (event.metaKey || event.ctrlKey || event.shiftKey) {
                return;
            }
            event.preventDefault();
            pin(pinned === name ? null : name);
        });
    }
    ties.hidden = false;
    ties.addEventListener("click", (event) => {
        const button = event.target instanceof Element ? event.target.closest<HTMLButtonElement>("button[data-tie]") : null;
        const tie = button?.dataset["tie"];
        if (button === null || tie === undefined) {
            return;
        }
        if (!shown.delete(tie)) {
            shown.add(tie);
        }
        button.setAttribute("aria-pressed", String(shown.has(tie)));
        trace(pinned);
        describe();
    });
    document.addEventListener("keydown", (event) => {
        if (event.key === "Escape" && pinned !== null) {
            pin(null);
        }
    });
    window.addEventListener("hashchange", readHash);
    readHash();
})();
