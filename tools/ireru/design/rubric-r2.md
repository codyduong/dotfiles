# Round-2 rubric (picker only)

1. Front-end boundary: depends only on stable, documented mise surfaces (config TOML, CLI exit codes/JSON), so mise releases rarely force changes; mise does all execution it can.
2. Host-package lock: default (a) and configurable (b) with a clear home for the setting; honest per-manager behavior (pruned versions, distro release-bound builds, brew); lock written only by one writer; upgrade flow deliberate.
3. Smallest own surface: concepts, verbs, lines of typed Python; single source of truth per fact; no hand-synced lists between our data and mise config.
4. OS reach: Windows first, Linux distros, macOS, Termux; per-OS differences in one obvious place; stage0 concrete.
5. Requirements carried from round 1: selection (presets/add/skip/seen), registries/community providers, debloat opt-in, migration of the 101 winget + v1 catalog per the migrate tables, forkability.
6. Typed-Python quality: strict typing realistic, runs via uv on all four OS families, testable pure core.
