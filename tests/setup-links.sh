#!/bin/sh
# tests/setup-links.sh — setup.sh links the scripts FROM the repo INTO
# $PIBAR_CTL (default ~/.local/bin), as symlinks pointing into the repo,
# and a re-run replaces them instead of failing.
#
# Why links, not copies: the scripts resolve their own directory for
# models.list, tune.local, and each other — a copy in ~/.local/bin orphans
# all of them beside the repo. This test pins the link shape so the install
# cannot quietly go back to `cp`.
#
# Nothing here installs anything real: uname / sw_vers / sysctl / brew /
# splash / pi / curl are stubs in a fixture bin at the front of PATH, HOME
# points into the fixture, and the chip stub says M5 so the run takes the
# brew branch (the M2 branch pipes a release installer into sh — the curl
# stub refuses it, same as tests/setup-banner.sh).

set -u

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
repo=$(dirname -- "$here")
scratch=$(mktemp -d "${TMPDIR:-/tmp}/setup-links.XXXXXX")
trap 'rm -rf "$scratch"' EXIT INT TERM

fails=0
ok() { echo "  ok $*"; }
bad() { echo "  FAIL $*" >&2; fails=$((fails + 1)); }

box=$scratch/box
mkdir -p "$box/bin" "$box/home"

cat >"$box/bin/uname" <<'EOF'
#!/bin/sh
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
exit 0
EOF
cat >"$box/bin/splash" <<'EOF'
#!/bin/sh
printf 'splash 0.0.0-fake\n'
EOF
cat >"$box/bin/pi" <<'EOF'
#!/bin/sh
printf 'pi 0.0.0-fake\n'
EOF
cat >"$box/bin/curl" <<'EOF'
#!/bin/sh
printf 'setup-links: reached the M2 installer branch — refusing to curl\n' >&2
exit 99
EOF
chmod +x "$box/bin/"*

scripts="splash-ctl splash-up splash-tel splash-webui splash-mirror"

check_links() {
    # $1 = the directory the links must land in
    for script in $scripts; do
        link="$1/$script"
        if [ ! -L "$link" ]; then
            bad "$link is not a symlink (a copy would orphan models.list/tune.local)"
            continue
        fi
        target=$(readlink "$link")
        if [ "$target" = "$repo/$script" ]; then
            ok "$script -> $repo/$script"
        else
            bad "$link points at $target, not $repo/$script"
        fi
        [ -x "$link" ] && ok "$script is executable through the link" \
            || bad "$link is not executable"
    done
}

# The caller may carry a PIBAR_CTL of its own. Pre-set one that points into
# the scratch tree: the default runs must NOT inherit it (env -u below), or
# a test run would write links into the caller's real key-command home.
leaked=$scratch/leaked-ctl
export PIBAR_CTL="$leaked"

run_setup() {
    # $1 = extra env assignment (e.g. PIBAR_CTL=...), or "" for none
    if [ -n "$1" ]; then
        env HOME="$box/home" PATH="$box/bin:$PATH" $1 \
            sh "$repo/setup.sh" >"$scratch/out" 2>&1
    else
        env -u PIBAR_CTL HOME="$box/home" PATH="$box/bin:$PATH" \
            sh "$repo/setup.sh" >"$scratch/out" 2>&1
    fi
    return $?
}

# 1. Default home: links land in ~/.local/bin.
run_setup ""
rc=$?
[ "$rc" -eq 0 ] && ok "setup.sh exits 0 (rc=$rc)" \
    || bad "setup.sh exited $rc:
$(sed 's/^/      /' "$scratch/out")"
check_links "$box/home/.local/bin"

# 2. Idempotent: a re-run succeeds and the links are still links into the repo.
run_setup ""
rc=$?
[ "$rc" -eq 0 ] && ok "second run exits 0 (rc=$rc)" \
    || bad "second run exited $rc:
$(sed 's/^/      /' "$scratch/out")"
check_links "$box/home/.local/bin"

# 2b. The inherited PIBAR_CTL never leaked into a default run.
[ ! -e "$leaked" ] && ok "pre-set PIBAR_CTL did not leak into default runs" \
    || bad "default runs wrote into the inherited PIBAR_CTL ($leaked)"
# 2c. The PATH note names the actual destination, not a hardcoded home.
grep -Fq "export PATH=\"$box/home/.local/bin:\$PATH\"" "$scratch/out" \
    && ok "PATH note names the default destination" \
    || bad "PATH note does not name $box/home/.local/bin:
$(grep -F 'export PATH' "$scratch/out" | sed 's/^/      /')"

# 3. $PIBAR_CTL set: links land there instead.
ctl_dir=$scratch/ctl
run_setup "PIBAR_CTL=$ctl_dir"
rc=$?
[ "$rc" -eq 0 ] && ok "setup.sh with PIBAR_CTL exits 0 (rc=$rc)" \
    || bad "setup.sh with PIBAR_CTL exited $rc:
$(sed 's/^/      /' "$scratch/out")"
check_links "$ctl_dir"
grep -Fq "export PATH=\"$ctl_dir:\$PATH\"" "$scratch/out" \
    && ok "PATH note names the \$PIBAR_CTL destination" \
    || bad "PATH note does not name $ctl_dir:
$(grep -F 'export PATH' "$scratch/out" | sed 's/^/      /')"

echo
[ "$fails" -eq 0 ] && echo "setup-links: all checks passed" || echo "setup-links: $fails FAILED"
exit "$fails"
