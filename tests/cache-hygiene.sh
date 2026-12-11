#!/bin/sh
# tests/cache-hygiene.sh — gate for `splash-ctl hygiene`.
#
# What it protects: the verdict set the deletion machine must not get wrong.
# A KEEP deleted turns a warm resume cold (one full body re-prefill); an lsof-
# held generation deleted pulls a live session's cache out from under it; a
# DEAD kept is quota the engine reclaims anyway — but the report must still
# name it. The fixtures are fake: a throwaway HOME, a fake cache root of small
# files, a fake serve log, a models.local entry, and one real background
# holder process so the REAL lsof decides HELD. It never starts a real engine
# and never touches the real cache root (CACHE_DIR is redirected).
#
# Verdicts covered: HELD (holder), KEEP (newest for its model; KEEP via
# models.local), DEAD (model installed nowhere), CANDIDATE (older sibling /
# unattributed / newer sibling reaped), SKIP (non-hex name), the headroom
# arithmetic, dry-run deleting nothing, --apply deleting DEAD only, the
# deletion log, --delete <hash> (named CANDIDATE or KEEP reclaimed + logged;
# HELD / non-hex / missing refused), and the argument / missing-root
# refusals.
#
# Run it after touching do_hygiene:
#
#     sh tests/cache-hygiene.sh        # exits 0 and prints "ALL PASS"

set -u

repo=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
mkdir -p "$repo/.scratch"
t=$(mktemp -d "$repo/.scratch/cache-hygiene.XXXXXX") || exit 1
holder_pid=''
cleanup() {
    [ -n "$holder_pid" ] && kill "$holder_pid" 2>/dev/null
    rm -rf "$t"
}
trap cleanup EXIT INT TERM

fail=0
ok()  { echo "  ok   $1"; }
bad() { echo "  FAIL $1"; fail=1; }

# --- fixture: throwaway HOME and a ctl copy with no tune.local beside it, so
# the exported CACHE_DIR / MAX_CACHE_DISK / MODEL_LOCAL decide everything ---
mkdir -p "$t/home/Library/Logs/splash" \
         "$t/home/Library/Application Support/Splash/models/M1" \
         "$t/home/Library/Application Support/Splash/models/M2" \
         "$t/home/Library/Application Support/Splash/models/M5" \
         "$t/bin" "$t/root"
cp "$repo/splash-ctl" "$t/bin/splash-ctl"

# Generation hashes (32 hex chars): A held (M1 newest), B older M1 sibling,
# C M2 newest, D M3 (installed nowhere), E M4 newest via models.local,
# F never named in a log, G M5's newest — REAPED, not on disk, H M5 older.
HA=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
HB=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
HC=cccccccccccccccccccccccccccccccc
HD=dddddddddddddddddddddddddddddddd
HE=eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee
HF=ffffffffffffffffffffffffffffffff
HG=99999999999999999999999999999999
HH=88888888888888888888888888888888

for h in $HA $HB $HC $HD $HE $HF $HH; do
    mkdir -p "$t/root/$h"
    dd if=/dev/zero of="$t/root/$h/kv.slots" bs=1048576 count=200 >/dev/null 2>&1
done
mkdir -p "$t/root/not-a-gen"    # SKIP: a name that is not a hex generation

# The holder: a real process with a real fd inside the root, so the real lsof
# decides HELD for A. Read-only open (`3<`, NOT `3>` — that would O_TRUNC the
# fixture file to zero and du would lose it). `exec sleep` makes the recorded
# pid BE the sleeper (no orphaned wrapper to outlive the kill), and stdio is
# detached so a pipe consumer of THIS script sees EOF when the test ends, not
# when the holder expires. Killed by the cleanup trap.
sh -c "exec 3<\"$t/root/$HA/kv.slots\"; exec sleep 300" </dev/null >/dev/null 2>&1 &
holder_pid=$!

# --- fixture: fake serve log, chronological. Newest mention per model wins;
# G (M5) is mentioned AFTER H, so G is M5's last-seen generation — and G is
# not on disk, which is what turns H into a CANDIDATE. -------------------------
cat >"$t/home/Library/Logs/splash/serve-8100.log" <<EOF
10:00:00 Loading · M1
10:00:01 SSD cache: up to 128.0 GiB of persistent files in /x/prefix-cache/$HB beside 0 GiB; KV pages of 100 KiB and states of 10 MiB, x.
10:10:00 Loading · M1
10:10:01 SSD cache: up to 128.0 GiB of persistent files in /x/prefix-cache/$HA beside 0 GiB; KV pages of 100 KiB and states of 10 MiB, x.
11:00:00 Loading · M2
11:00:01 SSD cache: up to 128.0 GiB of persistent files in /x/prefix-cache/$HC beside 0 GiB; KV pages of 200 KiB and states of 20 MiB, x.
12:00:00 Loading · M3
12:00:01 SSD cache: up to 128.0 GiB of persistent files in /x/prefix-cache/$HD beside 0 GiB; KV pages of 300 KiB and states of 30 MiB, x.
13:00:00 Loading · M4
13:00:01 SSD cache: up to 128.0 GiB of persistent files in /x/prefix-cache/$HE beside 0 GiB; KV pages of 400 KiB and states of 40 MiB, x.
14:00:00 Loading · M5
14:00:01 SSD cache: up to 128.0 GiB of persistent files in /x/prefix-cache/$HH beside 0 GiB; KV pages of 500 KiB and states of 50 MiB, x.
15:00:00 Loading · M5
15:00:01 SSD cache: up to 128.0 GiB of persistent files in /x/prefix-cache/$HG beside 0 GiB; KV pages of 500 KiB and states of 50 MiB, x.
16:00:00 Loading · M1
16:00:01 SSD cache: up to 128.0 GiB of persistent files in /x/prefix-cache/$HA beside 0 GiB; KV pages of 100 KiB and states of 10 MiB, x.
EOF

printf 'M4 -> /nowhere\n' >"$t/models.local"

run_ctl() {
    env HOME="$t/home" CACHE_DIR="$t/root" MAX_CACHE_DISK=50G \
        MODEL_LOCAL="$t/models.local" sh "$t/bin/splash-ctl" "$@"
}

# --- dry run: verdicts, nothing deleted --------------------------------------
out=$(run_ctl hygiene 2>&1); rc=$?
[ $rc -eq 0 ] && ok "dry run exits 0" || bad "dry run rc=$rc"

echo "$out" | grep -qE "^HELD +$HA"        && ok "A: HELD (real lsof sees the holder)" || bad "A not HELD"
echo "$out" | grep -qE "^KEEP +$HC"        && ok "C: KEEP (newest for M2)"              || bad "C not KEEP"
echo "$out" | grep -qE "^KEEP +$HE"        && ok "E: KEEP (newest for M4, via models.local)" || bad "E not KEEP"
echo "$out" | grep -qE "^DEAD +$HD"        && ok "D: DEAD (M3 installed nowhere)"       || bad "D not DEAD"
echo "$out" | grep -qE "^CANDIDATE +$HB"   && ok "B: CANDIDATE (older M1 sibling)"      || bad "B not CANDIDATE"
echo "$out" | grep -qE "^CANDIDATE +$HF"   && ok "F: CANDIDATE (never named in a log)"  || bad "F not CANDIDATE"
echo "$out" | grep -qE "^CANDIDATE +$HH"   && ok "H: CANDIDATE (M5's newest was reaped)"|| bad "H not CANDIDATE"
echo "$out" | grep -q "99999999"           && ok "H's note names the reaped sibling G"  || bad "reaped sibling not named"
echo "$out" | grep -q "newer sibling aaaaaaaa" && ok "B's note names the newer sibling A" || bad "newer sibling not named"
echo "$out" | grep -q "^SKIP *not-a-gen"   && ok "non-hex dir is SKIPped, not judged"  || bad "SKIP missing"
echo "$out" | grep -q "serve-log only"     && ok "attribution fiction is stated"        || bad "no fiction footer"
echo "$out" | grep -q "summary   HELD 1  KEEP 2  CANDIDATE 3  DEAD 1" \
    && ok "summary counts (HELD A; KEEP C,E; CANDIDATE B,F,H; DEAD D)" || bad "summary counts wrong"
echo "$out" | grep -q "7 generations named in the serve logs; 1 no longer on disk" \
    && ok "context counts (7 named, G reaped)" || bad "context counts wrong"

# Headroom arithmetic: quota − used = free, all as printed.
head_line=$(echo "$out" | grep "^headroom")
q=$(echo "$head_line" | sed 's/.*quota \([0-9]*\)G.*/\1/')
u=$(echo "$head_line" | sed 's/.*used \([0-9.]*\)G.*/\1/')
f=$(echo "$head_line" | sed 's/.*free \([0-9.-]*\)G.*/\1/')
[ "$q" = 50 ] && ok "quota read from the environment (50G)" || bad "quota=$q"
awk -v q="$q" -v u="$u" -v f="$f" 'BEGIN { exit !(q - u == f) }' \
    && ok "headroom arithmetic ($q - $u = $f)" || bad "headroom math: $q - $u != $f"

echo "$out" | grep -q "dry-run: would delete" && echo "$out" | grep -q -- "$HD" \
    && ok "dry-run names D as would-delete" || bad "dry-run wording missing D"
all_there=1
for h in $HA $HB $HC $HD $HE $HF $HH; do
    [ -d "$t/root/$h" ] || all_there=0
done
[ $all_there -eq 1 ] && [ -d "$t/root/not-a-gen" ] \
    && ok "dry-run deleted nothing" || bad "dry-run deleted something"
[ ! -f "$t/home/Library/Logs/splash/hygiene.log" ] \
    && ok "no deletion log on a dry run" || bad "deletion log written on dry run"

# --- refusals ------------------------------------------------------------------
run_ctl hygiene bogus >/dev/null 2>&1
[ $? -eq 1 ] && ok "hygiene rejects a stray argument" || bad "stray argument accepted"
run_ctl_env_out=$(env HOME="$t/home" CACHE_DIR="$t/noroot" sh "$t/bin/splash-ctl" hygiene 2>&1)
echo "$run_ctl_env_out" | grep -q "no cache root" \
    && ok "missing root: named, exit 0" || bad "missing root not handled"

# --- apply: DEAD only, logged ---------------------------------------------------
out2=$(run_ctl hygiene --apply 2>&1); rc2=$?
[ $rc2 -eq 0 ] && ok "--apply exits 0" || bad "--apply rc=$rc2"
[ ! -d "$t/root/$HD" ] && ok "--apply deleted DEAD D" || bad "--apply left D"
u2=$(echo "$out2" | grep "^headroom" | sed 's/.*used \([0-9.]*\)G.*/\1/')
[ "$u2" = 1.2 ] && ok "--apply headroom reflects the delete (1.4 -> 1.2)" || bad "--apply headroom stale ($u2)"
survivors_ok=1
for h in $HA $HB $HC $HE $HF $HH; do
    [ -d "$t/root/$h" ] || { survivors_ok=0; bad "--apply deleted non-DEAD $h"; }
done
[ $survivors_ok -eq 1 ] && ok "--apply touched only D (HELD A included)"
[ -d "$t/root/not-a-gen" ] && ok "--apply left the SKIP dir alone" || bad "--apply deleted SKIP"
grep -q "DEAD $HD" "$t/home/Library/Logs/splash/hygiene.log" \
    && ok "deletion log carries the DEAD row" || bad "deletion log missing"
grep -q "lsof=clear" "$t/home/Library/Logs/splash/hygiene.log" \
    && ok "deletion log records the lsof re-check" || bad "re-check not logged"
echo "$out2" | grep -q "reclaimed:" && ok "--apply reports what it reclaimed" || bad "no reclaimed line"

# --- second apply: nothing left to reclaim --------------------------------------
out3=$(run_ctl hygiene --apply 2>&1)
echo "$out3" | grep -q "nothing dead" && ok "second --apply: nothing dead" || bad "second apply noisy"
echo "$out3" | grep -qE "^DEAD" && bad "second apply still reports a DEAD"

# --- human-deleted: named, logged; KEEP reclaimed, HELD refused ---------------
# B survived every section above: CANDIDATE is never deleted by --apply.
out4=$(run_ctl hygiene --delete "$HB" 2>&1); rc4=$?
[ $rc4 -eq 0 ] && ok "--delete exits 0" || bad "--delete rc=$rc4"
[ ! -d "$t/root/$HB" ] && ok "--delete removed the named CANDIDATE" || bad "--delete left B"
u4=$(echo "$out4" | grep "^headroom" | sed 's/.*used \([0-9.]*\)G.*/\1/')
[ "$u4" = 1.0 ] && ok "--delete headroom reflects the delete (1.2 -> 1.0)" || bad "--delete headroom stale ($u4)"
echo "$out4" | grep -q "deleted $t/root/$HB" \
    && ok "--delete names what it removed" || bad "no deleted line"
still=1
for h in $HA $HC $HE $HF $HH; do
    [ -d "$t/root/$h" ] || { still=0; bad "--delete touched $h"; }
done
[ $still -eq 1 ] && ok "--delete touched only the named generation"
grep -q "NAMED $HB" "$t/home/Library/Logs/splash/hygiene.log" \
    && ok "deletion log carries the human row (NAMED)" || bad "human row missing"
grep -q "human-deleted" "$t/home/Library/Logs/splash/hygiene.log" \
    && ok "row is marked human-deleted" || bad "no human marker"

# The broader contract (R1-F1): --delete reclaims a KEEP generation when a
# human names it — the row must not claim a verdict the deletion didn't use.
out5=$(run_ctl hygiene --delete "$HC" 2>&1); rc5=$?
[ $rc5 -eq 0 ] && ok "--delete reclaims a KEEP generation when named" || bad "--delete on KEEP rc=$rc5"
[ ! -d "$t/root/$HC" ] && ok "KEEP C removed when named" || bad "C survived"
grep -q "NAMED $HC" "$t/home/Library/Logs/splash/hygiene.log" \
    && ok "KEEP deletion logs NAMED" || bad "KEEP row mislabeled"

touch_held=$(run_ctl hygiene --delete "$HA" 2>&1); rc6=$?
[ $rc6 -eq 1 ] && ok "--delete refuses a HELD generation" || bad "--delete touched a HELD!"
[ -d "$t/root/$HA" ] && ok "HELD survives the refusal" || bad "HELD gone"
echo "$touch_held" | grep -qi "held" && ok "refusal says why (held)" || bad "refusal silent on why"

run_ctl hygiene --delete >/dev/null 2>&1
[ $? -eq 1 ] && ok "--delete without a hash refuses" || bad "bare --delete accepted"
run_ctl hygiene --delete zzz >/dev/null 2>&1
[ $? -eq 1 ] && ok "--delete refuses a non-hex name" || bad "non-hex accepted"
run_ctl hygiene --delete 00000000000000000000000000000000 >/dev/null 2>&1
[ $? -eq 1 ] && ok "--delete refuses a hash with no generation" || bad "missing hash accepted"

[ $fail -eq 0 ] && echo "ALL PASS" || { echo "FAILURES"; exit 1; }
