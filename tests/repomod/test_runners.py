from __future__ import annotations

from repomod.policy import selected_rules


def test_runner_rules_have_autofixes() -> None:
    rules = {
        rule.id: rule
        for rule in selected_rules(rule_ids=("gha-macos", "gha-ubuntu"))
    }

    assert set(rules) == {"gha-macos", "gha-ubuntu"}
    assert rules["gha-macos"].commit_message == "chore(repomod): update macos runners"
    assert rules["gha-ubuntu"].commit_message == "chore(repomod): update ubuntu runners"
    for rule in rules.values():
        assert rule.fix is not None
        assert rule.allowed_paths == (
            ".github/workflows/*.yml",
            ".github/workflows/*.yaml",
        )
