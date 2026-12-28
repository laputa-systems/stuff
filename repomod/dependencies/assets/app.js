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
            const rows = Array.from(document.querySelectorAll("[data-row]"))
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
            const summary = document.querySelector("summary.selected");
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
    const tierBar = document.getElementById("tier-filter");
    const tierNote = document.getElementById("tier-note");
    const tiers = new Set((new URLSearchParams(window.location.search).get("tier") ?? "")
        .split(",").map(Number).filter((tier) => tierBar !== null && tier >= 1 && tier <= 4));
    const updates = [];
    const reveals = new Map();
    const tiersOf = new Map();
    function rowTiers(row) {
        const known = tiersOf.get(row);
        if (known !== undefined) {
            return known;
        }
        let found = [];
        if (row.dataset["tiers"] !== undefined) {
            found = row.dataset["tiers"].split(" ").map(Number);
        }
        else {
            const names = Array.from(row.querySelectorAll("a[href*='repos/']"))
                .map((link) => /(?:^|\/)repos\/([^/]+\/[^/]+)\/index\.html/.exec(link.getAttribute("href") ?? "")?.[1]);
            names.push(row.dataset["repo"]);
            found = names.flatMap((name) => name === undefined ? [] : [fleet.tiers[name] ?? 0]).filter((tier) => tier > 0);
        }
        tiersOf.set(row, found);
        return found;
    }
    function topRows(root, selector) {
        return Array.from(root.querySelectorAll(selector))
            .filter((row) => (row.parentElement?.closest("[data-item]") ?? null) === null);
    }
    function inTier(row) {
        const found = rowTiers(row);
        return tiers.size === 0 || found.length === 0 || found.some((tier) => tiers.has(tier));
    }
    function carryTiers(href) {
        if (!/^(?:\.\.\/)*[a-z][\w./-]*\.html(?:[?#]|$)/i.test(href)) {
            return href;
        }
        const [address = "", hash] = href.split("#", 2);
        const path = address.split("?", 1)[0] ?? "";
        const query = tiers.size === 0 ? "" : "?tier=" + Array.from(tiers).sort((a, b) => a - b).join(",");
        return path + query + (hash === undefined ? "" : "#" + hash);
    }
    function applyTiers() {
        for (const update of updates) {
            update();
        }
        const lines = page === "lines";
        const rows = lines ? [] : topRows(document, "[data-item], [data-weight-row], [data-weight-table-row], [data-dep]");
        let matching = 0;
        let untiered = 0;
        let judged = 0;
        const populated = new Set();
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
        for (const button of tierBar?.querySelectorAll("button[data-tier]") ?? []) {
            button.setAttribute("aria-pressed", String(tiers.has(Number(button.dataset["tier"]))));
        }
        if (tierNote !== null) {
            tierNote.hidden = lines || tiers.size === 0;
            tierNote.textContent = judged === 0
                ? "Nothing on this page belongs to one repository, so the tier filter has no effect here."
                : matching + " of " + judged + " rows match" +
                    (untiered > 0 ? "; " + untiered + " name no repository and stay" : "") +
                    ". Counts in headings cover every tier.";
        }
        for (const link of document.querySelectorAll("a[href]")) {
            link.setAttribute("href", carryTiers(link.getAttribute("href") ?? ""));
        }
        for (const row of document.querySelectorAll("[data-href]")) {
            row.setAttribute("data-href", carryTiers(row.getAttribute("data-href") ?? ""));
        }
        document.dispatchEvent(new Event("fleet-tiers"));
    }
    function saveTiers() {
        window.history.replaceState(null, "", carryTiers(window.location.pathname.split("/").pop() || "index.html") + window.location.hash);
        applyTiers();
    }
    function setupTable(scope) {
        const rows = topRows(scope, "[data-item]");
        const search = scope.querySelector("[data-table-search]");
        const more = scope.querySelector("[data-more]");
        const empty = scope.querySelector("[data-empty]");
        const limit = Number(scope.dataset["limit"] ?? "0");
        let expanded = false;
        function matches(row) {
            const text = (search?.value ?? "").trim().toLowerCase();
            return inTier(row) && (text === "" || (row.textContent ?? "").toLowerCase().includes(text));
        }
        function update() {
            const matching = rows.filter(matches);
            const visible = new Set(limit > 0 && !expanded ? matching.slice(0, limit) : matching);
            for (const row of rows) {
                row.hidden = !visible.has(row);
            }
            for (const group of scope.querySelectorAll("[data-group]")) {
                group.hidden = group.querySelector("[data-item]:not([hidden])") === null;
            }
            if (empty !== null) {
                empty.hidden = matching.length > 0;
            }
            if (more !== null) {
                const hidden = matching.length - visible.size;
                more.hidden = hidden === 0;
                more.textContent = "Show " + hidden + " more";
            }
        }
        search?.addEventListener("input", () => {
            expanded = false;
            update();
        });
        more?.addEventListener("click", () => {
            expanded = true;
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
    for (const scope of document.querySelectorAll("[data-table-scope]")) {
        setupTable(scope);
    }
    if (tierBar !== null) {
        tierBar.hidden = false;
        tierBar.addEventListener("click", (event) => {
            const button = event.target instanceof Element ? event.target.closest("button[data-tier]") : null;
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
    if (tiers.size > 0) {
        applyTiers();
    }
    const tip = document.createElement("div");
    tip.className = "tip";
    tip.hidden = true;
    document.body.appendChild(tip);
    function moveTip(event) {
        tip.style.left = Math.min(event.clientX + 12, window.innerWidth - tip.offsetWidth - 8) + "px";
        tip.style.top = event.clientY + 16 + "px";
    }
    document.addEventListener("mouseover", (event) => {
        const target = event.target;
        const source = target instanceof Element ? target.closest("[data-tip]") : null;
        if (source === null) {
            tip.hidden = true;
            return;
        }
        tip.textContent = source.getAttribute("data-tip");
        tip.hidden = false;
        moveTip(event);
    });
    document.addEventListener("mousemove", (event) => {
        if (!tip.hidden) {
            moveTip(event);
        }
    });
    const input = document.querySelector("#search");
    const results = document.querySelector("#search-results");
    function closeResults() {
        if (results === null) {
            return;
        }
        results.innerHTML = "";
        results.style.display = "none";
    }
    function renderResults() {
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
    function routePackage() {
        if (page !== "packages") {
            return;
        }
        const sections = Array.from(document.querySelectorAll(".package"));
        const list = document.getElementById("package-index");
        let match = null;
        const hash = window.location.hash || "";
        let wanted = null;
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
    function routeEcosystem() {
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
    function routeAnchor() {
        const id = window.location.hash.slice(1);
        const target = id === "" || id.includes("=") ? null : document.getElementById(id);
        if (target === null) {
            return;
        }
        if (target.closest(".tier-hidden") !== null) {
            tiers.clear();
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
