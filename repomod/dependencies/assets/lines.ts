"use strict";

(() => {
    type Split = "tier" | "language" | "repository";
    interface View {
        split: Split;
        language: string;
        repository: string;
        forks: boolean;
    }
    interface Band {
        label: string;
        mark: FleetMark;
        values: number[];
        fork: boolean;
    }
    interface Chart {
        bands: Band[];
        total: number[];
        forks: number[];
        existing: number;
        existed: number[];
        begun: number[];
        unknown: string[];
    }

    const count = new Intl.NumberFormat("en-US");
    const included = new Set<string>();
    const buttons = document.querySelectorAll<HTMLButtonElement>("[data-closure]");
    const summaryBox = document.querySelector(".line-summary");
    const headline = summaryBox?.querySelector("strong");
    const detail = summaryBox?.querySelector("p");
    const breakdown = document.getElementById("languages");
    const sources = document.querySelector<HTMLElement>(".line-forks");
    const panel = document.getElementById("repositories");
    const rows = Array.from(document.querySelectorAll<HTMLElement>("[data-profile]"), (element) => ({
        name: element.dataset["repo"],
        profile: element.dataset["profile"],
        row: element.closest<HTMLElement>("[data-item]") ?? element,
        code: element.dataset["code"] ? Object.entries(JSON.parse(element.dataset["code"]) as Record<string, number>) : null,
        docs: Number(element.dataset["docs"]),
        config: Number(element.dataset["config"]),
    }));
    function closure(): "desktop" | "server" | "fleet" {
        const value = new URLSearchParams(location.hash.slice(1)).get("closure");
        return value === "server" || value === "fleet" ? value : "desktop";
    }
    function current(): void {
        if (!headline || !detail || !breakdown || !sources || !panel) return;
        const scope = closure();
        const tiers = chosenTiers();
        const languages = new Map<string, number>();
        let code = 0, docs = 0, config = 0, owned = 0, forks = 0;
        included.clear();
        for (const proof of document.querySelectorAll<HTMLElement>("[data-proof]")) {
            proof.hidden = proof.dataset["proof"] !== scope;
        }
        for (const button of buttons) {
            button.setAttribute("aria-pressed", String(button.dataset["closure"] === scope));
        }
        for (const item of rows) {
            if (!item.name) continue;
            const matches = scope === "fleet" || item.profile === "both" || item.profile === scope;
            item.row.hidden = !matches || (tiers.size > 0 && !tiers.has(window.fleetIndex?.tiers[item.name] ?? 4));
            if (item.row.hidden) {
                continue;
            }
            included.add(item.name);
            if (item.code === null) {
                forks++;
                continue;
            }
            owned++;
            docs += item.docs;
            config += item.config;
            for (const [name, lines] of item.code) {
                code += lines;
                languages.set(name, (languages.get(name) ?? 0) + lines);
            }
        }
        headline.textContent = included.size === 0 ? "No repositories match these filters."
            : count.format(code) + " code lines in " + repositories(owned);
        detail.textContent = owned === 0 ? "" :
            count.format(docs) + " docs · " + count.format(config) + " data and config";
        const ranked = Array.from(languages).sort((a, b) => b[1] - a[1]);
        const leading = ranked.slice(0, 6);
        if (ranked.length > 6) {
            leading.push(["Other", ranked.slice(6).reduce((sum, [, lines]) => sum + lines, 0)]);
        }
        const strip = document.createElement("span");
        strip.className = "fill fill-thin";
        const legend = document.createElement("span");
        legend.className = "language-key";
        for (const [name, lines] of leading) {
            const color = window.fleetLines?.languages.find((item) => item.name === name)?.mark ?? "ghost";
            const segment = document.createElement("span");
            segment.className = "seg mark-" + color;
            segment.style.flexGrow = String(lines);
            segment.dataset["tip"] = name + " · " + count.format(lines);
            strip.append(segment);
            const key = document.createElement("span");
            key.className = "mark-" + color;
            key.textContent = name + " " + count.format(lines);
            legend.append(key);
        }
        breakdown.replaceChildren(strip, legend);
        breakdown.hidden = code === 0;
        sources.hidden = forks === 0;
        panel.hidden = included.size === 0;
    }
    for (const button of buttons) {
        button.addEventListener("click", () => {
            const params = new URLSearchParams(location.hash.slice(1));
            params.set("closure", button.dataset["closure"] ?? "desktop");
            params.delete("repository");
            params.delete("language");
            location.hash = params.toString();
        });
    }
    document.addEventListener("fleet-tiers", current);
    window.addEventListener("hashchange", current);
    current();

    const found = window.fleetLines;
    const root = document.getElementById("trend");
    const plot = root?.querySelector<HTMLElement>("[data-trend-chart]") ?? null;
    const summary = root?.querySelector<HTMLElement>("[data-trend-summary]") ?? null;
    const legend = root?.querySelector<HTMLElement>("[data-trend-legend]") ?? null;
    const gaps = root?.querySelector<HTMLElement>("[data-trend-gaps]") ?? null;
    const languageSelect = root?.querySelector<HTMLSelectElement>("[data-trend-language]") ?? null;
    const repositorySelect = root?.querySelector<HTMLSelectElement>("[data-trend-repository]") ?? null;
    const forkBox = root?.querySelector<HTMLInputElement>("[data-trend-forks]") ?? null;
    if (found === undefined || root === null || plot === null || summary === null || legend === null || gaps === null ||
        languageSelect === null || repositorySelect === null || forkBox === null) {
        return;
    }
    const data = found;
    const chartArea = plot;
    const summaryLine = summary;
    const legendList = legend;
    const gapNote = gaps;
    const languageChoice = languageSelect;
    const repositoryChoice = repositorySelect;
    const forkChoice = forkBox;

    const DAY = 86400000;
    const RANKED = 6;
    const TIER_MARKS: readonly FleetMark[] = ["npm", "pypi", "go"];
    const MARKS: readonly FleetMark[] = ["npm", "cargo", "pypi", "go", "sky", "purple"];
    const SVG = "http://www.w3.org/2000/svg";
    const origin = Date.parse(data.since);
    const days = Math.round((Date.parse(data.through) - origin) / DAY) + 1;
    const compact = new Intl.NumberFormat("en-US", { notation: "compact", maximumFractionDigits: 1 });
    const dayLabel = new Intl.DateTimeFormat("en-GB", { day: "numeric", month: "short", timeZone: "UTC" });
    const byName = new Map(data.repositories.map((repo) => [repo.name, repo]));

    function dateOf(day: number): string {
        return new Date(origin + day * DAY).toISOString().slice(0, 10);
    }
    function signed(value: number): string {
        return (value > 0 ? "+" : value < 0 ? "−" : "") + count.format(Math.abs(value));
    }
    function repositories(value: number): string {
        return value + (value === 1 ? " repository" : " repositories");
    }
    function empty(): number[] {
        return Array.from({ length: days }, () => 0);
    }

    function parse(hash: string): View {
        const params = new URLSearchParams(hash.replace(/^#/, ""));
        const split = params.get("split");
        const repository = params.get("repository") ?? "";
        const repo = byName.get(repository);
        const language = params.get("language") ?? "";
        return {
            split: split === "language" || split === "repository" ? split : "tier",
            language: data.languages.some((item) => item.name === language) ? language : "",
            repository: repo === undefined ? "" : repository,
            forks: params.get("forks") === "1" || repo?.fork === true,
        };
    }
    function format(view: View): string {
        const parts = closure() === "desktop" ? [] : ["closure=" + closure()];
        if (view.split !== "tier") {
            parts.push("split=" + view.split);
        }
        if (view.language !== "") {
            parts.push("language=" + encodeURIComponent(view.language));
        }
        if (view.repository !== "") {
            parts.push("repository=" + encodeURIComponent(view.repository).replace(/%2F/g, "/"));
        }
        if (view.forks) {
            parts.push("forks=1");
        }
        return parts.join("&");
    }
    function chosenTiers(): Set<number> {
        return new Set((new URLSearchParams(window.location.search).get("tier") ?? "")
            .split(",").map(Number).filter((tier) => tier >= 1 && tier <= 4));
    }

    function each(repo: FleetLinesRepository, visit: (from: number, to: number, code: number[]) => void): void {
        repo.steps.forEach(([date, code], index) => {
            const next = repo.steps[index + 1]?.[0];
            const from = Math.max(0, Math.round((Date.parse(date) - origin) / DAY));
            const to = next === undefined ? days : Math.max(0, Math.round((Date.parse(next) - origin) / DAY));
            visit(from, Math.min(days, to), code ?? []);
        });
    }
    function series(repo: FleetLinesRepository, language: string): Map<string, number[]> {
        const result = new Map<string, number[]>();
        each(repo, (from, to, code) => {
            for (let index = 0; index + 1 < code.length; index += 2) {
                const name = data.languages[code[index] ?? -1]?.name ?? "";
                if (language !== "" && name !== language) {
                    continue;
                }
                const values = result.get(name) ?? empty();
                result.set(name, values);
                values.fill(code[index + 1] ?? 0, from, to);
            }
        });
        return result;
    }
    function add(into: number[], values: number[]): void {
        values.forEach((value, day) => {
            into[day] = (into[day] ?? 0) + value;
        });
    }

    function build(view: View): Chart {
        const total = empty();
        const forks = empty();
        const chart: Chart = { bands: [], total, forks, existing: 0, existed: empty(), begun: [], unknown: [] };
        const bands = new Map<string, Band>();
        const sizes = new Map<string, number[]>();
        function put(label: string, mark: FleetMark, values: number[]): void {
            const band = bands.get(label) ?? { label, mark, values: empty(), fork: false };
            bands.set(label, band);
            add(band.values, values);
        }
        for (const repo of data.repositories) {
            const chosen = view.repository === "" ? !repo.fork || view.forks : repo.name === view.repository;
            if (!chosen || !included.has(repo.name)) {
                continue;
            }
            if (repo.steps.some(([, code]) => code === null)) {
                chart.unknown.push(repo.name);
                continue;
            }
            const parts = series(repo, view.language);
            const sum = empty();
            for (const [name, values] of parts) {
                add(sum, values);
                if (view.split === "language" && !repo.fork) {
                    const known = sizes.get(name) ?? empty();
                    sizes.set(name, known);
                    add(known, values);
                }
            }
            if (repo.fork) {
                add(forks, sum);
                continue;
            }
            add(total, sum);
            if (view.split === "tier") {
                put("Tier " + repo.tier, TIER_MARKS[repo.tier - 1] ?? "ghost", sum);
            }
            if (view.split === "repository") {
                sizes.set(repo.name, sum);
            }
            const first = repo.steps[0]?.[0];
            if (first === undefined || !sum.some((value) => value > 0)) {
                continue;
            }
            if (Date.parse(first) > origin) {
                chart.begun.push(Math.round((Date.parse(first) - origin) / DAY));
            }
            else {
                chart.existing += 1;
                add(chart.existed, sum);
            }
        }
        const last = (values: number[]): number => values[days - 1] ?? 0;
        const ranked = Array.from(sizes).sort((a, b) => last(b[1]) - last(a[1]) || (a[0] < b[0] ? -1 : 1));
        const shown = ranked.slice(0, RANKED).map(([name]) => name);
        const claimed = new Map(view.split === "language"
            ? data.languages.flatMap(({ name, mark }) => mark !== null && shown.includes(name) ? [[name, mark] as const] : [])
            : []);
        const free = MARKS.filter((mark) => !Array.from(claimed.values()).includes(mark));
        for (const [name, values] of ranked) {
            if (shown.includes(name)) {
                put(name, claimed.get(name) ?? free.shift() ?? "ghost", values);
            }
            else {
                put(view.split === "language" ? "other languages" : "other repositories", "ghost", values);
            }
        }
        const rest = (band: Band): number => band.mark === "ghost" ? 1 : 0;
        chart.bands = Array.from(bands.values()).filter((band) => band.values.some((value) => value > 0));
        chart.bands.sort((a, b) => view.split === "tier"
            ? (a.label < b.label ? -1 : 1)
            : rest(a) - rest(b) || last(b.values) - last(a.values) || (a.label < b.label ? -1 : 1));
        if (forks.some((value) => value > 0)) {
            chart.bands.push({ label: "Forks, with their upstream's code", mark: "unknown", values: forks, fork: true });
        }
        return chart;
    }

    function node(name: string, attributes: Record<string, string | number>, text = ""): SVGElement {
        const element = document.createElementNS(SVG, name);
        for (const [key, value] of Object.entries(attributes)) {
            element.setAttribute(key, String(value));
        }
        element.textContent = text;
        return element;
    }
    function tickStep(peak: number): number {
        const raw = peak / 4;
        const power = 10 ** Math.floor(Math.log10(Math.max(raw, 1)));
        return ([1, 2, 5, 10].find((factor) => factor * power >= raw) ?? 10) * power;
    }

    let view = parse(window.location.hash);
    let chart = build(view);
    let day = days - 1;
    let mark: SVGElement | null = null;
    let place = (_day: number): number => 0;
    let left = 0;
    let span = 1;

    function draw(): void {
        const width = Math.max(260, chartArea.clientWidth);
        const height = width < 560 ? 220 : 300;
        const top = 10;
        const bottom = height - 24;
        left = 46;
        span = width - left - 10;
        place = (at) => left + (days === 1 ? span : (at / (days - 1)) * span);
        const peak = Math.max(1, ...Array.from({ length: days }, (_, at) =>
            chart.bands.reduce((sum, band) => sum + (band.values[at] ?? 0), 0)));
        const step = tickStep(peak);
        const ceiling = Math.ceil(peak / step) * step;
        const rise = (value: number): number => bottom - (value / ceiling) * (bottom - top);
        const svg = node("svg", { viewBox: "0 0 " + width + " " + height, width, height, "aria-hidden": "true" });
        const defs = node("defs", {});
        const pattern = node("pattern", { id: "trend-hatch", width: 6, height: 6, patternUnits: "userSpaceOnUse", patternTransform: "rotate(45)" });
        pattern.append(node("rect", { width: 6, height: 6, class: "tm-hatch-bg" }), node("line", { x1: 0, y1: 0, x2: 0, y2: 6, class: "tm-hatch-line" }));
        defs.append(pattern);
        svg.append(defs);
        for (let value = 0; value <= ceiling; value += step) {
            svg.append(node("line", { x1: left, x2: left + span, y1: rise(value), y2: rise(value), class: "trend-grid" }), node("text", { x: left - 6, y: rise(value) + 4, "text-anchor": "end" }, compact.format(value)));
        }
        const base = empty();
        for (const band of chart.bands) {
            const lower = base.map((value, at) => place(at).toFixed(1) + "," + rise(value).toFixed(1));
            add(base, band.values);
            const upper = base.map((value, at) => place(at).toFixed(1) + "," + rise(value).toFixed(1));
            svg.append(node("path", {
                d: "M" + upper.join("L") + "L" + lower.reverse().join("L") + "Z",
                class: "trend-band " + (band.fork ? "trend-fork" : "mark-" + band.mark),
            }));
        }
        let free = left - 1;
        for (let at = 0; at < days; at += 1) {
            const date = new Date(origin + at * DAY);
            if (date.getUTCDate() !== 1 && date.getUTCDate() !== 15) {
                continue;
            }
            const x = place(at);
            if (x < free || (width < 560 && date.getUTCDate() === 15)) {
                continue;
            }
            const anchor = x + 40 > left + span ? "end" : "start";
            svg.append(node("line", { x1: x, x2: x, y1: bottom, y2: bottom + 4, class: "trend-tick" }), node("text", { x, y: height - 6, "text-anchor": anchor }, dayLabel.format(date)));
            free = x + 48;
        }
        mark = node("line", { y1: top, y2: bottom, class: "trend-day" });
        svg.append(mark);
        chartArea.replaceChildren(svg);
        read();
    }

    function read(): void {
        mark?.setAttribute("x1", String(place(day)));
        mark?.setAttribute("x2", String(place(day)));
        const own = chart.total[day] ?? 0;
        const forked = chart.forks[day] ?? 0;
        const parts = [dateOf(day) + ": " + count.format(own) + " code lines"];
        if (view.repository !== "" && byName.get(view.repository)?.fork === true) {
            parts[0] = dateOf(day) + ": " + count.format(forked) + " code lines in a fork, its upstream's included";
        }
        else {
            if (forked > 0) {
                parts.push(count.format(forked) + " more in forks");
            }
            const existed = chart.existed[day] ?? 0;
            if (chart.existing > 0 && day > 0) {
                parts.push(signed(existed - (chart.existed[0] ?? 0)) + " since " + data.since + " in " + repositories(chart.existing) + " that existed then");
            }
            const begun = chart.begun.filter((start) => start <= day).length;
            if (begun > 0) {
                parts.push(signed(own - existed) + " in " + begun + " begun later");
            }
        }
        summaryLine.textContent = chart.bands.length === 0 ? "No code lines match these filters." : parts.join(" · ");
        legendList.replaceChildren(...chart.bands.map((band) => {
            const item = document.createElement("li");
            const key = document.createElement("span");
            key.className = "ui-breakdown-key mark-" + band.mark;
            const value = document.createElement("span");
            value.className = "trend-value";
            value.textContent = count.format(band.values[day] ?? 0);
            item.append(key, band.label + " ", value);
            return item;
        }));
    }

    function fill(select: HTMLSelectElement, names: string[], chosen: string): void {
        const first = select.options[0];
        select.replaceChildren(...first === undefined ? [] : [first], ...names.map((name) => new Option(name, name)));
        select.value = chosen;
    }
    function refresh(): void {
        const order = (a: string, b: string): number => a.toLowerCase() < b.toLowerCase() ? -1 : 1;
        const available = data.repositories.filter((repo) => included.has(repo.name) && (view.forks || !repo.fork));
        if (view.repository && !included.has(view.repository)) {
            change({ repository: "" });
            return;
        }
        const names = new Set<number>();
        for (const repo of available) {
            for (const [, code] of repo.steps) {
                code?.forEach((value, index) => { if (index % 2 === 0) names.add(value); });
            }
        }
        const languages = data.languages.filter((_, index) => names.has(index)).map((item) => item.name);
        if (view.language && !languages.includes(view.language)) {
            change({ language: "" });
            return;
        }
        fill(languageChoice, languages.sort(order), view.language);
        fill(repositoryChoice, available.map((repo) => repo.name).sort(order), view.repository);
        forkChoice.checked = view.forks;
        for (const button of root?.querySelectorAll<HTMLElement>("[data-trend-by]") ?? []) {
            button.setAttribute("aria-pressed", String(button.dataset["trendBy"] === view.split));
        }
        chart = build(view);
        gapNote.hidden = chart.unknown.length === 0;
        gapNote.textContent = "Not drawn, because some days could not be counted: " + chart.unknown.join(", ") + ".";
        draw();
    }
    function change(next: Partial<View>): void {
        view = { ...view, ...next };
        const hash = format(view);
        window.history.replaceState(null, "", window.location.pathname + window.location.search + (hash === "" ? "" : "#" + hash));
        refresh();
    }

    root.addEventListener("click", (event) => {
        const button = event.target instanceof Element ? event.target.closest<HTMLElement>("[data-trend-by]") : null;
        const split = button?.dataset["trendBy"];
        if (split === "tier" || split === "language" || split === "repository") {
            change({ split });
        }
    });
    languageChoice.addEventListener("change", () => change({ language: languageChoice.value }));
    repositoryChoice.addEventListener("change", () => change({ repository: repositoryChoice.value }));
    forkChoice.addEventListener("change", () => change({
        forks: forkChoice.checked,
        repository: !forkChoice.checked && byName.get(view.repository)?.fork === true ? "" : view.repository,
    }));
    chartArea.addEventListener("pointermove", (event) => {
        const at = (event.clientX - chartArea.getBoundingClientRect().left - left) / span;
        day = Math.max(0, Math.min(days - 1, Math.round(at * (days - 1))));
        read();
    });
    chartArea.addEventListener("pointerleave", () => {
        day = days - 1;
        read();
    });
    chartArea.addEventListener("keydown", (event) => {
        const moves = new Map([["ArrowLeft", day - 1], ["ArrowRight", day + 1], ["Home", 0], ["End", days - 1]]);
        const next = moves.get(event.key);
        if (next === undefined) {
            return;
        }
        event.preventDefault();
        day = Math.max(0, Math.min(days - 1, next));
        read();
    });
    document.addEventListener("fleet-tiers", refresh);
    window.addEventListener("hashchange", () => {
        if (window.location.hash === "" || window.location.hash.includes("=")) {
            view = parse(window.location.hash);
            refresh();
        }
    });
    let drawn = 0;
    new ResizeObserver(() => {
        if (chartArea.clientWidth !== drawn) {
            drawn = chartArea.clientWidth;
            draw();
        }
    }).observe(chartArea);
    refresh();
})();
