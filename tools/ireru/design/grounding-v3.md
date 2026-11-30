# Grounding v3: the front-end in front of mise

Read with `grounding-v2.md` (earlier verbatim direction) and `../prev/architect/grounding.md` (original requirements). Root: `C:\Users\duong\AppData\Local\Temp\claude\C--Users-duong-dotfiles\b0157be3-5f5b-4b37-91ea-fe96af544644\scratchpad\`.

## State before this round

- `v2/synthesis/design.md`: the round-1 synthesis (base: candidate A "mise-native", ~770 own lines, no engine; grafts: lock every module env, stage0 hardening, local seen file). The user accepted most of it but **rejected "no lock for host packages"** and asked for a front-end in front of mise.
- `v2/candidate-b/`: the round-1 Go "thin compiler" (host-tag catalog, accepted.toml probe-then-pin, universe lock, retire/after, two-pass PATH). Lost round 1 for size and for re-creating an engine; reference material now.
- `v2/cross-judge.md`: round-1 judge verdict, including false/unsupported claims found in both candidates.
- `v2/mise-capability.md`, `v2/repo-how.md`: cited evidence on mise and the repo.
- `v2/winget-migrate-dev.md`, `v2/winget-migrate-apps.md`: of the 101 v1 winget entries, 43 can move to mise backends with checksummed locks (a few version-only: dotnet, rust, gcloud), 31 are self-updating (lock moot), 21 must stay host packages (17 need installers/system integration, 3 bootstrap pieces: Git, PowerShell, mise; Process Explorer has no versioned source), 2 drop, 4 unsure.

## User decisions this round (verbatim; do not reinterpret)

Answering the round-1 checkpoint (questions: 1 accept "latest + upgrade when asked" for host packages or add a version ledger; 2 symlinks on Linux/Termux; 3 selection task in Python via uv; 4 several UAC prompts on a fresh Windows; 5 name; 6 approve spikes):

> "1. yes. 2. OK. 3. I would prefer a language like Python with types (typed python). 4. Yes. 5. TBD. 6. Hmm. I would like to have locks for host packages."

(Answer 6 supersedes answer 1: the user wants host-package locks.)

After an explanation that OS package repos (apt, dnf, pacman, Termux pkg, brew, winget) do not keep every version, unlike npm/PyPI/crates/GitHub releases:

> "Yes, why cant some packages be pinned. I am more familiar with this concept of pinning (ie. all packages in the registry are always available when their uploaded (with rare exception, ie malware, security, et cetera). such that we can always choose a version we know works for whatever reason). 2. TBD? what do you mean upstream? like we fork mise? 3. Yes what would it do to some tooling on my machine (we likely should migrate as many packages off winget as possible since its proven relatively unreliable compared to other package managers)."

> "1. OK yes that makes sense. 2. I don't really want to upstream it to mise, really just for me, but a fork works as well if we think its easier than augmenting say by attaching some tool before mise (ie. think classic computer compiler toolchain where we just are in front of mise). I would prefer this just because then our fork does not have to keep up-to-date with mise (or constantly be updated). 3. Read-only pass."

Lock behaviour question: (a) new installs get the locked version, never downgrade an installed package, `upgrade` rewrites the lock; (b) enforce the exact locked version everywhere, downgrading if needed; (c) record only. Plus: run a second design round; approve spikes.

> "(a) by default, but should be configurable (ie. maybe we want all our machines to align). 2. sure. 3.nah"

## Binding consequences

- Own code is a front-end in front of mise (compiler-toolchain style): no mise fork, no upstream contribution, and it must not need updating every time mise releases.
- Implementation language: typed Python (strict type checking), run via uv. It must run on Windows, Linux, macOS and Termux.
- Host-package locks exist. Default mode (a); configurable to (b) so all machines can align. State where the setting lives (repo-wide, per machine, per entry) and justify.
- Move everything possible off winget onto mise backends with immutable versions; the host-package lock covers what must stay a host package (on every OS).
- Linux/Termux dotfiles may be symlinks; several UAC prompts on a fresh Windows are acceptable.
- No spikes now: nothing gets installed. Designs mark unverified assumptions as spikes for later.
- Still open: tool name, whether named machine selections are tracked in the repo.
