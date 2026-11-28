from __future__ import annotations

from repomod.cmd.status import status_items
from repomod.types import CiResult, CiState, StatusArea, WorkflowStatus


def failed_ci(*, workflow_state: CiState = "passed") -> CiResult:
    return CiResult(
        "acme/repo",
        "main",
        "abc123",
        "failed",
        (),
        workflows=(WorkflowStatus("test", workflow_state, "https://example.test/run/1"),),
    )


def row(**overrides: object) -> dict[str, object]:
    values: dict[str, object] = {
        "repository": "acme/repo",
        "local": "clean",
        "ci_state": "failed",
        "open_prs": [],
    }
    values.update(overrides)
    return values


def test_failed_ci_surfaces_by_default() -> None:
    areas = {item.area for item in status_items(row(), failed_ci())}

    assert StatusArea.CI in areas
    assert StatusArea.WORKFLOWS not in areas


def test_exempt_ci_suppresses_ci_but_keeps_other_attention_items() -> None:
    items = status_items(
        row(
            ci_exempt=True,
            open_prs=[
                {
                    "number": 7,
                    "mergeable": "CONFLICTING",
                    "url": "https://example.test/pull/7",
                }
            ],
        ),
        failed_ci(workflow_state="failed"),
    )
    areas = {item.area for item in items}

    assert StatusArea.CI not in areas
    assert StatusArea.WORKFLOWS not in areas
    assert StatusArea.PULL_REQUESTS in areas
