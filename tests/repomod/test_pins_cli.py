from __future__ import annotations

import pytest

from repomod.cli import _parser


def test_parser_accepts_pins_refresh_options() -> None:
    args = _parser().parse_args(["pins", "refresh", "--check", "--only", "musl"])

    assert args.command == "pins"
    assert args.operation == "refresh"
    assert args.check is True
    assert args.only == "musl"


def test_parser_rejects_an_unknown_pin_domain() -> None:
    with pytest.raises(SystemExit):
        _parser().parse_args(["pins", "refresh", "--only", "rust"])
