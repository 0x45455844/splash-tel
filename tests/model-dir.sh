#!/bin/sh
# tests/model-dir.sh — gate for the models.local / --model-dir / --mmproj lookup.
#
# What it protects: the one failure this feature can cause that nobody would
# notice until it was 100 GB deep — a mapping that silently fails to map, so
# `splash-ctl up` pulls from the Hub instead of serving the local shards. Its
# twin on the other side: weights that map fine but start TEXT ONLY because the
# vision projector they name is not there, or the engine cannot be handed one.
# It also pins the argv `do_up` hands the engine (--model-dir and --mmproj
# survive as ONE argument each, so a path with spaces is not torn in two) and
# the rule that a ready server is a no-op regardless of MODEL_DIR.
#
# Run it after touching models_local_entry / resolve_local_model / do_up:
#
#     sh tests/model-dir.sh        # exits 0 and prints "ALL PASS"
#
# It never starts a real engine: the server is a script that records its argv
# and dies, the "ready" server is a python stub, everything runs against a
# throwaway HOME and a spare port (override with SPLASH_TEST_PORT=).

set -u

repo=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
ctl="$repo/splash-ctl"
PORT="${SPLASH_TEST_PORT:-8199}"
mkdir -p "$repo/.scratch"
t=$(mktemp -d "$repo/.scratch/model-dir.XXXXXX") || exit 1
ready_pid=''
cleanup() {
    [ -n "$ready_pid" ] && kill "$ready_pid" 2>/dev/null
    [ -f "$t/ready.pid" ] && kill "$(cat "$t/ready.pid" 2>/dev/null)" 2>/dev/null
    rm -rf "$t"
}
trap cleanup EXIT INT TERM

fail=0
ok()  { echo "  ok   $1"; }
bad() { echo "  FAIL $1"; fail=1; }

mkdir -p "$t/home" "$t/bin" "$t/has space" "$t/real" "$t/home/tilde-target"

# fake engine: help screen on `serve --help`, else record argv and die (so `up`
# reports "server process died" instead of waiting for /ready)
cat >"$t/bin/fake-splash" <<EOF
#!/bin/sh
if [ "\$2" = --help ]; then
    echo "usage: fake serve [--model-dir PATH] [--mmproj FILE] [--host A] [--allowed-host H] [--prefill-mode M]"
    exit 0
fi
printf '%s\n' "\$@" >>"$t/argv"
exit 1
EOF
cat >"$t/bin/fake-no-mmproj" <<EOF
#!/bin/sh
if [ "\$2" = --help ]; then
    echo "usage: fake serve [--model-dir PATH] [--host A]"
    exit 0
fi
printf '%s\n' "\$@" >>"$t/argv"
exit 1
EOF
cat >"$t/bin/fake-old-splash" <<EOF
#!/bin/sh
if [ "\$2" = --help ]; then echo "usage: fake serve [--host A]"; exit 0; fi
printf '%s\n' "\$@" >>"$t/argv"; exit 1
EOF
# `up` on a ready server launches the webui; keep the real one off this box
printf '#!/bin/sh\nexit 0\n' >"$t/bin/splash-webui"
chmod +x "$t/bin/fake-splash" "$t/bin/fake-no-mmproj" "$t/bin/fake-old-splash" "$t/bin/splash-webui"

cat >"$t/models.local" <<EOF
# comment -> not an entry

owner/padded   ->   $t/real
owner/tilde -> ~/tilde-target
owner/gone -> $t/does-not-exist
owner/space -> $t/has space
owner/nospace->$t/real
owner/dup -> $t/real
owner/dup -> $t/has space
owner/typo-no-arrow /path
owner/empty-dir ->
owner/other:UD-Q8_0 -> $t/real
exact/first:Q8 -> $t/real
exact/first:Q4 -> $t/has space
other/repo:Q4 -> $t/real
proj/plain -> $t/real
proj/with -> $t/real +mmproj=$t/mmproj.gguf
proj/space -> $t/has space +mmproj=$t/has space/mmproj.gguf
proj/tilde -> $t/real +mmproj=~/tilde-mmproj.gguf
proj/gone -> $t/real +mmproj=$t/absent.gguf
proj/empty -> $t/real +mmproj=
proj/dangling -> $t/does-not-exist +mmproj=$t/mmproj.gguf
proj/file -> $t/real/model.gguf +mmproj=$t/mmproj.gguf
proj/notgguf -> $t/real/notes.txt
proj/nodir -> +mmproj=$t/mmproj.gguf
proj/glued ->+mmproj=$t/mmproj.gguf
EOF
touch "$t/mmproj.gguf" "$t/has space/mmproj.gguf" "$t/home/tilde-mmproj.gguf"
mkdir -p "$t/a b" && touch "$t/a b/x\\y.gguf"
printf 'proj/backslash -> %s +mmproj=%s/a b/x\\y.gguf\n' "$t/real" "$t" >>"$t/models.local"

ctl() { # ctl <ENV=val...> — `splash-ctl model`, private HOME, stderr in $t/err
    ( export HOME="$t/home"
      env MODEL_LOCAL="$t/models.local" "$@" sh "$ctl" model "$PORT" 2>"$t/err" )
}

echo "== resolution (splash-ctl model) =="
out=$(ctl MODEL=owner/unmapped)
printf '%s' "$out" | grep -q "^dir    Hub" && ok "unmapped id -> Hub" || bad "unmapped: $out"
printf '%s' "$out" | grep -q "^mmproj Hub" \
    && ok "a Hub model says the Hub picks the projector (not 'text only')" || bad "Hub mmproj line: $out"
# the fixture's malformed line is reported on every call; anything ELSE is a bug
grep -v "not an entry" "$t/err" | grep -q "note:" \
    && bad "unmapped id should be silent: $(grep -v 'not an entry' "$t/err")" \
    || ok "unmapped id: no note"

out=$(ctl MODEL=owner/gone)
printf '%s' "$out" | grep -q "^dir    Hub" && ok "mapped dir missing -> Hub, no crash" || bad "missing: $out"
grep -q "neither a directory nor a file" "$t/err" && ok "missing dir warns on stderr" || bad "no warning for missing dir"

# A mapping may be a GGUF FILE, not only a directory: splash's --model-dir takes
# a file as its target spelling for a directory holding several GGUFs (the shape
# a family's quants share in one HF snapshot). The file rides through as-is;
# a file that is not a GGUF still falls back to the Hub with a note.
touch "$t/real/model.gguf" "$t/real/notes.txt"
out=$(ctl MODEL=proj/file)
printf '%s' "$out" | grep -q "^dir    $t/real/model.gguf" && ok "GGUF file mapping rides through" || bad "file mapping: $out"
out=$(ctl MODEL=proj/notgguf)
printf '%s' "$out" | grep -q "^dir    Hub" && ok "non-GGUF file mapping -> Hub" || bad "non-gguf: $out"
grep -q "not a GGUF" "$t/err" && ok "non-GGUF file warns on stderr" || bad "no warning for non-GGUF file"

out=$(ctl MODEL_DIR="$t/real" MODEL=owner/unmapped)
printf '%s' "$out" | grep -q "^dir    $t/real" && ok "MODEL_DIR overrides the mapping" || bad "override: $out"

out=$(ctl MODEL_DIR="$t/nope" MODEL=owner/unmapped); rc=$?
[ $rc -ne 0 ] && grep -q "is not a directory" "$t/err" \
    && ok "bad MODEL_DIR is a hard error (exit $rc)" || bad "bad override rc=$rc out=$out"

out=$(ctl MODEL=owner/tilde)
printf '%s' "$out" | grep -q "^dir    $t/home/tilde-target" && ok "~ expanded against HOME" || bad "tilde: $out"

out=$(ctl MODEL=owner/space)
printf '%s' "$out" | grep -q "^dir    $t/has space" && ok "path with spaces kept" || bad "space: $out"

out=$(ctl MODEL=owner/padded)
printf '%s' "$out" | grep -q "^dir    $t/real" && ok "whitespace around the arrow trimmed" || bad "padded: $out"

out=$(ctl MODEL=owner/nospace)
printf '%s' "$out" | grep -q "^dir    $t/real" && ok "arrow without spaces still parses" || bad "nospace: $out"

out=$(ctl MODEL=owner/dup)
printf '%s' "$out" | grep -q "^dir    $t/real" && ok "first match wins" || bad "dup: $out"

out=$(ctl MODEL=owner/space MODEL_LOCAL="$t/absent")
printf '%s' "$out" | grep -q "^dir    Hub" && ok "no models.local file -> Hub" || bad "absent file: $out"

ctl MODEL=owner/typo-no-arrow >/dev/null
grep -q "not an entry" "$t/err" && ok "line without '->' reported, not silently ignored" || bad "no malformed-line warning"

out=$(ctl MODEL=owner/padded)
printf '%s' "$out" | grep -q "^model  owner/padded" && ok "prints the resolved id" || bad "id line: $out"

echo "== an entry with an empty directory =="
out=$(ctl MODEL=owner/empty-dir)
printf '%s' "$out" | grep -q "^dir    Hub" && ok "empty dir -> Hub" || bad "empty dir: $out"
grep -q "empty directory" "$t/err" \
    && ok "empty dir is REPORTED (no silent 104 GB pull)" || bad "empty dir silent: $(cat "$t/err")"

ctl MODEL=owner/empty-dir MODEL_DIR="$t/real" >/dev/null
grep -q "empty directory" "$t/err" && ! grep -q "using the Hub" "$t/err" \
    && ok "empty-dir note under MODEL_DIR stays true (no bogus 'using the Hub')" || bad "note contradicts MODEL_DIR: $(cat "$t/err")"

echo "== variant mismatch =="
out=$(ctl MODEL=owner/other:UD-Q4_K_XL)
printf '%s' "$out" | grep -q "^dir    Hub" && ok "wrong variant -> Hub (no loose match)" || bad "variant: $out"
grep -q "owner/other:UD-Q8_0" "$t/err" && grep -q "no local copy of this variant" "$t/err" \
    && ok "note names the entry that IS mapped" || bad "variant note: $(cat "$t/err")"

out=$(ctl MODEL=exact/first:Q4)
printf '%s' "$out" | grep -q "^dir    $t/has space" && ok "exact match wins over a near-miss above it" || bad "exact: $out"
grep -v "not an entry" "$t/err" | grep -q "note:" \
    && bad "exact match should be silent: $(grep -v 'not an entry' "$t/err")" || ok "exact match: no note"

out=$(ctl MODEL=other/repo:Q9)
grep -q "no local copy of this variant" "$t/err" \
    && ok "file entry with no variant, pick with one -> noted" || bad "no-variant note: $(cat "$t/err")"

ctl MODEL=owner/unmapped >/dev/null
grep -c "no local copy" "$t/err" | grep -q "^0$" && ok "a different repo is not a near miss" || bad "spurious near-miss note"

ctl MODEL=owner/gone >/dev/null
grep -c "no local copy" "$t/err" | grep -q "^0$" \
    && ok "missing-dir note is not doubled by a variant note" || bad "doubled note"

echo "== the vision projector an entry names (+mmproj=) =="
out=$(ctl MODEL=proj/plain)
printf '%s' "$out" | grep -q "^mmproj none (text only)$" \
    && ok "entry without '+mmproj=' says text only" || bad "plain entry: $out"

out=$(ctl MODEL=proj/with)
printf '%s' "$out" | grep -q "^mmproj $t/mmproj.gguf$" \
    && ok "'+mmproj=' path reported by 'splash-ctl model'" || bad "with: $out"
printf '%s' "$out" | grep -q "^dir    $t/real$" \
    && ok "the suffix does not leak into the weights directory" || bad "dir polluted: $out"

out=$(ctl MODEL=proj/space)
printf '%s' "$out" | grep -q "^dir    $t/has space$" \
    && ok "directory ends at the marker (spaces in dir kept)" || bad "space dir: $out"
printf '%s' "$out" | grep -q "^mmproj $t/has space/mmproj.gguf$" \
    && ok "projector path may hold spaces" || bad "space mmproj: $out"

out=$(ctl MODEL=proj/tilde)
printf '%s' "$out" | grep -q "^mmproj $t/home/tilde-mmproj.gguf$" \
    && ok "'~' expanded for the projector too" || bad "tilde mmproj: $out"

out=$(ctl MODEL=proj/backslash)
printf '%s' "$out" | grep -qF "mmproj $t/a b/x\\y.gguf" \
    && ok "spaces and backslashes survive the tab protocol" || bad "backslash: $out"

out=$(ctl MODEL=proj/gone); rc=$?
[ $rc -ne 0 ] && grep -q "TEXT ONLY" "$t/err" \
    && ok "named projector that is not a file STOPS the start (exit $rc)" \
    || bad "dangling projector rc=$rc out=$out err=$(cat "$t/err")"

out=$(ctl MODEL=proj/empty); rc=$?
[ $rc -ne 0 ] && grep -q "no path after it" "$t/err" \
    && ok "'+mmproj=' with no path STOPS the start (exit $rc)" \
    || bad "empty marker rc=$rc out=$out err=$(cat "$t/err")"

out=$(ctl MODEL=proj/empty MODEL_DIR="$t/real"); rc=$?
[ $rc -eq 0 ] && printf '%s' "$out" | grep -q "^dir    $t/real$" \
    && ok "a broken marker does not veto an explicit MODEL_DIR" || bad "empty marker + MODEL_DIR rc=$rc out=$out"

out=$(ctl MODEL=proj/dangling)
printf '%s' "$out" | grep -q "^dir    Hub" && printf '%s' "$out" | grep -q "^mmproj Hub" \
    && ok "weights dir gone -> Hub, and the projector goes with it" || bad "dangling: $out"

ctl MODEL=proj/nodir >/dev/null
grep -q "empty directory" "$t/err" && ! grep -q "TEXT ONLY" "$t/err" \
    && ok "'+mmproj=' on an entry with no directory is the empty-dir note" || bad "nodir: $(cat "$t/err")"
grep -q "names the projector $t/mmproj.gguf" "$t/err" \
    && ok "...and it says the projector went with the directory" || bad "nodir projector note: $(cat "$t/err")"

ctl MODEL=proj/glued >/dev/null
grep -q "empty directory" "$t/err" && ! grep -q "not a directory" "$t/err" \
    && ok "marker glued to the arrow is read as a marker, not a phantom path" || bad "glued: $(cat "$t/err")"

out=$(ctl MODEL=proj/gone MMPROJ="$t/mmproj.gguf")
printf '%s' "$out" | grep -q "^mmproj $t/mmproj.gguf$" \
    && ok "MMPROJ overrides a broken mapping entry" || bad "env override: $out"

out=$(ctl MODEL=proj/plain MMPROJ="$t/nope.gguf"); rc=$?
[ $rc -ne 0 ] && grep -q "is not a file" "$t/err" \
    && ok "bad MMPROJ is a hard error (exit $rc)" || bad "bad env mmproj rc=$rc"

out=$(ctl MODEL=owner/unmapped MMPROJ="$t/mmproj.gguf"); rc=$?
[ $rc -ne 0 ] && grep -q "requires --model-dir" "$t/err" \
    && ok "projector with a Hub model refused (splash needs --model-dir)" || bad "hub mmproj rc=$rc"

echo "== argv built by do_up (fake engine, spare port) =="
mkargs() {
    rm -f "$t/argv"
    ( cd "$t" && export HOME="$t/home" PATH="$t/bin:$PATH"
      env SPLASH_CMD="$1" MODEL="$2" MODEL_LOCAL="$t/models.local" MODEL_DIR="${3:-}" \
          MMPROJ="${4:-}" \
      ALLOWED_HOSTS="host-a host-b" MAX_MEMORY="48G" \
      sh "$ctl" up "$PORT" >/dev/null 2>&1 )
    [ -f "$t/argv" ] && tr '\n' '|' <"$t/argv"
}

a=$(mkargs fake-splash owner/space)
case "|$a|" in *"|--model-dir|$t/has space|"*) ok "--model-dir is ONE arg (spaces intact)";; *) bad "argv: $a";; esac
case "|$a|" in *"--model|owner/space|"*)      ok "--model id still passed";; *) bad "argv: $a";; esac
case "|$a|" in *"--api-key|"*)                ok "--api-key still passed";; *) bad "argv: $a";; esac
case "|$a|" in *"--max-memory|48G|"*)         ok "tuning knobs still passed";; *) bad "argv: $a";; esac
case "|$a|" in *"--allowed-host|host-a|--allowed-host|host-b|"*) ok "ALLOWED_HOSTS still split";; *) bad "argv: $a";; esac

a=$(mkargs fake-splash owner/unmapped)
case "|$a|" in *"|--model-dir|"*) bad "unmapped id got --model-dir: $a";; *) ok "unmapped id: no --model-dir";; esac

a=$(mkargs fake-old-splash owner/space)
[ -z "$a" ] && ok "engine without --model-dir refuses to start (no argv)" || bad "should have refused: $a"
( export HOME="$t/home" PATH="$t/bin:$PATH"
  env SPLASH_CMD=fake-old-splash MODEL=owner/space MODEL_LOCAL="$t/models.local" \
    sh "$ctl" up "$PORT" 2>&1 >/dev/null ) | grep -q "no --model-dir" \
    && ok "refusal explains the Hub-pull risk" || bad "refusal message"

a=$(mkargs fake-splash owner/unmapped "$t/real")
case "|$a|" in *"|--model-dir|$t/real|"*) ok "MODEL_DIR one-off reaches argv";; *) bad "argv: $a";; esac

echo "== --mmproj reaches the engine whole =="
a=$(mkargs fake-splash proj/space)
case "|$a|" in *"|--mmproj|$t/has space/mmproj.gguf|"*) ok "--mmproj is ONE arg (spaces intact)";; *) bad "mmproj argv: $a";; esac
case "|$a|" in *"|--model-dir|$t/has space|--mmproj|"*) ok "--mmproj passed right after --model-dir";; *) bad "argv order: $a";; esac

a=$(mkargs fake-splash proj/plain)
case "|$a|" in *"|--mmproj|"*) bad "entry without a projector got --mmproj: $a";; *) ok "no projector, no --mmproj";; esac

a=$(mkargs fake-splash proj/plain "" "$t/mmproj.gguf")
case "|$a|" in *"|--model-dir|$t/real|--mmproj|$t/mmproj.gguf|"*) ok "MMPROJ + mapped directory both reach argv";; *) bad "env mmproj argv: $a";; esac

a=$(mkargs fake-no-mmproj proj/with)
[ -z "$a" ] && ok "engine without --mmproj refuses to start (no argv)" || bad "should have refused: $a"
( export HOME="$t/home" PATH="$t/bin:$PATH"
  env SPLASH_CMD=fake-no-mmproj MODEL=proj/with MODEL_LOCAL="$t/models.local" \
    sh "$ctl" up "$PORT" 2>&1 >/dev/null ) | grep -q "TEXT ONLY" \
    && ok "refusal says what is lost (text only)" || bad "refusal message"

a=$(mkargs fake-splash proj/gone)
[ -z "$a" ] && ok "missing projector file: never starts text-only" || bad "started without the projector: $a"

a=$(mkargs fake-splash proj/empty)
[ -z "$a" ] && ok "'+mmproj=' with no path: never starts text-only" || bad "started with an empty marker: $a"

echo "== MODEL_DIR and the projector that was written beside other weights =="
a=$(mkargs fake-splash proj/with "$t/real")
case "|$a|" in *"|--mmproj|$t/mmproj.gguf|"*) ok "MODEL_DIR naming the SAME directory keeps its projector";; *) bad "same-dir mmproj: $a";; esac

( cd "$t" && export HOME="$t/home" PATH="$t/bin:$PATH"
  env SPLASH_CMD=fake-splash MODEL=proj/with MODEL_LOCAL="$t/models.local" MODEL_DIR="$t/has space" \
  sh "$ctl" up "$PORT" 2>&1 >/dev/null ) >"$t/err2"
grep -q "projector is dropped" "$t/err2" \
    && ok "MODEL_DIR naming OTHER weights reports the dropped projector" || bad "drop note: $(cat "$t/err2")"
a=$(mkargs fake-splash proj/with "$t/has space")
case "|$a|" in *"|--mmproj|"*) bad "carried a projector onto other weights: $a";; *) ok "...and does not carry it onto other weights";; esac

echo "== a ready server is a no-op, MODEL_DIR or not =="
# The stub answers /v1/models for the model the run asks for, on this box's key.
# `up` on a ready server now VERIFIES what is served instead of
# trusting a keyless /ready: a stub that only answers /ready reads as a port that
# will not authenticate, and this group would be testing the verification
# instead of the no-op it means to pin. tests/fake_engine.py is the shared stub
# and it answers both routes the way the engine does.
ready_key=ready-fake-key
mkdir -p "$t/home/Library/Application Support/Splash/api-keys"
printf '%s\n' "$ready_key" >"$t/home/Library/Application Support/Splash/api-keys/$PORT"
run_up() {
    ( cd "$t" && export HOME="$t/home" PATH="$t/bin:$PATH"
      env SPLASH_CMD=fake-splash MODEL="$1" MODEL_LOCAL="$t/models.local" MODEL_DIR="${2:-}" \
      sh "$ctl" up "$PORT" 2>&1 )
}
# ready_up <model> [model_dir] — hold the port with a stub serving <model>, run
# `up` against it, then let go; echoes `up`'s output, returns its exit status.
ready_up() {
    python3 "$repo/tests/fake_engine.py" --port "$PORT" --key "$ready_key" \
        --model "$1" >>"$t/ready.log" 2>&1 &
    ready_pid=$!; printf '%s\n' "$ready_pid" >"$t/ready.pid"
    i=0
    while [ $i -lt 40 ] && ! curl -sf -m 1 -H "Authorization: Bearer $ready_key" \
            "http://127.0.0.1:$PORT/v1/models" >/dev/null 2>&1; do
        sleep 0.25; i=$((i + 1))
    done
    run_up "$1" "${2:-}"
    rc=$?
    kill "$ready_pid" 2>/dev/null; wait "$ready_pid" 2>/dev/null
    ready_pid=''; rm -f "$t/ready.pid"
    return $rc
}
o=$(ready_up owner/unmapped "$t/nope"); rc=$?
case "$o" in
    *"server ready on :$PORT"*) [ $rc -eq 0 ] && ok "bad MODEL_DIR on a ready server: no-op, exit 0" || bad "no-op rc=$rc: $o";;
    *) bad "expected no-op, got: $o";;
esac
o=$(ready_up owner/empty-dir ""); rc=$?
case "$o" in
    *"server ready on :$PORT"*) ok "empty-dir mapping on a ready server: no note, no-op";;
    *) bad "expected no-op: $o";;
esac

echo "== syntax and help =="
sh -n "$ctl" && ok "sh -n splash-ctl" || bad "splash-ctl syntax"
sh -n "$repo/splash-up" && ok "sh -n splash-up" || bad "splash-up syntax"
( export HOME="$t/home"; sh "$ctl" help 2>/dev/null ) >"$t/help"
grep -q "MODEL_DIR" "$t/help" && grep -q "MODEL_LOCAL" "$t/help" && grep -q "splash-ctl model" "$t/help" \
    && ok "help lists MODEL_DIR / MODEL_LOCAL / model" || bad "help missing new knobs"
grep -q "MMPROJ" "$t/help" && grep -q "+mmproj=" "$t/help" \
    && ok "help lists MMPROJ and the '+mmproj=' suffix" || bad "help missing the projector knob"
grep -q "State lives in" "$t/help" && ok "help no longer truncates at line 50" || bad "help truncated"

echo
if [ $fail -eq 0 ]; then echo "ALL PASS"; else echo "FAILURES (fixture kept at $t)"; trap - EXIT INT TERM; exit 1; fi
