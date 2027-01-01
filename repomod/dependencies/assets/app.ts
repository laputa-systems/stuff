"use strict";

(() => {
    const page = document.body.getAttribute("data-page") ?? "";
    const prefix = document.body.getAttribute("data-prefix") ?? "";
    const current = document.querySelector(".ui-side-nav a[aria-current]");
    const strip = current?.closest(".ui-side-body");
    if (current instanceof HTMLElement && strip instanceof HTMLElement && strip.scrollWidth > strip.clientWidth) {
        strip.scrollLeft = current.offsetLeft - (strip.clientWidth - current.offsetWidth) / 2;
    }
    document.addEventListener("keydown", (event) => {
        if (card.open) return;
        const target = event.target;
        const typing = target instanceof HTMLElement &&
            (target.tagName === "INPUT" || target.tagName === "TEXTAREA" || target.isContentEditable);
        if (event.key === "/" && !typing) {
            const search = document.getElementById("search");
            if (search !== null) {
                event.preventDefault();
                search.focus();
            }
            return;
        }
        if (typing) {
            return;
        }
        if (event.key === "j" || event.key === "k") {
            const rows = Array.from(document.querySelectorAll<HTMLElement>("[data-row]"))
                .filter((row) => row.offsetParent !== null);
            if (rows.length === 0) {
                return;
            }
            event.preventDefault();
            const index = rows.findIndex((row) => row.classList.contains("selected"));
            const next = index < 0 ? 0 : event.key === "j" ? Math.min(rows.length - 1, index + 1) : Math.max(0, index - 1);
            for (const row of rows) {
                row.classList.remove("selected");
            }
            const selected = rows[next];
            if (selected === undefined) {
                return;
            }
            selected.classList.add("selected");
            selected.scrollIntoView({ block: "nearest" });
        }
        if (event.key === "Enter" && !(target instanceof HTMLElement && target.closest("a, button, summary:not(.selected)") !== null)) {
            const summary = document.querySelector<HTMLElement>("summary.selected");
            if (summary !== null) {
                event.preventDefault();
                summary.click();
                return;
            }
            const selected = document.querySelector(".selected[data-href]");
            if (selected !== null) {
                const href = selected.getAttribute("data-href");
                if (href !== null) {
                    window.location.href = href;
                }
            }
        }
    });
    document.addEventListener("click", (event) => {
        const target = event.target;
        if (!(target instanceof Element)) {
            return;
        }
        const button = target.closest("[data-copy]");
        if (button === null) {
            return;
        }
        const value = button.getAttribute("data-copy") ?? "";
        const clipboard = navigator.clipboard;
        if (clipboard === undefined) {
            return;
        }
        void clipboard.writeText(value).then(() => {
            button.setAttribute("data-copied", "1");
            button.textContent = "copied";
            window.setTimeout(() => {
                button.removeAttribute("data-copied");
                button.textContent = "copy";
            }, 1200);
        }, () => undefined);
    });
    const fleet = window.fleetIndex ?? { tiers: {}, entries: [] };
    function linkTo(label: string, href: string): HTMLAnchorElement {
        const link = document.createElement("a");
        link.href = href;
        link.textContent = label;
        return link;
    }

    const heading = document.querySelector(".ui-page-header");
    const name = heading?.querySelector("h1")?.textContent;
    if (page === "repository" && name && Object.hasOwn(fleet.tiers, name)) {
        const url = "https://github.com/" + name;
        heading?.append(linkTo("GitHub ↗", url), linkTo("Issues ↗", url + "/issues"),
            linkTo("Pull requests ↗", url + "/pulls"), linkTo("Actions ↗", url + "/actions"));
    }
    for (const section of document.querySelectorAll<HTMLElement>("main section[id]")) {
        const title = section.querySelector(":scope > .ui-panel-head h2, :scope > .group-head h2");
        if (!title || title.querySelector("a")) continue;
        const anchor = linkTo("", "#" + section.id);
        anchor.append(...title.childNodes);
        title.append(anchor);
    }
    for (const label of document.querySelectorAll<HTMLElement>(".record[id^=campaign-] .record-id")) {
        const record = label.closest("details");
        if (record) label.replaceChildren(linkTo(label.textContent ?? "", "#" + record.id));
    }
    for (const link of document.querySelectorAll<HTMLAnchorElement>("main a[href*='repos/'][href*='/index.html']")) {
        const repo = link.pathname.match(/\/repos\/([\w.-]+\/[\w.-]+)\/index\.html$/)?.[1];
        if (!repo || !Object.hasOwn(fleet.tiers, repo) || link.closest(".package, .card, .tile, .line-forks")) continue;
        const github = linkTo("↗", "https://github.com/" + repo);
        github.className = "github-link";
        github.setAttribute("aria-label", "Open " + repo + " on GitHub");
        github.dataset["tip"] = "GitHub · " + repo;
        if (link.matches(".bar-link")) link.parentElement?.classList.add("repo-bar");
        link.after(github);
    }

    const card = document.createElement("dialog");
    card.className = "object-card";
    document.body.append(card);
    card.addEventListener("click", (event) => {
        if (event.target === card || (event.target instanceof Element && event.target.closest("a"))) card.close();
    });
    card.addEventListener("close", () => card.replaceChildren());
    const documents = new Map<string, Promise<Document>>();
    async function objectDocument(url: URL): Promise<Document> {
        if (url.pathname === location.pathname) return document;
        let pending = documents.get(url.pathname);
        if (!pending) {
            pending = fetch(url.pathname, { redirect: "error" }).then(async (response) => {
                if (!response.ok) throw new Error(response.statusText);
                return new DOMParser().parseFromString(await response.text(), "text/html");
            });
            documents.set(url.pathname, pending);
        }
        return pending;
    }
    async function showObject(url: URL, campaign: boolean): Promise<void> {
        const box = document.createElement("div");
        const actions = document.createElement("div");
        actions.className = "object-actions";
        const close = document.createElement("button");
        close.textContent = "Close ×";
        close.addEventListener("click", () => card.close());
        const label = campaign ? "Campaign" : "Package";
        card.setAttribute("aria-label", label);
        actions.append(linkTo("Open " + label.toLowerCase() + " page", url.href), close);
        const loading = document.createElement("p");
        loading.textContent = "Loading…";
        box.append(actions, loading);
        card.replaceChildren(box);
        card.showModal();
        const source = await objectDocument(url);
        if (!card.open || !box.isConnected) return;
        const target = campaign ? source.getElementById(url.hash.slice(1)) :
            source.querySelector(".package[data-purl=" + CSS.escape(decodeURIComponent(url.hash.slice(5))) + "]");
        if (!target) {
            loading.textContent = "No matching record in this snapshot.";
            return;
        }
        const copy = target.cloneNode(true);
        if (!(copy instanceof HTMLElement)) return;
        copy.removeAttribute("id");
        copy.hidden = false;
        copy.classList.remove("tier-hidden");
        if (copy instanceof HTMLDetailsElement) {
            copy.open = true;
            copy.querySelector("summary")?.removeAttribute("data-row");
        }
        else copy.classList.add("active");
        for (const link of copy.querySelectorAll<HTMLAnchorElement>("a[href]")) {
            link.href = new URL(link.getAttribute("href") ?? "", url).href;
        }
        loading.replaceWith(copy);
    }
    document.addEventListener("click", (event) => {
        if (event.defaultPrevented || event.button !== 0 || event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) return;
        const link = event.target instanceof Element ? event.target.closest("a") : null;
        if (!(link instanceof HTMLAnchorElement) || link.closest("dialog") || link.target || !link.hash) return;
        const url = new URL(link.href);
        const campaign = url.hash.startsWith("#campaign-");
        if (!campaign && !url.hash.startsWith("#pkg=")) return;
        const expected = new URL(prefix + (campaign ? "campaigns.html" : "packages.html"), location.href);
        if (url.origin !== expected.origin || url.pathname !== expected.pathname ||
            (location.protocol === "file:" && url.pathname !== location.pathname)) return;
        event.preventDefault();
        void showObject(url, campaign).catch(() => {
            documents.delete(url.pathname);
            if (card.open) {
                card.close();
                location.assign(url.href);
            }
        });
    });

    const tierBar = document.getElementById("tier-filter");
    const tierNote = document.getElementById("tier-note");
    const tiers = new Set((new URLSearchParams(window.location.search).get("tier") ?? "1,2")
        .split(",").filter(Boolean).map(Number).filter((tier) => tier >= 1 && tier <= 4));
    const updates: (() => void)[] = [];
    const reveals = new Map<Element, (row: HTMLElement) => void>();
    const tiersOf = new Map<HTMLElement, number[]>();
    function rowTiers(row: HTMLElement): number[] {
        const known = tiersOf.get(row);
        if (known !== undefined) {
            return known;
        }
        let found: number[] = [];
        if (row.dataset["tiers"] !== undefined) {
            found = row.dataset["tiers"].split(" ").map(Number);
        }
        else {
            const names = Array.from(row.querySelectorAll<HTMLAnchorElement>("a[href*='repos/']"))
                .map((link) => /(?:^|\/)repos\/([^/]+\/[^/]+)\/index\.html/.exec(link.getAttribute("href") ?? "")?.[1]);
            names.push(row.dataset["repo"]);
            found = names.flatMap((name) => name === undefined ? [] : [fleet.tiers[name] ?? 0]).filter((tier) => tier > 0);
        }
        tiersOf.set(row, found);
        return found;
    }
    function topRows(root: ParentNode, selector: string): HTMLElement[] {
        return Array.from(root.querySelectorAll<HTMLElement>(selector))
            .filter((row) => (row.parentElement?.closest("[data-item]") ?? null) === null);
    }
    function inTier(row: HTMLElement): boolean {
        const found = rowTiers(row);
        return tierBar === null || found.length === 0 || found.some((tier) => tiers.has(tier));
    }
    function carryTiers(href: string): string {
        if (!/^(?:\.\.\/)*[a-z][\w./-]*\.html(?:[?#]|$)/i.test(href)) {
            return href;
        }
        const [address = "", hash] = href.split("#", 2);
        const [path = "", search = ""] = address.split("?", 2);
        const params = new URLSearchParams(search);
        const selected = Array.from(tiers).sort((a, b) => a - b).join(",");
        if (selected === "1,2") params.delete("tier");
        else params.set("tier", selected);
        const query = params.size === 0 ? "" : "?" + params.toString();
        return path + query + (hash === undefined ? "" : "#" + hash);
    }
    function applyTiers(): void {
        for (const update of updates) {
            update();
        }
        const lines = page === "lines";
        const rows = lines ? [] : topRows(document, "[data-item], [data-weight-row], [data-weight-table-row], [data-dep]");
        let matching = 0;
        let untiered = 0;
        let judged = 0;
        const populated = new Set<Element | null>();
        for (const row of rows) {
            const known = rowTiers(row).length > 0;
            const kept = inTier(row);
            row.classList.toggle("tier-hidden", !kept);
            if (kept) {
                populated.add(row.parentElement);
            }
            judged += known ? 1 : 0;
            matching += known && kept ? 1 : 0;
            untiered += known ? 0 : 1;
        }
        for (const list of new Set(rows.map((row) => row.parentElement))) {
            list?.classList.toggle("tier-empty", !populated.has(list) && list.closest("[data-table-scope]") === null);
        }
        for (const button of tierBar?.querySelectorAll<HTMLButtonElement>("button[data-tier]") ?? []) {
            button.setAttribute("aria-pressed", String(tiers.has(Number(button.dataset["tier"]))));
        }
        if (tierNote !== null) {
            tierNote.hidden = false;
            tierNote.textContent = lines ? "Line totals and charts reflect the selected tiers." : judged === 0
                ? "Nothing on this page belongs to one repository, so the tier filter has no effect here."
                : matching + " of " + judged + " rows match" +
                    (untiered > 0 ? "; " + untiered + " name no repository and stay" : "") +
                    ". Counts in headings cover every tier.";
        }
        for (const link of document.querySelectorAll<HTMLAnchorElement>("a[href]")) {
            link.setAttribute("href", carryTiers(link.getAttribute("href") ?? ""));
        }
        for (const row of document.querySelectorAll<HTMLElement>("[data-href]")) {
            row.setAttribute("data-href", carryTiers(row.getAttribute("data-href") ?? ""));
        }
        document.dispatchEvent(new Event("fleet-tiers"));
    }
    function saveTiers(): void {
        window.history.replaceState(null, "", carryTiers((window.location.pathname.split("/").pop() || "index.html") + window.location.search) + window.location.hash);
        applyTiers();
    }
    for (const table of document.querySelectorAll<HTMLTableElement>(".ui-data-table")) {
        const body = table.tBodies[0];
        if (!body || body.rows.length < 3) continue;
        for (const header of table.querySelectorAll<HTMLTableCellElement>("th.numeric")) {
            const values = new Map<HTMLTableCellElement, number>();
            let maximum = 0;
            for (const row of body.rows) {
                const cell = row.cells[header.cellIndex];
                const text = cell?.textContent?.trim() ?? "";
                if (!cell || cell.childElementCount || !/^(?:\d+|\d{1,3}(?:,\d{3})+)$/.test(text)) continue;
                const value = Number(text.replaceAll(",", ""));
                maximum = Math.max(maximum, value);
                values.set(cell, value);
            }
            if (maximum === 0 || values.size < 3) continue;
            for (const [cell, value] of values) {
                cell.classList.add("cell-meter");
                cell.style.setProperty("--share", (100 * value / maximum) + "%");
            }
        }
    }

    function setupTable(scope: HTMLElement): void {
        const rows = topRows(scope, "[data-item]");
        const search = scope.querySelector<HTMLInputElement>("[data-table-search]");
        let more = scope.querySelector<HTMLElement>("[data-more]");
        const empty = scope.querySelector<HTMLElement>("[data-empty]");
        const limit = Math.min(12, Number(scope.dataset["limit"] ?? "12"));
        if (!more && rows.length > limit) {
            more = document.createElement("button");
            more.className = "list-more";
            more.setAttribute("data-more", "");
            scope.append(more);
        }
        let expanded = false;
        function matches(row: HTMLElement): boolean {
            const text = (search?.value ?? "").trim().toLowerCase();
            return inTier(row) && (text === "" || (row.textContent ?? "").toLowerCase().includes(text));
        }
        function update(): void {
            const matching = rows.filter(matches);
            const visible = new Set(limit > 0 && !expanded ? matching.slice(0, limit) : matching);
            for (const row of rows) {
                row.hidden = !visible.has(row);
            }
            for (const group of scope.querySelectorAll<HTMLElement>("[data-group]")) {
                group.hidden = group.querySelector("[data-item]:not([hidden])") === null;
            }
            if (empty !== null) {
                empty.hidden = matching.length > 0;
            }
            if (more !== null) {
                const hidden = matching.length - visible.size;
                more.hidden = matching.length <= limit;
                more.textContent = expanded ? "Show fewer" : "Show " + hidden + " more";
                more.setAttribute("aria-expanded", String(expanded));
            }
        }
        search?.addEventListener("input", () => {
            expanded = false;
            update();
        });
        more?.addEventListener("click", () => {
            expanded = !expanded;
            update();
        });
        updates.push(update);
        reveals.set(scope, (row) => {
            if (row.hidden) {
                expanded = true;
                if (search !== null) {
                    search.value = "";
                }
                update();
            }
        });
        update();
    }
    for (const scope of document.querySelectorAll<HTMLElement>("[data-table-scope]")) {
        setupTable(scope);
    }
    if (tierBar !== null) {
        tierBar.hidden = false;
        tierBar.addEventListener("click", (event) => {
            if (event.target instanceof Element && event.target.closest("button[data-tier-reset]")) {
                tiers.clear();
                tiers.add(1);
                tiers.add(2);
                saveTiers();
                return;
            }
            const button = event.target instanceof Element ? event.target.closest<HTMLButtonElement>("button[data-tier]") : null;
            if (button === null) {
                return;
            }
            const tier = Number(button.dataset["tier"]);
            if (!tiers.delete(tier)) {
                tiers.add(tier);
            }
            saveTiers();
        });
    }
    if (tierBar !== null) {
        applyTiers();
    }
    const tip = document.createElement("div");
    tip.className = "tip";
    tip.hidden = true;
    document.body.appendChild(tip);
    const explanations = [
        "p.focus", "#trend .trend > p.note:not([data-trend-gaps])", "#prerequisites p.note",
        "#pipelines .ui-panel-meta", "[data-page=eras] p.note", "[data-page=stack] p.note",
        "[data-page=alignment] .page-sub", "[data-page=explore] .page-sub",
        "[data-page=convergence] .page-sub", "[data-page=eras] .page-sub",
    ];
    for (const note of document.querySelectorAll<HTMLElement>(explanations.join(","))) {
        const prose = note.textContent?.trim() ?? "";
        if (!prose || note.hidden || note.id || note.closest("[data-item]")) continue;
        const title = note.matches(".page-sub, .focus") ? heading : note.closest(".ui-panel")?.querySelector(".ui-panel-title");
        if (!title || title.closest("summary")) continue;
        const info = document.createElement("button");
        info.className = "help-tip";
        info.textContent = "ⓘ";
        info.dataset["tip"] = prose;
        info.setAttribute("aria-label", prose);
        title.append(info, ...note.querySelectorAll("a"));
        note.remove();
    }
    function positionTip(x: number, y: number): void {
        tip.style.left = Math.max(8, Math.min(x + 12, window.innerWidth - tip.offsetWidth - 8)) + "px";
        tip.style.top = (y + 16 + tip.offsetHeight < innerHeight ? y + 16 : Math.max(8, y - tip.offsetHeight - 12)) + "px";
    }
    document.addEventListener("focusin", (event) => {
        if (!(event.target instanceof HTMLElement) || !event.target.matches(".help-tip")) return;
        const rect = event.target.getBoundingClientRect();
        tip.textContent = event.target.dataset["tip"] ?? "";
        tip.hidden = false;
        positionTip(rect.left, rect.bottom);
    });
    document.addEventListener("scroll", () => { tip.hidden = true; }, true);
    document.addEventListener("focusout", () => { tip.hidden = true; });
    document.addEventListener("keydown", (event) => { if (event.key === "Escape") tip.hidden = true; });
    document.addEventListener("mouseover", (event) => {
        const target = event.target;
        const source = target instanceof Element ? target.closest("[data-tip]") : null;
        if (source === null) {
            tip.hidden = true;
            return;
        }
        tip.textContent = source.getAttribute("data-tip");
        tip.hidden = false;
        positionTip(event.clientX, event.clientY);
    });
    document.addEventListener("mousemove", (event) => {
        if (!tip.hidden) {
            positionTip(event.clientX, event.clientY);
        }
    });
    const input = document.querySelector<HTMLInputElement>("#search");
    const results = document.querySelector<HTMLDivElement>("#search-results");
    function closeResults(): void {
        if (results === null) {
            return;
        }
        results.innerHTML = "";
        results.style.display = "none";
    }
    function renderResults(): void {
        if (input === null || results === null) {
            return;
        }
        const search = window.searchDeps;
        if (typeof search !== "function") {
            return;
        }
        const found = search(input.value);
        const wanted = input.value.trim().toLowerCase();
        const places = wanted === "" ? [] : fleet.entries
            .filter((entry) => entry.label.toLowerCase().includes(wanted)).slice(0, 8);
        results.innerHTML = "";
        if (found.length === 0 && places.length === 0) {
            closeResults();
            return;
        }
        for (const entry of places) {
            const link = document.createElement("a");
            link.href = entry.href.startsWith("https://") ? entry.href : carryTiers(prefix + entry.href);
            link.textContent = entry.label;
            const meta = document.createElement("span");
            meta.className = "meta";
            meta.textContent = "  " + entry.kind;
            link.appendChild(meta);
            const row = document.createElement("div");
            row.appendChild(link);
            results.appendChild(row);
        }
        for (const entry of found) {
            const row = document.createElement("div");
            const link = document.createElement("a");
            link.href = carryTiers(prefix + "packages.html#pkg=" + encodeURIComponent(entry.purl));
            link.textContent = entry.label + " @ " + entry.ecosystem;
            const meta = document.createElement("span");
            meta.className = "meta";
            meta.textContent = "  " + entry.purl;
            link.appendChild(meta);
            row.appendChild(link);
            results.appendChild(row);
        }
        results.style.display = "block";
    }
    if (input !== null) {
        input.addEventListener("input", renderResults);
        input.addEventListener("focus", renderResults);
        document.addEventListener("click", (event) => {
            const target = event.target;
            if (target === input) {
                return;
            }
            if (results !== null && target instanceof Node && results.contains(target)) {
                return;
            }
            closeResults();
        });
    }
    function routePackage(): void {
        if (page !== "packages") {
            return;
        }
        const sections = Array.from(document.querySelectorAll<HTMLElement>(".package"));
        const list = document.getElementById("package-index");
        let match: HTMLElement | null = null;
        const hash = window.location.hash || "";
        let wanted: string | null = null;
        if (hash.startsWith("#pkg=")) {
            try {
                wanted = decodeURIComponent(hash.slice(5));
            }
            catch {
                wanted = null;
            }
        }
        for (const section of sections) {
            const active = wanted !== null && section.getAttribute("data-purl") === wanted;
            section.classList.toggle("active", active);
            if (active) {
                match = section;
            }
        }
        if (list !== null) {
            list.style.display = match !== null ? "none" : "";
        }
        if (match !== null) {
            match.scrollIntoView({ block: "start" });
        }
    }
    function routeEcosystem(): void {
        if (page !== "world") {
            return;
        }
        const hash = window.location.hash || "";
        if (!hash.startsWith("#ecosystem-")) {
            return;
        }
        const target = document.getElementById(hash.slice(1));
        if (target instanceof HTMLDetailsElement) {
            target.open = true;
            target.scrollIntoView({ block: "start" });
        }
    }
    function routeAnchor(): void {
        const id = window.location.hash.slice(1);
        const target = id === "" || id.includes("=") ? null : document.getElementById(id);
        if (target === null) {
            return;
        }
        const hidden = target.closest<HTMLElement>(".tier-hidden");
        if (hidden !== null) {
            for (const tier of rowTiers(hidden)) tiers.add(tier);
            saveTiers();
        }
        const scope = target.closest("[data-table-scope]");
        if (scope !== null) {
            reveals.get(scope)?.(target);
        }
        if (target instanceof HTMLDetailsElement) {
            target.open = true;
        }
        target.scrollIntoView({ block: "start" });
    }
    window.addEventListener("hashchange", routeAnchor);
    routeAnchor();
    window.addEventListener("hashchange", routeEcosystem);
    routeEcosystem();
    window.addEventListener("hashchange", routePackage);
    routePackage();
})();
