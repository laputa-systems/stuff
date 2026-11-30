from __future__ import annotations

from collections.abc import Mapping, Sequence
from typing import cast


def table(value: object) -> Mapping[str, object]:
    if isinstance(value, dict):
        return cast("dict[str, object]", value)
    return {}


def items(value: object) -> Sequence[object]:
    if isinstance(value, list):
        return cast("list[object]", value)
    return ()


def text(value: object) -> str | None:
    return value if isinstance(value, str) and value != "" else None


def integer(value: object) -> int | None:
    return value if isinstance(value, int) and not isinstance(value, bool) else None
