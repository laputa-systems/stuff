"""repo-integrity and repo-template run in XSH (xsh/repomod/repo_template.xsh).

Their Python definitions were retired after recording the parity goldens in tests/parity.
"""

from __future__ import annotations

from repomod.rules.native_bridge import native_rule
from repomod.types import Rule, TagPredicate


def template_rules() -> tuple[Rule, ...]:
    return (
        native_rule("repo-integrity", "Check basic repository integrity", TagPredicate()),
        native_rule(
            "repo-template",
            "Check semantic documentation and metadata expectations from repository tags",
            TagPredicate(
                any_of=frozenset({"tool", "library", "app", "extension", "system", "build", "config", "data"})
            ),
        ),
    )
