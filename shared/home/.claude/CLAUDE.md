# Global Claude Configuration

## Behavior

Do not assume intent when something is unclear — ask for direction instead. Do not add
defensive fallbacks, extra aliases, helper functions, or "improvements" beyond what was
requested. When adapting existing patterns (e.g. porting dotfiles to a new platform),
mirror the existing approach closely and ask before deviating.

## Git Commits

Do not include a Co-Authored-By trailer in commit messages. The engineer directing AI
takes full ownership of commits — attribution is to the git user, not the AI.

Never rebase without preserving the original author dates. Always pass
`--committer-date-is-author-date` (plain rebase keeps the author date but resets the
committer date to "now"; this flag keeps the committer date aligned to the original
author date). Note this does **not** rescue squashes — collapsing commits discards the
squashed-away commits' dates entirely, so avoid squashing history where timestamps matter.

## Dotfiles

Global Claude configuration (`~/.claude/CLAUDE.md`) is tracked in the dotfiles repo at
`~/dotfiles/shared/home/.claude/`. Platform-specific Claude settings (`~/.claude/settings.json`)
remain in each platform's directory.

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
