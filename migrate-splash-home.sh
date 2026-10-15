#!/bin/sh
# migrate-splash-home.sh — move the splash-m1 install from
# ~/Library/Application Support/Splash-M1 to ~/.tools/splash.
#
# HOW TO RUN
#   1. END the chat/agent session that is served by the splash server
#      (it runs on this server; stopping it mid-request kills the turn).
#   2. In a separate terminal:
#        sh ~/.tools/splash-tel/migrate-splash-home.sh           # safe:
#                                                                # migrates,
#                                                                # restarts,
#                                                                # lists
#                                                                # deletable
#                                                                # leftovers
#        sh ~/.tools/splash-tel/migrate-splash-home.sh --prune   # same,
#                                                                # then
#                                                                # deletes
#                                                                # leftovers
#      (interactive y/n prompt before deleting; SPLASH_MIGRATE_YES=1 skips it)
#
# WHAT IT DOES
#   1. splash-ctl stop
#   2. Re-runs the official installer with SPLASH_M1_HOME=~/.tools/splash
#      (supported override in install-m1.sh). This fetches the LATEST release
#      into ~/.tools/splash/<version>, sets the `current` symlink, and
#      rewrites the /opt/homebrew/bin/splash-m1 shim to match.
#   3. splash-ctl up — starts the server and blocks until /ready answers.
#   4. Appends `export SPLASH_M1_HOME=...` to ~/.zshrc if absent, so future
#      `curl | sh` upgrades keep landing in ~/.tools/splash.
#   5. Lists (and with --prune, deletes) the old Application Support/Splash-M1
#      tree and any version dirs in ~/.tools/splash that `current` no longer
#      points at (e.g. the 2025-10-09 1.3.0-m1 leftover).
#
# The per-user DATA dir (~/Library/Application Support/Splash: models,
# api-keys, runtime locks) is untouched — by design it does not move.

set -eu

TOOLS_HOME="$HOME/.tools/splash"
OLD_HOME="$HOME/Library/Application Support/Splash-M1"
CTL="$HOME/.tools/splash-tel/splash-ctl"
INSTALL_URL="https://github.com/paperniuk/splash/releases/latest/download/install-m1.sh"
PRUNE=0
[ "${1:-}" = "--prune" ] && PRUNE=1

echo "== 1/5: stopping the splash server"
"$CTL" stop || echo "   (server was already stopped, or port free)"

echo "== 2/5: installing latest into $TOOLS_HOME (installer download)"
SPLASH_M1_HOME="$TOOLS_HOME" curl -fsSL "$INSTALL_URL" | SPLASH_M1_HOME="$TOOLS_HOME" sh
echo "   installed: $(readlink "$TOOLS_HOME/current")"

echo "== 3/5: starting the server (blocks until /ready)"
"$CTL" up

echo "== 4/5: recording SPLASH_M1_HOME in ~/.zshrc"
if [ -f "$HOME/.zshrc" ] && grep -q "SPLASH_M1_HOME" "$HOME/.zshrc"; then
  echo "   already present in ~/.zshrc, leaving it alone"
else
  printf '\n# splash-m1 program tree lives under ~/.tools (moved 2025-10-15)\nexport SPLASH_M1_HOME="%s"\n' \
    "$TOOLS_HOME" >> "$HOME/.zshrc"
  echo "   appended export to ~/.zshrc"
fi

echo "== 5/5: leftovers"
LIVE=$(readlink "$TOOLS_HOME/current")
rm_list=""
if [ -d "$OLD_HOME" ]; then
  echo "   old install tree:"
  du -sh "$OLD_HOME"
  rm_list="$rm_list$OLD_HOME
"
fi
# NOTE: the glob `*/` also matches the `current` symlink (it points at a
# directory). Skip symlinks, and record paths WITHOUT a trailing slash —
# `rm -rf .../current/` follows the link and deletes the live tree.
for d in "$TOOLS_HOME"/*/; do
  name=$(basename "$d")
  [ "$name" = "$LIVE" ] && continue
  [ -L "$TOOLS_HOME/$name" ] && continue
  echo "   stale version dir in $TOOLS_HOME:"
  du -sh "$TOOLS_HOME/$name"
  rm_list="$rm_list$TOOLS_HOME/$name
"
done

if [ "$PRUNE" -eq 1 ] && [ -n "$rm_list" ]; then
  if [ "${SPLASH_MIGRATE_YES:-}" = "1" ]; then
    reply=y
  else
    printf 'Delete the above? [y/N] '
    read -r reply
  fi
  if [ "$reply" = "y" ]; then
    printf '%s' "$rm_list" | while IFS= read -r p; do
      [ -n "$p" ] || continue
      rm -rf "$p"
      echo "   removed $p"
    done
  else
    echo "   keeping everything; delete later by hand"
  fi
else
  echo "   (ran without --prune: nothing deleted)"
fi

echo
echo "Done. Verify anytime:  splash-ctl status"
