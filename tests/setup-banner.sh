#!/bin/sh
# tests/setup-banner.sh — setup.sh prints its next-steps banner; it does not
# RUN it.
#
# The banner was a `cat <<EOF` heredoc, and an unquoted heredoc performs
# command substitution on backticks. The banner text contains three:
# "prints the `pi` line", "(`splash-up --continue`)", "`up` launches it". So
# every setup.sh run executed `pi`, then `splash-up --continue` — which brings
# the engine up and execs a session on it — while the user was still reading
# "Done. What to do next". The banner interpolates no variables, so quoting
# the delimiter is the whole fix; this test is what keeps it quoted.
#
# Nothing here installs anything: sw_vers / sysctl / brew / splash / pi /
# splash-up are stubs in a fixture bin at the front of PATH, and HOME points
# into the fixture so ~/.local/bin is a temp dir. The chip stub says M5 so the
# run takes the brew branch (the M2 branch edits ~/.zshrc).

set -u

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
repo=$(dirname -- "$here")
scratch=$(mktemp -d "${TMPDIR:-/tmp}/setup-banner.XXXXXX")
trap 'rm -rf "$scratch"' EXIT INT TERM

fails=0
ok() { echo "  ok $*"; }
bad() { echo "  FAIL $*" >&2; fails=$((fails + 1)); }

box=$scratch/box
mkdir -p "$box/bin" "$box/home"

# Each stub records that it ran, so "the banner ran nothing" is a fact on disk
# rather than an absence of prose.
cat >"$box/bin/sw_vers" <<'EOF'
#!/bin/sh
printf '26.4\n'
EOF
cat >"$box/bin/sysctl" <<'EOF'
#!/bin/sh
printf 'Apple M5 Max\n'
EOF
cat >"$box/bin/brew" <<'EOF'
#!/bin/sh
printf '%s\n' "$*" >>"$STUB_LOG"
EOF
cat >"$box/bin/splash" <<'EOF'
#!/bin/sh
printf 'splash %s\n' "$*" >>"$STUB_LOG"
printf 'splash 0.0.0-fake\n'
EOF
cat >"$box/bin/pi" <<'EOF'
#!/bin/sh
# The whole point: a banner that only talks must never reach this line.
printf 'pi %s\n' "$*" >>"$STUB_LOG"
EOF
cat >"$box/bin/splash-up" <<'EOF'
#!/bin/sh
printf 'splash-up %s\n' "$*" >>"$STUB_LOG"
EOF
chmod +x "$box/bin/"*

out=$scratch/out
STUB_LOG=$scratch/stubs.log
: >"$STUB_LOG"

# PATH keeps the real tail (python3) and puts the stubs first; HOME points at
# the fixture so the install lands in a temp ~/.local/bin.
env HOME="$box/home" PATH="$box/bin:$PATH" STUB_LOG="$STUB_LOG" \
    sh "$repo/setup.sh" >"$out" 2>&1
rc=$?

[ "$rc" -eq 0 ] && ok "setup.sh exits 0 (rc=$rc)" \
    || bad "setup.sh exited $rc:
$(sed 's/^/      /' "$out")"

# 1. The banner is printed, and printed LITERALLY — backticks and all.
for phrase in 'prints the `pi` line' '(`splash-up --continue`)' '`up` launches it'; do
    if grep -Fq -- "$phrase" "$out"; then
        ok "banner shows $phrase"
    else
        bad "banner lost the literal text \"$phrase\" (substituted away?)"
    fi
done

# 2. Nothing in the banner was executed. `pi` and `splash-up` are the ones with
# teeth: they start a session / bring a 20 GB engine up.
#
# `pi` IS called once, legitimately, in step 3 — the "pi found:" probe runs
# `pi --version`. So the rule is per-argv: a bare `pi` (or any other pi argv)
# is the banner substitution, and `splash-up` is never a legitimate call at all.
bad_pi=$(grep '^pi ' "$STUB_LOG" | grep -vx 'pi --version')
if [ -n "$bad_pi" ]; then
    bad "banner EXECUTED pi: $(printf '%s' "$bad_pi" | tr '\n' ';')"
else
    ok "banner did not execute pi (only the step-3 'pi --version' probe ran)"
fi
if grep -q '^splash-up' "$STUB_LOG"; then
    bad "banner EXECUTED splash-up: $(grep '^splash-up' "$STUB_LOG" | tr '\n' ';')"
else
    ok "banner did not execute splash-up"
fi

# 3. brew / splash ran once each — the fixture really reached step 2 and the
# banner after it, so an empty stub log cannot pass by setup.sh dying early.
grep -q '^install incoai/tap/splash$' "$STUB_LOG" \
    && ok "engine install ran (brew stub called)" \
    || bad "brew stub never called — the run died before step 2:
$(sed 's/^/      /' "$out")"
grep -q '^splash --version$' "$STUB_LOG" \
    && ok "version check ran (splash stub called)" \
    || bad "splash stub never called — the run died before the banner"

# 4. The `up` substitution used to leak shell noise into the transcript.
if grep -qi 'not found' "$out"; then
    bad "banner emitted 'not found' noise: $(grep -i 'not found' "$out" | tr '\n' ';')"
else
    ok "no 'command not found' noise from the banner"
fi

echo
[ "$fails" -eq 0 ] && echo "setup-banner: all checks passed" || echo "setup-banner: $fails FAILED"
exit "$fails"
