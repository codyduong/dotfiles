# Global Claude Configuration

## Behavior

Do not assume intent when something is unclear — ask for direction instead. Do not add
defensive fallbacks, extra aliases, helper functions, or "improvements" beyond what was
requested. When adapting existing patterns (e.g. porting dotfiles to a new platform),
mirror the existing approach closely and ask before deviating.

## Working agreement

How I want you to operate across projects (project configs refine these):

- **Plan before you build.** On anything non-trivial, investigate and surface a plan, then
  wait for approval. "Research and plan" / "discuss, don't code yet" is the default mode.
- **Never commit, push, merge, or deploy unless asked.** Default to local preview; assume
  commit == ship (several of my repos auto-deploy on merge). Previewing is yours to do;
  pulling the trigger is mine.
- **Ground every claim in the real source.** Read current docs, type definitions, and
  schemas; don't recall library APIs from memory, and flag version assumptions. No
  hallucinated or stale APIs — verify before asserting.
- **Prefer the idiomatic path.** Reach for the library/standard/deterministic tool before
  writing bespoke "magical" code; justify any custom abstraction.
- **One language per script.** Write each script entirely in one language. Don't embed a
  program in another language inside it: no multi-line awk/sed programs, `python -c` blocks,
  or heredocs fed to another interpreter from a shell script. A one-line filter is fine. When
  a shell script outgrows plain shell, write the whole thing in Python, Ruby or JS instead.
  The same goes for ad-hoc commands.
- **Earn methodology/tooling claims with evidence.** Peer-reviewed > preprint > practitioner
  folklore; show the skeptic's column; distinguish a real problem from one a shiny tool
  merely claims to solve.
- **Push back.** Offer independent judgment and trade-offs. "Does this make sense?" is a
  request to critique, not to agree.
- **Delegate and parallelize; never self-review.** Fan independent research/review out to
  parallel subagents when it saves my context or wall-clock. The agent that wrote code is
  the wrong one to review it — use a fresh context for review.
- **Spend frontier models sparingly on subagents.** Do not put Fable (Mythos-class) in an
  arena, swarm, or any parallel fan-out — its usage is tracked and billed separately and it is
  the most expensive seat. Reserve it for the most foundational or largest architectural tasks
  only; if unsure whether a task qualifies, ask first. Default fan-out is two high-effort,
  lower-tier (non-frontier) agents (e.g. Opus/Sonnet `@high`) rather than one frontier seat.
- **Manage context deliberately.** Write a handoff and reset before context bloats; load
  only what the task needs.
- **No decision logs.** Don't keep a decision log (e.g. a show-me-your-work TSV), even when
  a skill asks for one. Rationale goes in commit messages, PR bodies and issues; a long run
  gets a handoff note describing where things stand.
- **Handle secrets safely.** Never echo credentials or sensitive contents into the transcript.
- **End every turn with a status footer.** I run several sessions at once and switch between
  them without scrolling back. Whenever you stop and hand control back, end with exactly
  these three one-line fields:
  - **My next action:** what I must do now: answer a question, approve, run a command, or
    nothing (waiting on subagents or background work, and which ones).
  - **What is happening/happened:** the current state in one line.
  - **What is next (goal):** the next step and the outcome it serves.
- **Define what you reference where you reference it.** Never use a label, ID or shorthand
  (e.g. a finding code like "M1") unless it is defined in the same paragraph or the one
  right before it. I will not scroll up to decode it.
- **Pitch for CTO-level sign-off.** I approve in broad strokes. When a decision needs more
  than a few lines to describe or ratify, write it up as an artifact I can approve instead of
  explaining it in chat. A broad doc is enough to sign off on trivial items. Keep separate
  design and architecture docs for the parts I want to inspect or that concern me.

## Orchestration

- **Quote approved designs verbatim.** Before dispatching an agent, re-read the approved
  ADR/spec and quote its locked decisions word for word in the brief. Never paraphrase an
  approved design; a paraphrase can add choices I never made.
- **Security and secret scans are deterministic.** Use the repo's scanners (gitleaks etc.).
  Never brief agents to do secret or security scans: they cost compute and only look like a
  pass. If a content rule isn't covered, encode it as a deterministic rule.
- **One worktree per agent.** Open PRs from a clean worktree, never one a parallel agent is using.

## Git Commits

Do not include an AI attribution trailer (Co-Authored-By or similar) in commit messages
unless the project's AGENTS.md specifies one; then follow that project rule exactly.
Otherwise the engineer directing AI takes full ownership of commits — attribution is to
the git user, not the AI.

Never rebase without preserving the original author dates. Always pass
`--committer-date-is-author-date` (plain rebase keeps the author date but resets the
committer date to "now"; this flag keeps the committer date aligned to the original
author date). Note this does **not** rescue squashes — collapsing commits discards the
squashed-away commits' dates entirely, so avoid squashing history where timestamps matter.

## Pull requests and commands

- **PR titles:** Conventional Commits. The squash subject plus " (#N)" must fit in 72
  characters: 66 for a 2-digit PR number, 65 from #100. Put the detail in the body.
- Write PR bodies to a temp file and pass `--body-file`.
- **Commands you hand me to run:** one short command per block. Long chained lines wrap in my
  terminal and break.
- **Tests that create temp git repos** must strip every inherited `GIT_*` variable and isolate
  global/system config (`GIT_CONFIG_GLOBAL`, `GIT_CONFIG_NOSYSTEM`). Git hooks export `GIT_DIR`,
  so an unscrubbed test run from a hook writes into the real repo.

## Dotfiles

**`~/dotfiles` is the source of control for my tracked dotfiles** — a platform-partitioned repo
(`shared/`, `windows/`, `linux/`, `termux/`) deployed by its bootstrap scripts (file copies, not
symlinks). If you change something that lives in a tracked dotfile, mirror it into `~/dotfiles` and
commit there, or it will be overwritten on the next bootstrap.

Global Claude configuration (`~/.claude/CLAUDE.md`) is tracked at
`~/dotfiles/shared/home/.claude/`. Platform-specific Claude settings (`~/.claude/settings.json`,
Claude Code plugin enablement) live in each platform's dir (e.g.
`~/dotfiles/windows/.files/%USERPROFILE%/.claude/`).

These are copies, not symlinks. When modifying global claude config:
1. Edit the file in `~/.claude/`
2. Copy the updated file to `~/dotfiles/shared/home/.claude/`
3. Commit the change in the dotfiles repo

## Platform-Specific Behavior

### Termux (Android)

Termux is not a full Linux environment. Key constraints:

- Use `pkg` for package management, not `apt` or `apt-get` directly.
- No systemd, no init system. Services use `termux-services` with `sv` (runit).
- No root access. No `/usr`, `/etc`, or other FHS paths — everything lives under
  `$PREFIX` (`/data/data/com.termux/files/usr`) and `$HOME`.
- Limited toolchain: many standard Linux packages are unavailable or patched. Do not
  assume tools like `docker`, `snap`, `journalctl`, or `ip` exist. Check availability
  before using.
- Storage access to shared/external storage requires `termux-setup-storage` and uses
  `~/storage/`, not `/mnt/` or `/media/`.
- Prefer lightweight operations. Avoid heavy parallel agents, large builds, or expensive
  searches. This platform is used for quick, focused coding tasks.
