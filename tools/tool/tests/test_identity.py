"""Machine identity: the keyed derivation and stored codes, over fake machine IDs only."""

from __future__ import annotations

import pytest

from tool.identity import derive, parse_code


def test_the_code_is_a_keyed_hash_of_the_machine_id() -> None:
    assert derive("fake-machine-id-desktop") == "5c4051"
    assert derive("fake-machine-id-other") == "d66682"


def test_a_stored_code_parses_back() -> None:
    assert parse_code("5c4051") == derive("fake-machine-id-desktop")
    for bad in ("", "desktop-5c4051", "5C4051", "5c405", "5c40511", "５c4051"):  # ASCII hex only
        with pytest.raises(ValueError, match="not a machine code"):
            parse_code(bad)
