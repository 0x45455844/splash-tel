#!/bin/sh
# tests/menu-ctx.sh — gate for the menu's ctx table applied by splash-ctl.
#
# What it protects: the precedence the box's own README documents for the one
# knob the box's menu can fill: an explicit export is this launch's active
# hand — it wins; the ctx column of the answering models.list entry is the box's
# ctx table and the per-model standing decision — it wins over the tune.local
# fallback; tune.local's MAX_CONTEXT is the box fallback; the engine's own
# default is the last rung. splash-up has always read the menu (it resolves
# MAX_CONTEXT from the answering entry's ctx column), but splash-ctl — the
# controller the conductor's restore path drives with the knob scrubbed out of
# the environment — honored only export > file > engine default, so a window
# the box had declared per model was silently not applied on that path: the
# engine served its own default instead. This pins that the menu now answers
# there too, that an export still beats it, and that the window the box names
# is normalized to tokens the engine is handed whole.
#
# It never starts a real engine: the server is a script that records its argv
# and dies (SPLASH_CMD=fake-modern), every assertion reads the recorded argv
# and its stderr, and the value file is a copy in the fixture — the box's own
# tune.local / models.list cannot impersonate a fixture.
#
# Run it after touching splash-ctl's context seam (menu_ctx_raw, do_up, or
# tune.local):
#
#     sh tests/menu-ctx.sh      # exits 0 and prints "ALL PASS"

set -u
repo=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
ctl="$repo/splash-ctl"
PORT="${SPLASH_TEST_PORT:-8294}"
mkdir -p "$repo/.scratch"
t=$(mktemp -d "$repo/.scratch/menu-ctx.XXXXXX") || exit 1
cleanup() { rm -rf "$t"; }
trap cleanup EXIT INT TERM

fail=0
ok()  { echo "  ok   $1"; }
bad() { echo "  FAIL $1"; fail=1; }

mkdir -p "$t/home" "$t/bin"

cat >"$t/bin/fake-modern" <<EOF
#!/bin/sh
if [ "\$2" = --help ]; then
    echo "usage: fake serve [--model M] [--host H] [--persistent-cache] [--max-cache-disk S] [--cache-history-spacing N] [--cache-dir D] [--ple-memory S] [--activations A] [--verify-rows R]"
    exit 0
fi
printf '%s\n' "\$@" >>"$t/argv"
exit 1
EOF
# THE UNIT UNDER TEST is a copy of splash-ctl sitting in the fixture bin,
# because the value file next to the script is part of the ladder: a
# developer's own tune.local must not impersonate the fixture either.
cp "$ctl" "$t/bin/splash-ctl"
ctl_run="$t/bin/splash-ctl"
chmod +x "$t/bin/fake-modern" "$t/bin/splash-ctl"

# The box's menu: one entry with a normalized K ctx, one without (the
# two-column shape must keep parsing, and the right id must win, whatever
# provenance resolved it). MODEL is passed explicitly as owner/model below,
# so this menu is resolved by id, not by position.
printf 'owner/model | the box ctx table entry | 256K\nowner/other | the ctx-less entry\n' \
    >"$t/bin/models.list"

# mkargs <label> <ENV=val...> — run `up`, echo the argv the engine saw (empty
# = the argv is missing, not necessarily unassertable), keep stderr in $t/err.
# Every option that could leak in from the developer's own shell is blanked
# FIRST so the fixture holds every dialect of the knob.
mkargs() {
    rm -f "$t/argv" "$t/err" "$t/out" "$t/rc"
    ( cd "$t" && export HOME="$t/home" PATH="$t/bin:$PATH"
      env SPLASH_CMD=fake-modern MODEL=owner/model \
          MAX_CONTEXT= \
          PERSISTENT_CACHE= MAX_CACHE_DISK= CACHE_HISTORY_SPACING= CACHE_DIR= \
          PLE_MEMORY= ACTIVATIONS= VERIFY_ROWS= DISABLE_ANE= \
          $2 sh "$ctl_run" up "$PORT" >"$t/out" 2>"$t/err"
      echo "$?" >"$t/rc" )
    [ -f "$t/argv" ] && tr '\n' '|' <"$t/argv"
}
has()  { case "|$1|" in *"|$2|"*) return 0 ;; esac; return 1; }
pair() { case "|$1|" in *"|$2|$3|"*) return 0 ;; esac; return 1; }

# tune_file <content> / no_tune_file — the value file at the path the copy
# under test reads: next to itself, i.e. the fixture bin.
tune_file()    { printf '%s\n' "$1" >"$t/bin/tune.local"; }
no_tune_file() { rm -f "$t/bin/tune.local"; }

echo "== the box's ctx table wins over the engine default =="
no_tune_file
a=$(mkargs "bare" "")
pair "$a" --max-context 262144 \
    && ok "a bare start hands the engine the menu's 256K (256·1024 = 262144), not the engine default" \
    || bad "argv: $a"

echo "== an export is the active hand and still wins =="
# Reset the menu normalization comparison so the export is what it measures.
a=$(mkargs "export" "MAX_CONTEXT=128K")
pair "$a" --max-context 128K \
    && ok "an exported 128K beats the menu's 256K (the export is handed whole)" \
    || bad "export-vs-menu: $a"

echo "== the menu wins over the tune.local fallback =="
tune_file "MAX_CONTEXT=420000"
a=$(mkargs "menu-vs-file" "")
pair "$a" --max-context 262144 \
    && ok "no export: the menu's 256K beats the file's 420000 (262144 handed whole)" \
    || bad "menu-vs-file: $a"
grep -q "MAX_CONTEXT deferred to the menu by the file" "$t/err" \
    && ok "…and the deferral is reported, naming the menu value and the file value" \
    || bad "deferral note missing: $(cat "$t/err")"

echo "== a menu-less id answers nothing: the file fallback stands =="
tune_file "MAX_CONTEXT=420000"
# The runtime lock names the model owner/other — the menu-less entry's id.
mkdir -p "$t/home/Library/Application Support/Splash/runtime"
printf '{"pid": 4242, "model": "owner/other", "port": %s}\n' "$PORT" \
    >"$t/home/Library/Application Support/Splash/runtime/serve-${PORT}.lock"
rm -f "$t/argv" "$t/rc" "$t/err" "$t/out"
( cd "$t" && export HOME="$t/home" PATH="$t/bin:$PATH"
  env SPLASH_CMD=fake-modern \
      MAX_CONTEXT= PERSISTENT_CACHE= \
      sh "$ctl_run" up "$PORT" >"$t/out" 2>"$t/err"
  echo "$?" >"$t/rc" )
# No explicit MODEL: the runtime lock names owner/other — a menu-less id, so
# the menu answers nothing and the file fallback stands.
a=""
[ -f "$t/argv" ] && a=$(tr '\n' '|' <"$t/argv")
pair "$a" --max-context 420000 \
    && ok "an id the menu does not name falls back to tune.local's MAX_CONTEXT" \
    || bad "menu-less-id: $a"

echo "== nothing answers: no flag, the engine default stands =="
no_tune_file
rm -f "$t/home/Library/Application Support/Splash/runtime/serve-${PORT}.lock"
# MODEL is a menu-less id, exactly the caller's pasted id: the menu answers
# nothing, the file is gone, and no export moves — so no flag may be built.
a=$(mkargs "nothing" "MODEL=owner/ghost")
has "$a" --max-context && bad "an unset start leaked a --max-context flag: $a" \
    || ok "with nothing exported and no menu entry, no --max-context reaches the engine"

echo "== a K-dialect file value is normalized for comparison =="
tune_file "MAX_CONTEXT=256K"
a=$(mkargs "dialect-file" "")
pair "$a" --max-context 262144 \
    && ok "a file line in K dialect passes through the engine as K too (menu wins)" \
    || bad "dialect-file: $a"

tune_file "MAX_CONTEXT=256K"
a=$(mkargs "same-dialect-both" "")
has "$a" --max-context && ! grep -q "deferred to the menu" "$t/err" \
    && ok "…and if the menu answer equals the file value, no deferral is reported" \
    || bad "dialect-file: $a err=$(cat "$t/err")"
no_tune_file

echo
if [ "$fail" -eq 0 ]; then
    echo "menu-ctx: ALL PASS"
else
    echo "menu-ctx: FAILURES (fixture kept at $t)" >&2
    trap - EXIT INT TERM
    exit 1
fi
