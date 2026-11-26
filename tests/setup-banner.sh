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
# Nothing here installs anything, downloads anything, or touches a real HOME:
# uname / sw_vers / sysctl / brew / splash / pi / splash-up / curl are stubs in
# a fixture bin at the front of PATH, and HOME points into the fixture so
# ~/.local/bin is a temp dir. The chip stub says M5 so the run takes the brew
# branch (the M2 branch pipes a release installer into sh — see the curl stub).
#
# Portability is part of the fixture, not a nice-to-have: the platform gate in
# setup.sh is a real `uname` call, so an unstubbed uname makes this the one
# test in the suite that can only pass on arm64 macOS.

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
cat >"$box/bin/uname" <<'EOF'
#!/bin/sh
# The platform gate is a real `uname` call in setup.sh; without this stub the
# whole test is arm64-macOS-only, and the suite has no platform guard. It logs
# so the assertions below can tell "the stub answered" from "the real uname
# happened to be Darwin/arm64".
printf 'uname %s\n' "${1:-}" >>"$STUB_LOG"
case "${1:-}" in
    -m) printf 'arm64\n' ;;
    *)  printf 'Darwin\n' ;;
esac
EOF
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
cat >"$box/bin/curl" <<'EOF'
#!/bin/sh
# The M2 branch of setup.sh pipes a release installer into sh. This fixture must
# NEVER reach it: if a chip stub ever stopped yielding M3+, an unstubbed curl
# would download and execute a real installer from the internet inside a test.
# So the stub logs, refuses, and the assertions below fail loudly.
printf 'curl %s\n' "$*" >>"$STUB_LOG"
printf 'setup-banner: reached the M2 installer branch — refusing to curl\n' >&2
exit 99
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

# 3b. The platform gate was answered by the STUB, not by the host: that is what
# makes this test portable instead of arm64-macOS-only.
for probe in '-s' '-m'; do
    grep -q "^uname $probe\$" "$STUB_LOG" \
        && ok "platform gate went through the uname stub ($probe)" \
        || bad "setup.sh's 'uname $probe' never reached the stub — the run died
   before the gate, or the stub lost the PATH lookup and the host answered it:
$(sed 's/^/      /' "$out")"
done

# 3c. And the run stayed on the brew branch. The M2 branch pipes a remote
# installer into sh; curl is a stub that refuses, so reaching it is both a
# visible line in the log and a missing brew line — pinned here so a chip-stub
# edit fails as a test failure, not as a download.
if grep -q '^curl' "$STUB_LOG"; then
    bad "fixture reached the M2 installer branch and called curl: $(grep '^curl' "$STUB_LOG" | tr '\n' ';')"
else
    ok "never reached the M2 installer branch (curl untouched)"
fi
grep -Fq 'installing native splash engine' "$out" \
    && ok "the run took the brew branch (the one this fixture is built for)" \
    || bad "the run did not report the brew branch — which branch did it take?
$(sed 's/^/      /' "$out")"

# 4. The `up` substitution used to leak shell noise into the transcript.
#
# Match the SHELL-NOISE SHAPE, not the bare substring: setup.sh legitimately
# prints "Homebrew not found", "python3 not found in PATH" and "pi not found in
# PATH", so a bare grep would false-fail the moment any of those branches is
# exercised (dropping the pi stub to test the "pi not found" note is the obvious
# next edit to this file). Noise looks like `sh: line 95: up: command not found`
# (bash) or `... : up: not found` (dash): a word, then a colon, then not-found.
noise=': [^:]+: (command )?not found'
# Self-check first: a pattern that cannot match the noise it exists to catch is
# a passing assertion, not a guard.
if printf 'setup.sh: line 95: up: command not found\n' | grep -Eq "$noise" \
   && printf 'sh: line 95: up: not found\n' | grep -Eq "$noise"; then
    ok "the noise pattern catches both shell spellings of 'not found'"
else
    bad "the noise pattern matches neither bash nor dash shell noise — check 4 is vacuous"
fi
if grep -Eq "$noise" "$out"; then
    bad "banner emitted shell noise: $(grep -E "$noise" "$out" | tr '\n' ';')"
else
    ok "no shell 'not found' noise from the banner"
fi
# And the benign phrasings must NOT trip it, or the check is coupled to fixture
# completeness instead of to noise.
if printf 'note: pi not found in PATH. Install it first\nHomebrew not found — install it first: https://brew.sh\n' \
   | grep -Eq "$noise"; then
    bad "the noise pattern also matches setup.sh's own 'X not found' notes — check 4 false-fails"
else
    ok "the noise pattern ignores setup.sh's own 'not found' notes"
fi

echo
[ "$fails" -eq 0 ] && echo "setup-banner: all checks passed" || echo "setup-banner: $fails FAILED"
exit "$fails"
