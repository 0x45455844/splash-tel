#!/bin/sh
# tests/models-json-writer.sh — gate for the models.json writer inside splash-up.
#
# What it protects: the row pi resolves its model from, and the one field this
# script is allowed to change. The contract in two sentences — splash-up keeps
# ONE row per provider and re-points its `id` to whatever it just served, but only
# when NO row already names that weight: the scout joins policy by id and takes the
# FIRST match, so a second row under one id would hand the served weight another
# row's sampling (round-1 finding, case 7). Everything else in the file is the
# author's, and a launch must leave it byte-identical.
#
# Two failures it exists to catch, both silent:
#   * appending a row per weight (the old behaviour): with two rows the strict id
#     join is back, so a swapped engine quietly loses hand-authored sampling;
#   * matching a provider by PORT ONLY, which on a box that declares a remote
#     engine on :8100 appends a local model id into the other Mac's catalogue;
#   * writing a `contextWindow` into a LOOPBACK row (case 8): every row this
#     writer creates is loopback by construction, so every one of them is a row
#     the scout re-registers at startup — see the case for why a number here is
#     the wrong place for the window.
#
# Run it after touching the PYEOF block in splash-up:
#
#     sh tests/models-json-writer.sh     # exits 0 and prints "ALL PASS"
#
# No engine, no pi, no box state: the writer is extracted from the script and run
# against fixture files in a throwaway directory.

set -u

repo=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
up="$repo/splash-up"

t=$(mktemp -d "${TMPDIR:-/tmp}/models-json-writer.XXXXXX") || exit 1
cleanup() { rm -rf "$t"; }
trap cleanup EXIT INT TERM

fail=0
ok()     { echo "  ok   $1"; }
bad()    { echo "  FAIL $1"; fail=1; }
# expect <label> <actual> <want>
expect() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 — got [$2] want [$3]"; fi; }
# says <label> <needle>   (against $out from the last writer call)
says()   { case "$out" in *"$2"*) ok "$1";; *) bad "$1 — output was: $out";; esac; }

# ------------------------------------------------------------- the writer ----
# Extracted, not copied: a second copy of the writer is a second answer, and the
# suite would then pin a file nobody runs.
sed -n "/<<'PYEOF'/,/^PYEOF$/p" "$up" | sed '1d;$d' > "$t/writer.py" || exit 1
[ -s "$t/writer.py" ] || { echo "  FAIL no PYEOF writer found in splash-up"; exit 1; }
blocks=$(grep -c "PYEOF" "$up")
expect "the extraction window is the whole writer (one PYEOF block)" "$blocks" "2"

run_writer() {  # run_writer <file> <model> <port> <key-ref> <provider>
	out=$(python3 "$t/writer.py" "$1" "$2" "$3" "$4" "$5" 2>&1) \
		|| { bad "writer exited: $out"; return; }
}

# get <file> <python expression rooted at the document>
get() { python3 -c "
import json,sys
print(json.dumps(eval('json.load(open(sys.argv[1]))'+sys.argv[2]), sort_keys=True))" "$1" "$2"; }

write_fixture() {  # write_fixture <file> <literal python dict for providers>
	python3 -c "
import json,sys
json.dump({'providers':$2}, open(sys.argv[1],'w'), indent=2)" "$1"
}

# --- 1. nothing declared yet: the provider and its one row get created -------
f="$t/fresh.json"
run_writer "$f" "unsloth/A:Q4" 8100 '!!key-ctl key --show 8100' Splash
expect "creates the provider on the loopback origin" \
	"$(get "$f" "['providers']['Splash']['baseUrl']")" '"http://127.0.0.1:8100/v1"'
expect "stores the key REFERENCE, never the secret" \
	"$(get "$f" "['providers']['Splash']['apiKey']")" '"!!key-ctl key --show 8100"'
expect "one stub row, reasoning and input included" \
	"$(get "$f" "['providers']['Splash']['models']")" \
	'[{"id": "unsloth/A:Q4", "input": ["text", "image"], "reasoning": true}]'
says "and says what it created" "created model unsloth/A:Q4"

# --- 2. a swap re-points the id and touches NOTHING else --------------------
write_fixture "$f" "{'Splash':{'baseUrl':'http://localhost:8100/v1','apiKey':'k','models':[\
{'id':'unsloth/A:Q4','reasoning':True,'input':['text','image'],\
'samplingParams':{'temperature':0.5,'top_p':0.95},'compat':{'requireUsage':True}}]}}"
run_writer "$f" "unsloth/B:Q6" 8100 'ignored' Splash
expect "a swap keeps exactly ONE row (appending would put the strict id join back)" \
	"$(get "$f" "['providers']['Splash']['models'].__len__()")" "1"
expect "…re-points the id to the weight just served" \
	"$(get "$f" "['providers']['Splash']['models'][0]['id']")" '"unsloth/B:Q6"'
expect "…leaves the hand-authored sampling alone" \
	"$(get "$f" "['providers']['Splash']['models'][0]['samplingParams']")" \
	'{"temperature": 0.5, "top_p": 0.95}'
expect "…leaves compat alone" \
	"$(get "$f" "['providers']['Splash']['models'][0]['compat']")" '{"requireUsage": true}'
expect "…leaves the author's baseUrl spelling alone" \
	"$(get "$f" "['providers']['Splash']['baseUrl']")" '"http://localhost:8100/v1"'

# --- 3. a steady state writes nothing ---------------------------------------
before=$(shasum "$f" | cut -d' ' -f1)
run_writer "$f" "unsloth/B:Q6" 8100 'ignored' Splash
expect "a launch that changes nothing leaves the file byte-identical" \
	"$(shasum "$f" | cut -d' ' -f1)" "$before"
says "…and says so" "untouched"

# --- 4. .bak is the pre-first-edit file, not the last one -------------------
bak="$t/bak.json"
write_fixture "$bak" "{'Splash':{'baseUrl':'http://localhost:8100/v1','apiKey':'k','models':[{'id':'unsloth/ORIGINAL:Q1'}]}}"
run_writer "$bak" "unsloth/SECOND:Q2" 8100 k Splash
run_writer "$bak" "unsloth/THIRD:Q3" 8100 k Splash
expect "the .bak keeps what was there before the FIRST change" \
	"$(get "$bak.bak" "['providers']['Splash']['models'][0]['id']")" '"unsloth/ORIGINAL:Q1"'
expect "…while the live row names the newest weight" \
	"$(get "$bak" "['providers']['Splash']['models'][0]['id']")" '"unsloth/THIRD:Q3"'

# --- 5. legacy extra rows: kept, reported, never joined into ---------------
legacy="$t/legacy.json"
write_fixture "$legacy" "{'Splash':{'baseUrl':'http://localhost:8100/v1','apiKey':'k','models':[\
{'id':'unsloth/A:Q4','samplingParams':{'temperature':0.5}},\
{'id':'unsloth/OLD:Q3','samplingParams':{'temperature':1.0}}]}}"
run_writer "$legacy" "unsloth/C:Q8" 8100 k Splash
expect "a second declared row is not deleted — its sampling was hand-typed by someone" \
	"$(get "$legacy" "['providers']['Splash']['models'].__len__()")" "2"
says "…but the launch says only the first is maintained" "only the first"
expect "…and the row that names a weight keeps its own id" \
	"$(get "$legacy" "['providers']['Splash']['models'][1]['id']")" '"unsloth/OLD:Q3"'

# --- 6. a port number does not identify a machine ---------------------------
remote="$t/remote.json"
write_fixture "$remote" "{'Splash2':{'baseUrl':'http://100.90.65.49:8100/v1','apiKey':'k','models':[{'id':'other/Mac'}]}}"
run_writer "$remote" "unsloth/A:Q4" 8100 k Splash
expect "a remote provider on :8100 is not the local one" \
	"$(get "$remote" "['providers']['Splash2']['models']")" '[{"id": "other/Mac"}]'
expect "…and the local entry is created beside it" \
	"$(get "$remote" "['providers']['Splash']['models'][0]['id']")" '"unsloth/A:Q4"'

# --- 7. a LEGACY row further down already names the served weight -----------
# The join returns the FIRST row whose id matches, so re-pointing row 1 here would
# put two rows under one id and hand the served weight row 1's sampling — the
# silent mis-sampling the single-row rule exists to remove. Review round 1 caught
# this and reproduced it against the extracted writer.
dup="$t/dup-join.json"
write_fixture "$dup" "{'Splash':{'baseUrl':'http://localhost:8100/v1','apiKey':'k','models':[\
{'id':'unsloth/A:Q4','samplingParams':{'temperature':0.5}},\
{'id':'unsloth/B:Q6','samplingParams':{'temperature':1.0}}]}}"
run_writer "$dup" "unsloth/B:Q6" 8100 k Splash
ids=$(python3 -c "
import json,sys
print(json.dumps([m['id'] for m in json.load(open(sys.argv[1]))['providers']['Splash']['models']]))" "$dup")
expect "launching a weight a later row already names invents no duplicate id" \
	"$ids" '["unsloth/A:Q4", "unsloth/B:Q6"]'
expect "…and the served weight keeps the sampling its OWN row names, not row 1's" \
	"$(get "$dup" "['providers']['Splash']['models'][1]['samplingParams']")" \
	'{"temperature": 1.0}'
says "…so the launch has nothing to write" "untouched"

# --- 8. the window belongs to the probe, not to this script ----------------
# A row carries `contextWindow` exactly when nothing probes it
# (ext-scout `models-json-bootstrap.md`). A row this script CREATES is loopback by
# construction — the create path writes `http://127.0.0.1:$PORT` — and the scout
# replaces a probed provider's whole model list at every startup, so a number
# written here is read only before the first probe. pi's compaction is driven by
# the model's window: too small and the session compacts early, too big and it
# dies on a context-length error. The re-point path tests no origin at all — it
# touches whatever row the named provider has — so the rule it obeys is the
# origin-free one: never state the window, neither on a loopback row (the probe
# owns it) nor on a remote one (its author does). The launcher knows the
# `--max-context` it passed; it does not own the row's number.
win="$t/window.json"
run_writer "$win" "unsloth/A:Q4" 8100 k Splash
expect "a created row carries NO contextWindow" \
	"$(get "$win" "['providers']['Splash']['models'][0].get('contextWindow')")" "null"
expect "…and no maxTokens either" \
	"$(get "$win" "['providers']['Splash']['models'][0].get('maxTokens')")" "null"

# The other half of the same silence: this script neither states the window nor
# wipes one. A row that had none must still have none after the re-point — the
# create path is not the only one that writes a row.
plain="$t/window-plain.json"
write_fixture "$plain" "{'Splash':{'baseUrl':'http://localhost:8100/v1','apiKey':'k','models':[\
{'id':'unsloth/A:Q4','samplingParams':{'temperature':0.5}}]}}"
run_writer "$plain" "unsloth/B:Q6" 8100 k Splash
expect "a re-point adds no window to a row that had none" \
	"$(get "$plain" "['providers']['Splash']['models'][0].get('contextWindow')")" "null"

# And it does not wipe one either: deleting a hand-typed number would delete
# whoever typed it. The numbers here are deliberately odd — a fixture that
# happened to match a launcher's own default would pass even if the writer wrote
# a window in (measured: it did, on the first draft of this case).
typed="$t/window-typed.json"
write_fixture "$typed" "{'Splash':{'baseUrl':'http://localhost:8100/v1','apiKey':'k','models':[\
{'id':'unsloth/A:Q4','contextWindow':200000,'maxTokens':4096}]}}"
run_writer "$typed" "unsloth/B:Q6" 8100 k Splash
expect "a re-point leaves a hand-typed window alone" \
	"$(get "$typed" "['providers']['Splash']['models'][0].get('contextWindow')")" "200000"
expect "…and the hand-typed maxTokens" \
	"$(get "$typed" "['providers']['Splash']['models'][0].get('maxTokens')")" "4096"
expect "…while the id still re-points to what was served" \
	"$(get "$typed" "['providers']['Splash']['models'][0]['id']")" '"unsloth/B:Q6"'

# The one row where the number IS load-bearing: a remote origin is in no probe
# list, so its window is the hand-author's to state and nobody else's to touch.
rwin="$t/window-remote.json"
write_fixture "$rwin" "{'Splash2':{'baseUrl':'http://100.90.65.49:8100/v1','apiKey':'k','models':[\
{'id':'other/Mac','contextWindow':262144,'maxTokens':16384}]}}"
run_writer "$rwin" "unsloth/A:Q4" 8100 k Splash
expect "the remote row keeps the window its author typed" \
	"$(get "$rwin" "['providers']['Splash2']['models'][0].get('contextWindow')")" "262144"
expect "…and the launch puts its own row on the loopback origin, not there" \
	"$(get "$rwin" "['providers']['Splash']['baseUrl']")" '"http://127.0.0.1:8100/v1"'
expect "…created with no window of its own" \
	"$(get "$rwin" "['providers']['Splash']['models'][0].get('contextWindow')")" "null"

# Naming the remote provider is the re-point path with no origin test in front of
# it — it finds the row by provider name — so the silence has to hold there too.
named="$t/window-named.json"
write_fixture "$named" "{'Splash2':{'baseUrl':'http://100.90.65.49:8100/v1','apiKey':'k','models':[\
{'id':'other/Mac','contextWindow':262144,'maxTokens':16384}]}}"
run_writer "$named" "unsloth/OTHER:Q9" 8100 k Splash2
expect "naming a remote provider still re-points only its id" \
	"$(get "$named" "['providers']['Splash2']['models'][0]['id']")" '"unsloth/OTHER:Q9"'
expect "…and writes no window into the remote row either" \
	"$(get "$named" "['providers']['Splash2']['models'][0].get('contextWindow')")" "262144"
expect "…nor a maxTokens over its author's" \
	"$(get "$named" "['providers']['Splash2']['models'][0].get('maxTokens')")" "16384"
expect "…creating no local provider on the way" \
	"$(get "$named" "['providers'].get('Splash')")" "null"

echo
[ $fail -eq 0 ] && echo "ALL PASS" || echo "FAILED"
exit $fail
