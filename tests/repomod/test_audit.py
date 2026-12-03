from __future__ import annotations

import json
import threading
from pathlib import Path

import pytest

from repomod.audit import (
    _banned_rust_message,
    _collect_locked,
    _is_banned_rust,
    _is_outdated,
    _js_spec_is_filesystem,
    _js_spec_is_git,
    _pep508_is_filesystem,
    _pep508_is_git_url,
    _pep508_name,
    _pnpm_locked_versions,
    _policy_findings,
    _version_key,
    audit_cache,
    resolve_latest,
)
from repomod.rules.audit_findings import audit_finding_rules
from repomod.types import RepoId, Repository


def repository(*tags: str) -> Repository:
    return Repository(RepoId("acme", "demo"), tuple(tags))


def repo_root(tmp_path: Path) -> Path:
    root = tmp_path / "demo"
    root.mkdir(exist_ok=True)
    return root


def write_python(root: Path, *, lock: bool = True, requirements: bool = False) -> None:
    (root / "pyproject.toml").write_text(
        '[project]\nname = "demo"\nversion = "1.0.0"\nrequires-python = ">=3.15"\n'
        'dependencies = ["requests>=2.0"]\n',
        encoding="utf-8",
    )
    if lock:
        (root / "uv.lock").write_text(
            'version = 1\nrequires-python = ">=3.15"\n'
            '[[package]]\nname = "requests"\nversion = "2.0.0"\n',
            encoding="utf-8",
        )
    if requirements:
        (root / "requirements.txt").write_text("requests==2.0.0\n", encoding="utf-8")


def test_version_key_orders_numeric_releases() -> None:
    assert _version_key("1.10.0") > _version_key("1.9.0")
    assert _version_key("v2.0.0") == _version_key("2.0.0")
    assert _is_outdated("1.0.0", "1.0.1")
    assert not _is_outdated("1.0.1", "1.0.1")
    assert not _is_outdated("2.0.0", "1.9.9")


def test_pep508_name_and_filesystem() -> None:
    assert _pep508_name("requests>=2.0") == "requests"
    assert _pep508_name("my-pkg @ file:./local") == "my-pkg"
    assert _pep508_is_filesystem("demo @ file:./local")
    assert _pep508_is_filesystem("demo @ git+https://example.com/repo.git")
    assert not _pep508_is_filesystem("requests>=2.0")


def test_js_filesystem_specs() -> None:
    assert _js_spec_is_filesystem("file:../local")
    assert _js_spec_is_filesystem("link:./other")
    assert _js_spec_is_filesystem("workspace:*")
    assert _js_spec_is_filesystem("git+https://example.com/repo.git")
    assert not _js_spec_is_filesystem("^4.0.0")


def test_git_url_specs_are_recognized() -> None:
    assert _pep508_is_git_url("demo @ git+https://example.com/repo.git")
    assert _pep508_is_git_url("demo @ git+ssh://git@example.com/repo")
    assert not _pep508_is_git_url("demo @ file:./local")
    assert not _pep508_is_git_url("requests>=2.0")
    assert _js_spec_is_git("git+https://example.com/repo.git")
    assert _js_spec_is_git("github:acme/repo")
    assert _js_spec_is_git("ssh://git@example.com/repo")
    assert _js_spec_is_git("https://example.com/repo.git")
    assert not _js_spec_is_git("file:../local")
    assert not _js_spec_is_git("https://example.com/left-pad.tgz")


def test_banned_rust_matches_variants() -> None:
    assert _is_banned_rust("clap")
    assert _is_banned_rust("clap_builder")
    assert _is_banned_rust("tokio")
    assert _is_banned_rust("tokio-util")
    assert _is_banned_rust("url")
    assert _is_banned_rust("dotenv")
    assert not _is_banned_rust("dotenvy")
    assert _is_banned_rust("criterion")
    assert _is_banned_rust("criterion-plot")
    assert _is_banned_rust("proptest")
    assert _is_banned_rust("proptest-derive")
    assert not _is_banned_rust("quickcheck")
    assert not _is_banned_rust("lexopt")
    assert not _is_banned_rust("urlish")


def test_banned_rust_messages_name_the_replacement() -> None:
    assert (
        _banned_rust_message("criterion", transitive=False)
        == "remove criterion; use rustybench instead"
    )
    assert (
        _banned_rust_message("criterion-plot", transitive=True, version="0.5.0")
        == "remove criterion-plot 0.5.0; use rustybench instead"
    )
    assert (
        _banned_rust_message("proptest-derive", transitive=False)
        == "remove proptest-derive; use quickcheck instead"
    )
    assert (
        _banned_rust_message("atty", transitive=False)
        == "remove atty; use std::io::IsTerminal instead"
    )
    assert _banned_rust_message("url", transitive=False) == "remove bloated dependency url"
    assert _banned_rust_message("dotenv", transitive=False) == "remove bloated dependency dotenv"
    assert (
        _banned_rust_message("dotenv", transitive=True, version="0.15.0")
        == "remove bloated transitive dotenv 0.15.0"
    )


def test_upstream_smol_crates_point_to_their_smolith_forks() -> None:
    for name in ("smol", "async-io", "async_executor", "futures-lite", "polling", "parking"):
        assert _is_banned_rust(name)
    for name in ("parking_lot", "async-iouring", "polling-extra", "fastrand", "laputa-async-io"):
        assert not _is_banned_rust(name)
    assert (
        _banned_rust_message("async_io", transitive=True, version="2.4.0")
        == "remove async_io 2.4.0; use laputa-async-io from smolith instead"
    )
    assert (
        _banned_rust_message("async-std", transitive=False)
        == "remove async-std; use smolith instead"
    )
    assert (
        _banned_rust_message("smol-hyper", transitive=False)
        == "remove smol-hyper; use h12tiny instead"
    )


def test_python_missing_lock_and_requirements(tmp_path: Path) -> None:
    root = repo_root(tmp_path)
    write_python(root, lock=False, requirements=True)
    repo = repository("tool", "python")
    findings = _policy_findings(root, repo)
    codes = {(finding.rule, finding.file) for finding in findings}
    assert ("audit-lock", "uv.lock") in codes
    assert any(rule == "audit-banned" and (file or "").startswith("requirements") for rule, file in codes)


def test_python_git_source_is_registry_warning(tmp_path: Path) -> None:
    root = repo_root(tmp_path)
    (root / "pyproject.toml").write_text(
        '[project]\nname = "demo"\nversion = "1.0.0"\ndependencies = ["shadowdriver"]\n'
        '[tool.uv.sources]\nshadowdriver = { git = "https://example.com/repo.git" }\n',
        encoding="utf-8",
    )
    (root / "uv.lock").write_text(
        'version = 1\n[[package]]\nname = "shadowdriver"\nversion = "0.1.0"\n',
        encoding="utf-8",
    )
    findings = [
        finding
        for finding in _policy_findings(root, repository("tool", "python"))
        if finding.rule == "audit-registry"
    ]
    assert any(
        "'shadowdriver'" in finding.message
        and "git" in finding.message
        and "registry version" in finding.message
        for finding in findings
    )
    assert [finding.severity for finding in findings] == ["warning"]


def test_js_registry_message_names_spec_and_remedy(tmp_path: Path) -> None:
    root = repo_root(tmp_path)
    (root / "package.json").write_text(
        '{"dependencies":{"left-pad":"file:../left-pad"}}\n', encoding="utf-8"
    )
    (root / "pnpm-lock.yaml").write_text("lockfileVersion: '9.0'\n", encoding="utf-8")
    findings = [
        finding
        for finding in _policy_findings(root, repository("tool", "typescript"))
        if finding.rule == "audit-registry"
    ]
    assert any(
        "'left-pad'" in finding.message
        and "file:../left-pad" in finding.message
        and "registry version" in finding.message
        for finding in findings
    )
    assert [finding.severity for finding in findings] == ["error"]


def test_js_git_spec_is_a_registry_warning(tmp_path: Path) -> None:
    root = repo_root(tmp_path)
    (root / "package.json").write_text(
        '{"dependencies":{"left-pad":"git+https://example.com/left-pad.git"}}\n', encoding="utf-8"
    )
    (root / "pnpm-lock.yaml").write_text("lockfileVersion: '9.0'\n", encoding="utf-8")
    findings = [
        finding
        for finding in _policy_findings(root, repository("tool", "typescript"))
        if finding.rule == "audit-registry"
    ]
    assert [finding.severity for finding in findings] == ["warning"]


def test_rust_bans_direct_and_transitive(tmp_path: Path) -> None:
    root = repo_root(tmp_path)
    (root / "Cargo.toml").write_text(
        '[package]\nname = "demo"\nversion = "0.1.0"\nedition = "2024"\n'
        '[dependencies]\nclap = "4.0"\nlocal = { path = "crates/local" }\n'
        'remote = { git = "https://example.com/repo.git" }\n',
        encoding="utf-8",
    )
    (root / "Cargo.lock").write_text(
        'version = 4\n[[package]]\nname = "demo"\nversion = "0.1.0"\n'
        '[[package]]\nname = "clap"\nversion = "4.0.0"\n'
        '[[package]]\nname = "tokio"\nversion = "1.0.0"\n',
        encoding="utf-8",
    )
    findings = _policy_findings(root, repository("tool", "rust"))
    rules = [finding.rule for finding in findings]
    assert rules.count("audit-registry") >= 2
    assert any("clap" in finding.message for finding in findings if finding.rule == "audit-banned")
    assert any("tokio" in finding.message for finding in findings if finding.rule == "audit-banned")


def test_rust_self_dependency_on_root_is_exempt(tmp_path: Path) -> None:
    root = repo_root(tmp_path)
    (root / "Cargo.toml").write_text(
        '[package]\nname = "rawzip"\nversion = "0.5.1"\nedition = "2024"\n',
        encoding="utf-8",
    )
    bench = root / "bench"
    bench.mkdir()
    (bench / "Cargo.toml").write_text(
        '[package]\nname = "rawzip-bench"\nversion = "0.0.1"\nedition = "2024"\n'
        '[dependencies]\nrawzip = { path = ".." }\n',
        encoding="utf-8",
    )
    (root / "Cargo.lock").write_text(
        'version = 4\n[[package]]\nname = "rawzip"\nversion = "0.5.1"\n'
        '[[package]]\nname = "rawzip-bench"\nversion = "0.0.1"\n',
        encoding="utf-8",
    )
    findings = _policy_findings(root, repository("tool", "rust"))
    assert [finding for finding in findings if finding.rule == "audit-registry"] == []
    locked, _ = _collect_locked(root, repository("tool", "rust"))
    assert all(not (item.ecosystem == "crates" and item.name == "rawzip") for item in locked)


def test_rust_relative_crate_without_version_is_exempt(tmp_path: Path) -> None:
    root = repo_root(tmp_path)
    (root / "Cargo.toml").write_text(
        '[package]\nname = "demo"\nversion = "0.1.0"\nedition = "2024"\n'
        '[workspace]\nmembers = ["crates/foo", "crates/bar"]\n',
        encoding="utf-8",
    )
    foo = root / "crates" / "foo"
    foo.mkdir(parents=True)
    (foo / "Cargo.toml").write_text(
        '[package]\nname = "foo"\nversion = "0.1.0"\nedition = "2024"\n',
        encoding="utf-8",
    )
    bar = root / "crates" / "bar"
    bar.mkdir(parents=True)
    (bar / "Cargo.toml").write_text(
        '[package]\nname = "bar"\nversion = "0.1.0"\nedition = "2024"\n'
        '[dependencies]\nfoo = { path = "../foo" }\n',
        encoding="utf-8",
    )
    (root / "Cargo.lock").write_text(
        'version = 4\n[[package]]\nname = "demo"\nversion = "0.1.0"\n'
        '[[package]]\nname = "foo"\nversion = "0.1.0"\n'
        '[[package]]\nname = "bar"\nversion = "0.1.0"\n',
        encoding="utf-8",
    )
    findings = _policy_findings(root, repository("tool", "rust"))
    assert [finding for finding in findings if finding.rule == "audit-registry"] == []
    locked, _ = _collect_locked(root, repository("tool", "rust"))
    assert all(not (item.ecosystem == "crates" and item.name == "foo") for item in locked)


def test_rust_workspace_inherited_relative_is_exempt_from_banned(tmp_path: Path) -> None:
    root = repo_root(tmp_path)
    (root / "Cargo.toml").write_text(
        '[package]\nname = "demo"\nversion = "0.1.0"\nedition = "2024"\n'
        '[workspace]\nmembers = ["crates/foo"]\n'
        '[workspace.dependencies]\n'
        'hyper = { package = "laputa-hyper-futures-lite", version = "1.12.0", '
        'path = "crates/hyper-fork" }\n'
        '[dependencies]\nhyper = { workspace = true }\n',
        encoding="utf-8",
    )
    fork = root / "crates" / "hyper-fork"
    fork.mkdir(parents=True)
    (fork / "Cargo.toml").write_text(
        '[package]\nname = "laputa-hyper-futures-lite"\nversion = "1.12.0"\nedition = "2021"\n',
        encoding="utf-8",
    )
    foo = root / "crates" / "foo"
    foo.mkdir(parents=True)
    (foo / "Cargo.toml").write_text(
        '[package]\nname = "foo"\nversion = "0.1.0"\nedition = "2024"\n'
        '[dependencies]\nhyper = { workspace = true }\n',
        encoding="utf-8",
    )
    (root / "Cargo.lock").write_text(
        'version = 4\n[[package]]\nname = "demo"\nversion = "0.1.0"\n'
        '[[package]]\nname = "laputa-hyper-futures-lite"\nversion = "1.12.0"\n',
        encoding="utf-8",
    )
    findings = _policy_findings(root, repository("tool", "rust"))
    assert [finding for finding in findings if finding.rule == "audit-banned"] == []
    assert [finding for finding in findings if finding.rule == "audit-registry"] == []


def test_rust_workspace_inherited_path_is_resolved_from_the_member_outside_the_checkout(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    root = repo_root(tmp_path)
    (root / "Cargo.toml").write_text(
        '[workspace]\nmembers = ["libs/*"]\n'
        '[workspace.dependencies]\nutil = { path = "libs/util" }\n',
        encoding="utf-8",
    )
    for name, dependencies in (("util", ""), ("net", 'util = { workspace = true }\n')):
        member = root / "libs" / name
        member.mkdir(parents=True)
        (member / "Cargo.toml").write_text(
            f'[package]\nname = "{name}"\nversion = "0.1.0"\nedition = "2024"\n'
            f"[dependencies]\n{dependencies}",
            encoding="utf-8",
        )
    (root / "Cargo.lock").write_text(
        'version = 4\n[[package]]\nname = "util"\nversion = "0.1.0"\n'
        '[[package]]\nname = "net"\nversion = "0.1.0"\n',
        encoding="utf-8",
    )
    elsewhere = tmp_path / "elsewhere" / "cwd"
    elsewhere.mkdir(parents=True)
    monkeypatch.chdir(elsewhere)
    findings = _policy_findings(root, repository("tool", "rust"))
    assert [finding for finding in findings if finding.rule == "audit-registry"] == []


def test_js_relative_link_is_exempt(tmp_path: Path) -> None:
    root = repo_root(tmp_path)
    ts = root / "ts"
    ts.mkdir()
    (ts / "package.json").write_text('{"name":"shadowdriver","version":"0.1.0"}\n', encoding="utf-8")
    (ts / "pnpm-lock.yaml").write_text("lockfileVersion: '9.0'\n", encoding="utf-8")
    app = root / "grab"
    app.mkdir()
    (app / "package.json").write_text(
        '{"dependencies":{"shadowdriver":"link:../ts"}}\n', encoding="utf-8"
    )
    (app / "pnpm-lock.yaml").write_text("lockfileVersion: '9.0'\n", encoding="utf-8")
    findings = _policy_findings(root, repository("tool", "typescript"))
    assert [finding for finding in findings if finding.rule == "audit-registry"] == []


def test_rust_registry_message_names_mechanism_and_remedy(tmp_path: Path) -> None:
    root = repo_root(tmp_path)
    (root / "Cargo.toml").write_text(
        '[package]\nname = "demo"\nversion = "0.1.0"\nedition = "2024"\n'
        '[dependencies]\nlocal = { path = "crates/local" }\n'
        'remote = { git = "https://example.com/repo.git" }\n',
        encoding="utf-8",
    )
    findings = [
        finding
        for finding in _policy_findings(root, repository("tool", "rust"))
        if finding.rule == "audit-registry"
    ]
    local = next(
        finding
        for finding in findings
        if "'local'" in finding.message
        and 'path "crates/local"' in finding.message
        and "registry version" in finding.message
    )
    remote = next(
        finding
        for finding in findings
        if "'remote'" in finding.message
        and "git" in finding.message
        and "registry version" in finding.message
    )
    assert local.severity == "error"
    assert remote.severity == "warning"


def test_rust_versioned_path_is_registry_compatible(tmp_path: Path) -> None:
    root = repo_root(tmp_path)
    (root / "Cargo.toml").write_text(
        '[package]\nname = "demo"\nversion = "0.1.0"\nedition = "2024"\n'
        '[dependencies]\ngrep = { version = "0.4.1", path = "crates/grep" }\n',
        encoding="utf-8",
    )
    findings = _policy_findings(root, repository("tool", "rust"))
    assert not [finding for finding in findings if finding.rule == "audit-registry"]


def test_pnpm_locked_versions_parses_importers(tmp_path: Path) -> None:
    root = repo_root(tmp_path)
    (root / "package.json").write_text('{"dependencies":{"effect":"4.0.6"}}\n', encoding="utf-8")
    (root / "pnpm-lock.yaml").write_text(
        "lockfileVersion: '9.0'\n\nimporters:\n\n  .:\n    dependencies:\n"
        "      effect:\n        specifier: 4.0.6\n        version: 4.0.6(effect@4.0.6)\n",
        encoding="utf-8",
    )
    assert _pnpm_locked_versions(root) == {"effect": "4.0.6"}


def test_audit_rule_reports_and_caches_a_locked_advisory(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch,
) -> None:
    root = repo_root(tmp_path)
    write_python(root)
    repo = repository("tool", "python")
    cache_path = tmp_path / "cache.json"
    monkeypatch.setattr("repomod.audit._audit_cache_path", lambda: cache_path)
    queries_seen: list[list[dict[str, object]]] = []

    def osv(queries: list[dict[str, object]]) -> list[list[dict[str, object]]]:
        queries_seen.append(queries)
        return [[{"id": "TEST-1", "summary": "synthetic advisory"}]]

    monkeypatch.setattr("repomod.audit.osv_query_batch", osv)
    rule = next(rule for rule in audit_finding_rules() if rule.id == "audit-vuln")
    for _ in range(2):
        findings = rule.check(root, repo)
        assert [(finding.rule, finding.message) for finding in findings] == [
            ("audit-vuln", "pypi:requests 2.0.0 has TEST-1 synthetic advisory"),
        ]
    assert queries_seen == [[{"package": {"name": "requests", "ecosystem": "PyPI"}, "version": "2.0.0"}]]


def test_resolve_latest_reuses_stale_cache_offline(tmp_path: Path) -> None:
    root = repo_root(tmp_path)
    write_python(root)
    locked, findings = _collect_locked(root, repository("tool", "python"))
    assert findings == []
    cache = {"latest": {"pypi:requests:2.0.0": {"version": "9.9.9", "fetched_at": 1000.0}}}

    resolved = resolve_latest(locked, offline=True, refresh=False, cache=cache, now=1_000_000.0)

    assert resolved == {("pypi", "requests"): "9.9.9"}


def test_audit_cache_allows_overlapping_lookup_work(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr("repomod.audit._audit_cache_path", lambda: tmp_path / "audit.json")
    entered = threading.Event()
    release = threading.Event()
    acquired = threading.Event()

    def hold_cache() -> None:
        with audit_cache():
            entered.set()
            assert release.wait(1)

    def enter_cache() -> None:
        with audit_cache():
            acquired.set()

    holder = threading.Thread(target=hold_cache)
    holder.start()
    assert entered.wait(1)
    waiter = threading.Thread(target=enter_cache)
    waiter.start()
    overlapping = acquired.wait(0.2)
    release.set()
    holder.join(1)
    waiter.join(1)
    assert not holder.is_alive()
    assert not waiter.is_alive()
    assert overlapping


def test_audit_cache_merges_overlapping_updates(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> None:
    cache_path = tmp_path / "audit.json"
    monkeypatch.setattr("repomod.audit._audit_cache_path", lambda: cache_path)
    entered: list[threading.Event] = [threading.Event(), threading.Event()]
    finish = threading.Event()

    def write_entry(index: int, key: str) -> None:
        with audit_cache() as cache:
            entered[index].set()
            assert finish.wait(1)
            cache["latest"][key] = {"version": "1.0.0", "fetched_at": 1.0}

    threads = [
        threading.Thread(target=write_entry, args=(index, key))
        for index, key in enumerate(("pypi:first:1.0.0", "pypi:second:1.0.0"))
    ]
    for thread in threads:
        thread.start()
    assert all(event.wait(1) for event in entered)
    finish.set()
    for thread in threads:
        thread.join(1)
    assert all(not thread.is_alive() for thread in threads)
    data = json.loads(cache_path.read_text(encoding="utf-8"))
    assert set(data["latest"]) == {"pypi:first:1.0.0", "pypi:second:1.0.0"}


def test_go_replace_is_banned(tmp_path: Path) -> None:
    root = repo_root(tmp_path)
    (root / "go.mod").write_text(
        "module example.com/demo\n\ngo 1.27\nrequire example.com/other v1.0.0\n"
        "replace example.com/other => ../other\n",
        encoding="utf-8",
    )
    findings = _policy_findings(root, repository("tool", "go"))
    assert sum(1 for finding in findings if finding.rule == "audit-registry") == 1


def test_collect_locked_prefers_lockfile_versions(tmp_path: Path) -> None:
    root = repo_root(tmp_path)
    write_python(root)
    locked, _ = _collect_locked(root, repository("tool", "python"))
    assert [(item.ecosystem, item.name, item.locked) for item in locked] == [
        ("pypi", "requests", "2.0.0")
    ]


def test_audit_rules_cover_repositories_without_language_tags(tmp_path: Path) -> None:
    root = repo_root(tmp_path)
    (root / "Cargo.toml").write_text(
        '[package]\nname = "demo"\nversion = "0.1.0"\nedition = "2024"\n'
        '[dev-dependencies]\nproptest = "1"\n',
        encoding="utf-8",
    )
    untagged = repository("tool")
    rules = {rule.id: rule for rule in audit_finding_rules()}
    assert all(rule.applies_to.matches(untagged.tags) for rule in rules.values())
    findings = rules["audit-banned"].check(root, untagged)
    assert [finding.message for finding in findings] == ["remove proptest; use quickcheck instead"]


def test_fork_repositories_keep_upstream_dependency_choices(tmp_path: Path) -> None:
    root = repo_root(tmp_path)
    (root / "Cargo.toml").write_text(
        '[package]\nname = "demo"\nversion = "0.1.0"\nedition = "2024"\n'
        '[dependencies]\ntokio = "1"\n',
        encoding="utf-8",
    )
    rules = {rule.id: rule for rule in audit_finding_rules()}
    assert rules["audit-banned"].check(root, repository("fork", "rust")) == []
    assert [finding.message for finding in rules["audit-banned"].check(root, repository("rust"))] == [
        "remove tokio; use smolith instead"
    ]
