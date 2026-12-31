#!/bin/sh
# setup.sh — install / update the splash engine + this repo's management
# scripts on an Apple silicon Mac. M3+ gets the native `splash` engine
# (brew tap); M2 gets the `splash-m1` port (release installer).
#
# What it does:
#   1. checks the box (arm64, macOS, Homebrew, python3)
#   2. links the scripts from this repo into $PIBAR_CTL (default ~/.local/bin)
#   3. installs the engine for this chip
#   4. checks PATH and pi, prints the next steps
#
# It does NOT download the model — the first `splash-up` does (a
# tens-of-GB pull, better to eyeball it running).
#
# Idempotent: re-run after a `git pull` to update both scripts and engine.

set -eu

die() { echo "setup.sh: $*" >&2; exit 1; }

# --- 0. Sanity ----------------------------------------------------------------
[ "$(uname -s)" = "Darwin" ] || die "this is for macOS"
[ "$(uname -m)" = "arm64" ] || die "expected arm64 (got $(uname -m))"
macos_major=$(sw_vers -productVersion | cut -d. -f1)
[ "$macos_major" -ge 26 ] || die "macOS 26.4 or newer required (got $(sw_vers -productVersion))"
command -v brew >/dev/null 2>&1 || die "Homebrew not found — install it first: https://brew.sh"
command -v python3 >/dev/null 2>&1 || die "python3 not found in PATH"

# Chip generation: "Apple M5 Max" / "M3 Pro" / "M2 Max" / "M4" -> 5 / 3 / 2 / 4
chip_gen=$(sysctl -n machdep.cpu.brand_string 2>/dev/null \
    | sed -n 's/.*[Mm]\([0-9]\).*/\1/p')

SRC_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
# The one key-command home: $PIBAR_CTL when the box sets it, ~/.local/bin
# otherwise — the same directory pibar resolves ctls from.
DEST_DIR="${PIBAR_CTL:-$HOME/.local/bin}"
for script in splash-ctl splash-up splash-tel splash-webui splash-mirror; do
    [ -f "$SRC_DIR/$script" ] || die "missing $script next to setup.sh"
done

# --- 1. Scripts first ----------------------------------------------------------
# Before the engine on both paths: on M2 the engine installer rewrites the
# homebrew shim, and the day-to-day flow (splash-ctl up) expects the repo's
# scripts to be linked already.
# Symlinks, not copies: the scripts resolve their own directory for
# models.list, tune.local, and each other — a copy in $DEST_DIR would orphan
# all of them beside the repo, where none of them live. `ln -sfn` makes a
# re-run replace a stale link (or a stray copy) instead of failing on it.
install_scripts() {
    mkdir -p "$DEST_DIR"
    for script in splash-ctl splash-up splash-tel splash-webui splash-mirror; do
        chmod +x "$SRC_DIR/$script"
        ln -sfn "$SRC_DIR/$script" "$DEST_DIR/$script"
    done
    echo "==> linked splash-ctl / splash-up / splash-tel / splash-webui / splash-mirror -> $DEST_DIR"
}
install_scripts

# --- 2. Engine per chip ----------------------------------------------------------
if [ "${chip_gen:-0}" -ge 3 ]; then
    echo "==> installing native splash engine (brew incoai/tap)"
    brew install incoai/tap/splash
    splash_version=$(splash --version 2>&1 | head -n 1) || die "splash installed but 'splash --version' failed"
    echo "    $splash_version"
else
    TOOLS_HOME="$HOME/.tools/splash"
    INSTALL_URL="https://github.com/paperniuk/splash/releases/latest/download/install-m1.sh"
    echo "==> installing splash-m1 engine (release installer) into $TOOLS_HOME"
    SPLASH_M1_HOME="$TOOLS_HOME" curl -fsSL "$INSTALL_URL" | SPLASH_M1_HOME="$TOOLS_HOME" sh
    splash_m1_version=$(splash-m1 --version 2>&1 | head -n 1) || die "splash-m1 installed but 'splash-m1 --version' failed"
    echo "    $splash_m1_version"
    if [ -f "$HOME/.zshrc" ] && ! grep -q "SPLASH_M1_HOME" "$HOME/.zshrc"; then
        printf '\n# splash-m1 program tree lives under ~/.tools\nexport SPLASH_M1_HOME="%s"\n' \
            "$TOOLS_HOME" >> "$HOME/.zshrc"
        echo "    appended SPLASH_M1_HOME export to ~/.zshrc"
    fi
fi

# --- 3. PATH + pi ---------------------------------------------------------------
case ":$PATH:" in
    *":$DEST_DIR:"*) ;;
    *)
        echo "    note: $DEST_DIR is not in PATH."
        echo "          add this to your shell rc, then open a new terminal:"
        echo "              export PATH=\"\$HOME/.local/bin:\$PATH\""
        ;;
esac

if command -v pi >/dev/null 2>&1; then
    echo "    pi found: $(pi --version 2>/dev/null | head -n 1 || echo installed)"
else
    echo "    note: pi not found in PATH. Install it first if you want splash-up"
    echo "          to start a session (with no arguments it only brings the engine up):"
    echo "              npm install -g @earendil-works/pi-coding-agent"
fi

# --- 4. Next steps ----------------------------------------------------------------
# Quoted delimiter, on purpose: the banner text is full of backticks (`pi`,
# `splash-up --continue`, `up`) and an UNQUOTED heredoc substitutes them — so
# the banner used to RUN the next steps it was printing, engine included. The
# body interpolates nothing. tests/setup-banner.sh keeps it quoted.
cat <<'EOF'

Done. What to do next (fresh terminal):

  1. splash-up            -> picks the model, starts the server (first run
                             downloads the model + DFlash2 draft: be patient,
                             it can take a while), verifies what the port
                             answers for, and prints the `pi` line that starts
                             a session on it. Hand it arguments
                             (`splash-up --continue`) and it execs pi for you.

  Day-to-day:
    splash-up              bring the engine up on this box's model
                           (with arguments: and start pi on it)
    splash-ctl status      is the server up?
    splash-ctl stop        stop the server (frees the ~20 GB+ of model memory)
    splash-ctl logs        watch the serve log
    splash-tel             live tok/s / memory / KV dashboard
    splash-ctl webui       status of the web page (http://127.0.0.1:8101 when
                           the server runs on 8100; `up` launches it)

The server outlives the terminal that started it; manage it with splash-ctl.
EOF
