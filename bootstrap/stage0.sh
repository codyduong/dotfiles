#!/bin/sh
# stage0 for Debian/Ubuntu, Fedora, Arch, macOS and Termux. POSIX sh.
# Not yet run end to end on a fresh machine (parse-checked only).
#   curl -fsSL https://raw.githubusercontent.com/codyduong/dotfiles/main/bootstrap/stage0.sh | sh
# Job: git, a pinned mise and a pinned uv, then hand over to ireru (Python, run by uv). One case arm per OS; that is the
# only per-OS code the whole system has outside the catalog.
set -eu

REPO="${REPO:-https://github.com/codyduong/dotfiles.git}"; REPO_DIR="${REPO_DIR:-$HOME/dotfiles}"; TOOL="${TOOL:-ireru}"

# Termux first: it is not "linux" here (no sudo, no systemd, $PREFIX paths; mise reports os=android).
if [ -n "${TERMUX_VERSION:-}" ] || [ -d /data/data/com.termux/files/usr ]; then OS=termux
else
  case "$(uname -s)" in
    Darwin) OS=macos ;;
    Linux)  . /etc/os-release
            case " $ID ${ID_LIKE:-} " in
              *" debian "*|*" ubuntu "*) OS=debian ;; *" fedora "*|*" rhel "*) OS=fedora ;; *" arch "*) OS=arch ;;
              *) echo "unsupported distro: $ID" >&2; exit 1 ;;
            esac ;;
    *) echo "unsupported OS: $(uname -s)" >&2; exit 1 ;;
  esac
fi

SUDO=""; if [ "$OS" != termux ] && [ "$OS" != macos ] && [ "$(id -u)" -ne 0 ]; then SUDO="sudo"; fi
case "$OS" in
  debian) $SUDO apt-get update -y && $SUDO apt-get install -y curl git ca-certificates ;;
  fedora) $SUDO dnf install -y curl git ca-certificates ;;
  arch)   $SUDO pacman -S --needed --noconfirm curl git ca-certificates ;;
  macos)  command -v git >/dev/null || { xcode-select --install; echo "finish the Command Line Tools install, then rerun" >&2; exit 1; } ;;
  termux) pkg install -y git mise uv python ;;   # pkg cannot pin: mise/uv versions are floors (min_version) on Termux
esac

if [ -d "$REPO_DIR/.git" ]; then git -C "$REPO_DIR" pull --ff-only; else git clone "$REPO" "$REPO_DIR"; fi
pin() { sed -n "s/^$1 *= *\"\([^\"]*\)\".*/\1/p" "$REPO_DIR/env/ireru.toml" | head -n 1; }   # one regex; the only parsing stage0 does

if [ "$OS" = termux ]; then
  MISE="$(command -v mise)"; UV="uv"
else
  # mise.run checks the download's checksum; MISE_VERSION pins it. Installs to ~/.local/bin.
  [ "$("$HOME/.local/bin/mise" --version 2>/dev/null | cut -d' ' -f1)" = "$(pin mise)" ] \
    || curl -fsSL https://mise.run | MISE_VERSION="$(pin mise)" sh
  MISE="$HOME/.local/bin/mise"; UV="$MISE exec uv@$(pin uv) -- uv"   # first run only; the catalog installs uv for good
fi

# launcher: uv from PATH after the first apply
mkdir -p "$HOME/.local/bin"
printf '#!/bin/sh\nexec uv run --script "%s/tools/%s/run.py" "$@"\n' "$REPO_DIR" "$TOOL" > "$HOME/.local/bin/$TOOL"
chmod +x "$HOME/.local/bin/$TOOL"
# the checkout, for runs outside it (loader.repo_root)
mkdir -p "$HOME/.config/$TOOL"
printf '%s\n' "$REPO_DIR" > "$HOME/.config/$TOOL/home"

# `curl | sh` leaves stdin as the pipe: give the interactive picker the terminal
[ -t 0 ] || exec </dev/tty
# shellcheck disable=SC2086   # $UV is a command plus args on purpose
$UV run --script "$REPO_DIR/tools/$TOOL/run.py" init
$UV run --script "$REPO_DIR/tools/$TOOL/run.py" apply
