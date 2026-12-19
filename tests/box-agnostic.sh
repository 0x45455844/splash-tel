#!/bin/sh
# tests/box-agnostic.sh — splash-tel code is box-agnostic. Box facts live
# OUTSIDE the component (models.local, ~/.config, the weights tree),
# so no code file may bake an ABSOLUTE personal home path (/Users/<name>,
# /home/<name> not rooted at a variable); variable-rooted fixture paths
# ("$t/home/...") are the house style for fake homes, not baked facts. The
# pin FAILS when it should: a poisoned tree turns it red, a narration/data
# tree stays green. Doc prose is the narration class and is not
# scanned; naming a box in code is review-visible, not grep-able (model/
# version strings false-positive hostname greps).

set -u

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
repo=$(dirname -- "$here")
scratch=$(mktemp -d "${TMPDIR:-/tmp}/box-agnostic.XXXXXX")
trap 'rm -rf "$scratch"' EXIT INT TERM

# An absolute personal home path: /Users/ or /home/ NOT preceded by an alnum
# or underscore (a variable-rooted path like "$t/home" is not it).
BAKED_RE='(^|[^A-Za-z0-9_])/(Users|home)/'

fails=0
ok() { echo "  ok   — $1"; }
bad() { echo "  FAIL — $1"; fails=$((fails + 1)); }

# OFFENDERS ROOT — print "path:line" hits; empty output = clean. Code files:
# code-suffixed text files plus extension-less executables. Skips vcs/venv/
# caches/.scratch, .md narration, and .local box-side data (no code suffix).
OFFENDERS() {
  root=$1
  {
    grep -rnIE "$BAKED_RE" \
      --include='*.py' --include='*.sh' --include='*.toml' --include='*.json' \
      --exclude-dir=.git --exclude-dir=.venv --exclude-dir=__pycache__ \
      --exclude-dir=.pytest_cache --exclude-dir=.scratch \
      --exclude=box-agnostic.sh \
      "$root" 2>/dev/null
    find "$root" -type f -perm -u+x \
      ! -name '*.py' ! -name '*.sh' ! -name '*.toml' ! -name '*.json' \
      ! -name box-agnostic.sh \
      ! -path '*/.git/*' ! -path '*/.venv/*' ! -path '*/__pycache__/*' \
      ! -path '*/.scratch/*' ! -path '*/.pytest_cache/*' \
      -exec grep -nIHE "$BAKED_RE" {} + 2>/dev/null
  } | sed "s|^$root/||"
}

echo "== the pin FAILS when it should =="
mkdir -p "$scratch/poison"
printf 'W=/Users/someone/Weights\n' >"$scratch/poison/bad.sh"
printf '#!/bin/sh\nP=/home/someone/x\n' >"$scratch/poison/launcher"
chmod +x "$scratch/poison/launcher"
out=$(OFFENDERS "$scratch/poison")
if printf '%s' "$out" | grep -q 'bad\.sh:' && printf '%s' "$out" | grep -q 'launcher:'; then
  ok "poisoned tree: both offenders caught (suffixed + extension-less)"
else
  bad "poisoned tree not caught: $out"
fi

echo "== narration and box-side data are NOT code =="
mkdir -p "$scratch/clean"
printf 'echo hi\n' >"$scratch/clean/ok.sh"
printf 'prose /Users/someone\n' >"$scratch/clean/notes.md"
printf 'path=/Users/someone\n' >"$scratch/clean/models.local"
out=$(OFFENDERS "$scratch/clean")
[ -z "$out" ] && ok "clean tree: .md narration and .local data ignored" \
              || bad "clean tree flagged: $out"

echo "== the repo's code carries no baked personal paths =="
out=$(OFFENDERS "$repo")
[ -z "$out" ] && ok "no /Users/ or /home/ literals in splash-tel code" \
              || bad "offenders: $out"

echo
if [ "$fails" -eq 0 ]; then
  echo "box-agnostic: green"
else
  echo "box-agnostic: $fails FAIL(s)"
  exit 1
fi
