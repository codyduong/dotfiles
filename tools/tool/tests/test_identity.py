"""Machine identity: the keyed derivation and the duplicate-name rule, over fake machine IDs only."""

from __future__ import annotations

import pytest

from tool.identity import MachineName, derive, name_conflict, parse_identity, parse_name


def test_identity_is_the_name_plus_a_keyed_hash_of_the_machine_id() -> None:
    assert derive(MachineName("desktop"), "fake-machine-id-desktop").text == "desktop-5c4051"
    assert derive(MachineName("desktop"), "fake-machine-id-other").text == "desktop-d66682"  # same name, other machine
    assert derive(MachineName("work-pc"), "fake-machine-id-desktop").text == "work-pc-5c4051"  # the hash ignores the name


def test_machine_names_are_lowercase_hostname_labels() -> None:
    assert parse_name("work-pc2") == "work-pc2"
    for bad in ("", "My Box", "Desktop", "-x", "x-", "a/b", "a.b", "../x"):
        with pytest.raises(ValueError, match="not a machine name"):
            parse_name(bad)


def test_a_recorded_identity_parses_back() -> None:
    assert parse_identity("work-pc-5c4051") == derive(MachineName("work-pc"), "fake-machine-id-desktop")
    for bad in ("desktop", "desktop-5C4051", "desktop-5c405", "-5c4051"):
        with pytest.raises(ValueError):
            parse_identity(bad)


def test_a_name_another_machine_recorded_is_refused_unless_reclaimed() -> None:
    here = derive(MachineName("desktop"), "fake-machine-id-other")
    assert name_conflict(here, None, reclaim=False) is None  # no tracked file, or it records no machine
    assert name_conflict(here, "desktop-d66682", reclaim=False) is None  # this machine's own file
    assert name_conflict(here, "desktop-5c4051", reclaim=True) is None  # same machine after a reinstall
    assert name_conflict(here, "desktop-5c4051", reclaim=False) == (
        "env/machines/desktop.toml belongs to desktop-5c4051, and this machine is desktop-d66682.\n"
        "Pick another name: `tool init <name>`.\n"
        "If this is the same machine after a reinstall, reclaim the name: `tool init desktop --reclaim`."
    )
    assert name_conflict(here, "desktop", reclaim=False) is not None  # a pre-identity file records a bare name
