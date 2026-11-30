# Termux (Android)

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
