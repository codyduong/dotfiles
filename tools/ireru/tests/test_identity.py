"""Machine identity: the keyed derivation and stored codes, over fake machine IDs only."""

from __future__ import annotations

import pytest

from ireru.identity import derive, parse_code


def test_the_code_is_a_keyed_hash_of_the_machine_id() -> None:
    assert derive("fake-machine-id-desktop") == "2f2ce4"
    assert derive("fake-machine-id-other") == "16294a"


def test_a_stored_code_parses_back() -> None:
    assert parse_code("2f2ce4") == derive("fake-machine-id-desktop")
    for bad in ("", "desktop-2f2ce4", "5C4051", "5c405", "2f2ce41", "５c4051"):  # ASCII hex only
        with pytest.raises(ValueError, match="not a machine code"):
            parse_code(bad)
