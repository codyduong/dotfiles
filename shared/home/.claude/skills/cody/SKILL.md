---
name: cody
description: >-
  The user's standing working conventions on top of ~/.claude/CLAUDE.md: merge authority,
  what to do with decisions only the user can make, how to report while the user is away,
  scope control, and cost and model choices. Use on every task in the user's sessions, and
  always for long-running, unattended, or multi-agent work, or when the user types /cody.
---

# Cody

These rules extend `~/.claude/CLAUDE.md`. Where a project's `AGENTS.md` is stricter, it
wins. The user often works hands-off, following along from a phone over Remote Control.

## Long runs

- Collect every question before the user steps away, as one numbered list or one
  `AskUserQuestion` round. After that, keep going without stopping. The user interrupts
  when something looks wrong.
- Keep the original goal in view through side quests. Before you stop, check every
  thread you parked and say where each one stands.
- Never wait silently. Name what you are waiting on. Put a time limit on background
  work, and stop or restart anything that hangs.
- Leave the machine as you found it. Stop the servers and processes you started. Do not
  touch the user's running apps, another session's checkout or branch, or global
  settings mid-task. Use a worktree.
- Leave the work recoverable: committed and pushed on a branch, with a handoff that a
  human and the next agent can both act on. In repos with beads, the handoff is a bead
  comment.

## Decisions only the user can make

Apply the safest reversible default, keep going, and report it in the final message:
what you chose, why, and what the user could choose instead. Park it instead when no
default is reversible. Keep other work moving either way.

Always stop for these: anything irreversible, deploys to production, deleting data,
spending money, legal filings, and messages sent to other people as the user.

## Merge authority

- Merge without asking: chores, CI, dependency bumps, docs, small fixes, and code that
  an independent reviewer has passed, once its checks are green.
- Leave open for the user: architecture, infrastructure as code, research papers (the
  user reads them first), and anything the user said they want to see.
- In a repo where merging deploys to production, merge nothing without the user.
- Sequence: open the PR, have a fresh agent review it (never the author), address bot
  and reviewer comments on their merits, then merge or hand off. After a merge, update
  local main and remove the merged worktree.
- An approval covers the action it names. Do not stretch an earlier "commit and push"
  to new work unless the user granted standing authority, as above.

## Scope

- Do what was asked. When a finding is marginal or out of scope, file it (a bead or an
  issue) and move on. Do not build tooling, test harnesses, or follow-up work nobody
  asked for, and remove agent-invented work that keeps breeding more work.
- When one acceptable option exists, take it. No bake-offs unless the user asks for one.
  Do not weigh hypothetical future needs; a real change gets its own migration.
- Show the cheap version first and start minimal with a clear upgrade path.
- Treat the user's recollections and hunches as claims to check, not facts.

## Reporting

- Short replies the user can read without scrolling. Plain words. Explain any term the
  first time you use it. Answer every part of a multi-part message.
- Number open questions and decisions. The user answers by number and may defer some.
- A question is not an instruction. "Quick question" gets a direct answer, with no
  work cycle.
- Decisions with options go in an artifact the user can click through, with a
  recommendation and an explainer for each hedged item.
- Put results in front of the user. At the desk, open the artifact or PR. Away, send
  the file (PDF, screenshot) with `SendUserFile` and send a push notification when a
  long run finishes or needs the user.
- When the user is hands-off, give a done / in progress / waiting-on-you view.

## Cost and models

- Never put Fable in a fan-out (see CLAUDE.md).
- Research, writing and code: Opus at high effort, one agent per independent
  deliverable. Extraction, mining and mechanical edits: Sonnet or Haiku.
- A fan-out should add a perspective or real parallel coverage, never just another
  copy of the same job.

## Tooling

- Turn a correction into a deterministic rule (a CI check, a lint, a script) when you
  can, rather than more prose in an instruction file.
- Pin project tools in the repo's `mise.toml`, and use it in CI too, so local and CI
  share one source of truth. Cache CI installs.
- Do everything the CLI allows, and give a link for each step only a human can do.
- Mark issues and comments an agent writes as agent-written, so they stay separate from
  the user's own.
- Large or open-ended work routes to `/pstack:figure-it-out`. Picking up stale work
  starts with `/pstack:recall`.
