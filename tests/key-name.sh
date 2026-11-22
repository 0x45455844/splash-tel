#!/bin/sh
# tests/key-name.sh — gate for the key-store name rule and the census.
#
# What it protects: the store is the one place a secret gets MINTED, and it
# minted whatever name you typed. Measured on a real box before the rule
# existed: `splash-ctl key --help` wrote a real key file named `--help`, and
# `key ../outside` wrote one level UP and out of the store — both exit 0.
# `key --show` resolved the same nonsense names, so a typo minted a parallel
# secret instead of failing: the 401-that-reads-like-a-wrong-password the
# `--show`-never-writes split exists to prevent. The rule cannot be "digits
# only" — `m2-8100` is the mirror convention (README) — so the test pins BOTH
# halves: the rejects and the legitimate names.
#
# The second half: the store must be answerable. `key --list` names every
# file and which declared provider's apiKey resolves through it, so a stray
# is announced instead of trusted — and a name a provider references with no
# file (the 401-shaped half of the same mistake) is announced too.
#
# Run it after touching key_name_ok / api_key_for / do_key / do_key_list:
#
#     sh tests/key-name.sh       # exits 0 and prints "ALL PASS"
#
# No real engine is ever started: a fake engine records its argv, and
# everything runs against a throwaway HOME, PI_CODING_AGENT_DIR, and store.

set -u

repo=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
ctl="$repo/splash-ctl"

t=$(mktemp -d "${TMPDIR:-/tmp}/key-name.XXXXXX") || exit 1
cleanup() { rm -rf "$t"; }
trap cleanup EXIT INT TERM

export HOME="$t/home"
mkdir -p "$t/home" "$t/pi" "$t/bin"
KEYS="$HOME/Library/Application Support/Splash/api-keys"

fail=0
ok()  { echo "  ok   $1"; }
bad() { echo "  FAIL $1"; fail=1; }

# Fake engine: records argv if ever launched — a name-rule case that starts
# it has written an --api-key it should never have built.
cat >"$t/bin/fake-splash" <<EOF
#!/bin/sh
if [ "\$2" = --help ]; then echo "usage: fake serve [--host A]"; exit 0; fi
printf '%s\n' "\$@" >>"$t/argv"
exit 1
EOF
printf '#!/bin/sh\nexit 0\n' >"$t/bin/splash-webui"
chmod +x "$t/bin/fake-splash" "$t/bin/splash-webui"

# "Nothing was written" means NOTHING anywhere under HOME: `../outside`
# escapes one level UP from the store, so an empty store alone is not enough.
files_in_home() { find "$HOME" -type f 2>/dev/null; }

echo "== the mint is closed: a rejected name fails and writes nothing =="
# 'é' is the locale case: a bracket RANGE is locale-dependent, so in a UTF-8
# locale [A-Za-z0-9] matches it and the store mints a key named 'é' — which the
# ASCII-only python mirror then calls illegal. Two answers to one question.
# (Run the suite in an ASCII locale and this case is merely redundant.)
for name in --help ../outside 8100/x .. '' é; do
    rm -rf "$HOME/Library"
    out=$(sh "$ctl" key "$name" 2>"$t/err"); rc=$?
    if [ $rc -eq 0 ]; then
        bad "key '$name' exited 0 (minted a secret for a nonsense name)"
    elif [ -n "$(files_in_home)" ]; then
        bad "key '$name' failed but wrote: $(files_in_home | tr '\n' ' ')"
    else
        ok "key '$name' rejected, nothing written"
    fi
done
grep -q "not a key name" "$t/err" \
    && ok "rejection says why" || bad "rejection message: $(cat "$t/err")"

echo "== legitimate names still mint =="
k1=$(sh "$ctl" key 8100 2>/dev/null); rc=$?
[ $rc -eq 0 ] && [ -s "$KEYS/8100" ] \
    && ok "key 8100 mints" || bad "key 8100 rc=$rc file=$KEYS/8100"
case "$k1" in
    *[!0-9a-f]*|'') bad "key is not 32 hex chars: [$k1]" ;;
    *) [ ${#k1} -eq 32 ] && ok "key is 32 hex chars" || bad "key length ${#k1}" ;;
esac
case "$(ls -l "$KEYS/8100" 2>/dev/null)" in
    -rw-------*) ok "key file is 0600" ;;
    *) bad "key file perms: $(ls -l "$KEYS/8100" 2>/dev/null)" ;;
esac
rm -rf "$HOME/Library"
k2=$(sh "$ctl" key m2-8100 2>/dev/null); rc=$?
[ $rc -eq 0 ] && [ -s "$KEYS/m2-8100" ] \
    && ok "box-prefixed name mints (mirror convention)" || bad "key m2-8100 rc=$rc"

echo "== --show: resolves, never writes, never resolves a nonsense name =="
shown=$(sh "$ctl" key --show m2-8100 2>/dev/null); rc=$?
{ [ $rc -eq 0 ] && [ "$shown" = "$k2" ]; } \
    && ok "--show prints the stored key" || bad "--show rc=$rc got [$shown]"
before=$(files_in_home | wc -l)
sh "$ctl" key --show m2-8100 >/dev/null 2>&1
[ "$(files_in_home | wc -l)" = "$before" ] \
    && ok "--show wrote nothing" || bad "--show wrote a file"
rm -rf "$HOME/Library"
sh "$ctl" key --show --help >/dev/null 2>"$t/err"; rc=$?
{ [ $rc -ne 0 ] && [ -z "$(files_in_home)" ]; } \
    && ok "--show --help rejected, nothing written" || bad "--show --help rc=$rc"
sh "$ctl" key --show nosuch >/dev/null 2>&1; rc=$?
{ [ $rc -ne 0 ] && [ -z "$(files_in_home)" ]; } \
    && ok "--show of an unminted name fails honestly (no parallel secret)" \
    || bad "--show nosuch rc=$rc"
SPLASH_API_KEY=envkey sh "$ctl" key --show 8100 >/dev/null 2>&1 \
    && ok "SPLASH_API_KEY override still resolves" || bad "env override broke"

echo "== up: a rejected name never reaches the engine =="
rm -f "$t/argv"; rm -rf "$HOME/Library"
(cd "$t" && PATH="$t/bin:$PATH" SPLASH_CMD=fake-splash MODEL=test/model \
    sh "$ctl" up --help >/dev/null 2>&1); rc=$?
{ [ $rc -ne 0 ] && [ ! -f "$t/argv" ] && [ -z "$(find "$KEYS" -type f 2>/dev/null)" ]; } \
    && ok "up --help: no engine, no key file (no empty --api-key)" \
    || bad "up --help rc=$rc argv=$([ -f "$t/argv" ] && tr '\n' '|' <"$t/argv")"

# Positive control for the check above: the SAME fake engine does start on a
# good name, and the server is handed the minted key. Without it the assertion
# passes for any reason up refuses — an already-ready port says "no engine was
# started" just as loudly as the name rule does (8100 is splash's own default,
# so a fixed number here is a false alarm: the port is taken on a live box).
free_port=$(python3 -c 'import socket
s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1]); s.close()')
rm -f "$t/argv"
up_out=$(cd "$t" && PATH="$t/bin:$PATH" SPLASH_CMD=fake-splash MODEL=test/model \
    sh "$ctl" up "$free_port" 2>&1); rc=$?
if [ ! -f "$t/argv" ]; then
    bad "the fake engine never started (up $free_port rc=$rc) — the check above proves nothing: $up_out"
else
    served=$(awk 'p { print; exit } /^--api-key$/ { p = 1 }' "$t/argv")
    minted=$(cat "$KEYS/$free_port" 2>/dev/null)
    { [ -n "$served" ] && [ "$served" = "$minted" ]; } \
        && ok "up hands the engine the key it minted for the port" \
        || bad "--api-key [$served] vs minted [$minted]"
fi

echo "== census: key --list names every file and who references it =="
rm -rf "$HOME/Library"   # the `up` control minted a key for its own port
sh "$ctl" key 8100 >/dev/null 2>&1
sh "$ctl" key m2-8100 >/dev/null 2>&1
sh "$ctl" key 9999 >/dev/null 2>&1   # a stray: minted, referenced by nobody
cat >"$t/pi/models.json" <<EOF
{ "providers": {
  "Splash": { "apiKey": "!$ctl key --show 8100" },
  "Remote": { "apiKey": "!$ctl key --show m2-8100" },
  "Ghost":  { "apiKey": "!$ctl key --show 7777" },
  "OMLX":   { "apiKey": "!$HOME/.local/bin/engine-key show OMLX" }
} }
EOF
out=$(PI_CODING_AGENT_DIR="$t/pi" sh "$ctl" key --list 2>&1); rc=$?
[ $rc -eq 0 ] && ok "--list exits 0" || bad "--list rc=$rc"
printf '%s\n' "$out" | grep -q "^8100	referenced by: Splash$" \
    && ok "8100 shown with its provider" || bad "--list: $out"
printf '%s\n' "$out" | grep -q "^9999	STRAY" \
    && ok "unreferenced file announced as STRAY" || bad "--list: $out"
printf '%s\n' "$out" | grep -q "^7777	MISSING" \
    && ok "referenced-but-unminted name announced as MISSING" || bad "--list: $out"
printf '%s\n' "$out" | grep -q "^m2-8100	referenced by: Remote$" \
    && ok "box-prefixed file matched to its provider" || bad "--list: $out"
case "$out" in *OMLX*) bad "a non-splash-ctl apiKey claimed the census: $out";; *) ok "other stores' apiKeys ignored";; esac
printf '%s\n' "$out" | grep -q "3 file(s), 1 stray, 1 missing, 0 broken" \
    && ok "summary counts" || bad "summary: $out"

# No models.json at all: every file is a stranger, and the census says so
# instead of staying quiet.
out=$(PI_CODING_AGENT_DIR="$t/none" sh "$ctl" key --list 2>&1)
[ "$(printf '%s\n' "$out" | grep -c STRAY)" = "3" ] \
    && ok "unreadable declarations: every file announced STRAY" || bad "--list no models.json: $out"

rm -rf "$HOME/Library"
out=$(PI_CODING_AGENT_DIR="$t/pi" sh "$ctl" key --list 2>&1); rc=$?
{ [ $rc -eq 0 ] && printf '%s\n' "$out" | grep -q "0 file(s)"; } \
    && ok "empty store answers, exit 0" || bad "empty store: rc=$rc $out"

sh "$ctl" key --list 8100 >/dev/null 2>&1; rc=$?
[ $rc -ne 0 ] && ok "--list takes no PORT" || bad "--list 8100 exited 0"

# A pre-rule mint a provider still references: the FILE exists, so the census
# used to print "referenced by: X" and vouch for it — while `key --show --help`
# refuses the name and every request through that provider 401s. The census's
# whole job is to announce the broken half, not to trust it.
rm -rf "$HOME/Library"
mkdir -p "$KEYS"
printf 'deadbeef\n' >"$KEYS/--help"
printf 'cafe\n' >"$KEYS/8100"
cat >"$t/pi/models.json" <<EOF
{ "providers": {
  "Splash": { "apiKey": "!$ctl key --show --help" },
  "Ok":     { "apiKey": "!$ctl key --show 8100" }
} }
EOF
out=$(PI_CODING_AGENT_DIR="$t/pi" sh "$ctl" key --list 2>&1); rc=$?
{ [ $rc -eq 0 ] && printf '%s\n' "$out" | grep -q "^--help	BROKEN"; } \
    && ok "a pre-rule file a provider references is announced BROKEN" \
    || bad "broken reference: rc=$rc $out"
case "$out" in *"--help	referenced by"*) bad "the census vouched for a reference the rule rejects: $out";; *) ok "no 'referenced by' for a name the rule rejects"; esac
printf '%s\n' "$out" | grep -q "^8100	referenced by: Ok$" \
    && ok "the good file beside it is still reported normally" || bad "broken reference: $out"
printf '%s\n' "$out" | grep -q "2 file(s), 0 stray, 0 missing, 1 broken" \
    && ok "summary counts the broken one" || bad "summary: $out"

# And the same file with nobody referencing it is both halves at once.
printf '%s\n' '{ "providers": {} }' >"$t/pi/models.json"
out=$(PI_CODING_AGENT_DIR="$t/pi" sh "$ctl" key --list 2>&1)
printf '%s\n' "$out" | grep -q "^--help	STRAY + BROKEN" \
    && ok "an unreferenced pre-rule file is STRAY + BROKEN" || bad "unreferenced bad name: $out"

# models.json is user-editable (R1-F1): a provider that is not a dict is a
# typo, and the census must ANSWER, not traceback. And a pre-rule file can
# reference a name the rule now rejects (R1-F2): MISSING must not recommend a
# command this same script refuses to run.
rm -rf "$HOME/Library"   # MISSING needs a name with NO file: the block above left two
cat >"$t/pi/models.json" <<'EOF'
{ "providers": {
  "Weird": "not-a-dict",
  "Ghost": { "apiKey": "!/x/splash-ctl key --show --help" }
} }
EOF
out=$(PI_CODING_AGENT_DIR="$t/pi" sh "$ctl" key --list 2>&1); rc=$?
{ [ $rc -eq 0 ] && printf '%s\n' "$out" | grep -q "^--help	MISSING"; } \
    && ok "non-dict provider + invalid name: census answers, exit 0" \
    || bad "hostile models.json: rc=$rc $out"
case "$out" in *"key --help mints it"*) bad "suggests a command the rule rejects: $out";; *) ok "no mint suggestion for a name the rule rejects"; esac

# (R2-N1) and the WHOLE providers value being a non-dict — .items() would
# raise and the census would crash instead of answering.
printf '%s\n' '{ "providers": "not-a-dict" }' >"$t/pi/models.json"
out=$(PI_CODING_AGENT_DIR="$t/pi" sh "$ctl" key --list 2>&1); rc=$?
{ [ $rc -eq 0 ] && printf '%s\n' "$out" | grep -q "0 file(s)"; } \
    && ok "non-dict providers object: census answers, exit 0" \
    || bad "providers=string: rc=$rc $out"

echo
[ $fail -eq 0 ] && echo "ALL PASS" || echo "FAILURES"
exit $fail
