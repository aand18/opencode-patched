#!/usr/bin/env bash
# Post-swap re-drive primitive — the thing that brings the agent's own session
# back without the operator prompting. A plain `opencode serve` successor never
# runs the managed boot-time restart sweep (packages/core/src/session/execution/
# restart.ts only fires for --service/embedded hosts), so a session that rode
# :4096 and was cut when prod stopped stays halted. The swap script re-creates
# the sweep's exact action — POST /api/session/{id}/synthetic (admits a
# model-visible notice AND wakes the loop; packages/core/src/session/synthetic.ts:47)
# — via probe.py's `synthetic` mode, called from the EXIT trap.
#
# This case proves that primitive against a throwaway server with the REAL
# embedded probe.py: create a session, re-drive it, and assert a full assistant
# turn actually runs (a PONG reply appears). Gated by RUN_SWAP_E2E: it gates
# through the co-resident tabbyAPI server like the other prompt cases.
set -u
. "$(dirname "$0")/lib.sh"
suite_baselines
trap case_teardown EXIT
case_root synthetic >/dev/null
require_port_free 4121
PORT=4121
MODEL="${GATE_MODEL:?run.sh/lib.sh must resolve the gate model first}"
PROVIDER="${MODEL%%/*}"; MNAME="${MODEL#*/}"
DB="$H_CASE/synth.db"; register_db "$DB"
PW="$(harness_pw)"
umask 077; printf 'OPENCODE_SERVER_PASSWORD=%s\0' "$PW" >"$H_CASE/probe-env"; chmod 600 "$H_CASE/probe-env"
ENF="$H_CASE/probe-env"

# the REAL embedded probe.py, extracted from the script under test
awk '/probe\.py.*<<.PY./{f=1;next} f&&/^PY$/{f=0} f' "$REPO/scripts/upgrade-prod.sh" >"$H_CASE/probe.py"
PROBE=(python3 "$H_CASE/probe.py")

# netrc helpers: the throwaway password never reaches argv
NRC="$H_CASE/nrc"; : >"$NRC"; chmod 600 "$NRC"
printf 'machine localhost login opencode password %s\n' "$PW" >"$NRC"
post() { curl -s -n --netrc-file "$NRC" -X POST -H 'Content-Type: application/json' --data "$2" "http://localhost:$PORT$1"; }
get()  { curl -s -n --netrc-file "$NRC" "http://localhost:$PORT$1"; }
enc=$(python3 -c 'import urllib.parse,sys; print(urllib.parse.quote(sys.argv[1]))' "$REPO")

start_throwaway "$BIN_V232" "$PORT" "$DB" || exit 1

# ensure the gate model merged into the throwaway's cold Location before driving
"${PROBE[@]}" model-present "http://127.0.0.1:$PORT" "$ENF" 20 "$PROVIDER" "$MNAME" "$REPO" 90 \
  || { fail "gate model $MODEL never loaded on the throwaway — the synthetic assertion would be vacuous"; exit 1; }

# create a throwaway session, then re-drive it via the NEW synthetic mode
SID=$(post "/api/session?directory=$enc" "{\"model\":{\"providerID\":\"$PROVIDER\",\"id\":\"$MNAME\"}}" \
  | python3 -c 'import json,sys; print((json.load(sys.stdin).get("data") or {}).get("id",""))')
[[ "$SID" == ses* ]] || { fail "could not create a throwaway session (got '${SID:-<none>}')"; exit 1; }
pass "created throwaway session $SID"

out=$("${PROBE[@]}" synthetic "http://127.0.0.1:$PORT" "$ENF" 30 "$SID" "Reply with exactly: PONG" "$REPO" 30)
echo "  synthetic mode: $out"
grep -q "synthetic: admitted to session $SID" <<<"$out" || { fail "synthetic mode did not admit the notice: $out"; exit 1; }

# the wake must drive a real agent turn: poll for an assistant PONG (no /wait
# dependency — the wake is advisory, so poll like the gate's own read loop)
pong=""
for _ in $(seq 1 90); do
  pong=$(get "/api/session/$SID/message?directory=$enc" | python3 -c 'import json,sys
try:
    d = json.load(sys.stdin)
except Exception:
    d = {}
for m in (d.get("data") or []):
    if m.get("type") == "assistant" and not m.get("error"):
        t = " ".join(c.get("text", "") for c in (m.get("content") or []) if c.get("type") == "text")
        if "PONG" in t.upper():
            print("yes"); break
')
  [[ "$pong" == "yes" ]] && break
  sleep 2
done
if [[ "$pong" == "yes" ]]; then
  pass "synthetic wake drove a full agent turn: session $SID answered PONG"
else
  fail "no PONG after the synthetic wake (180s) — /synthetic admitted the notice but did not resume the loop"
fi
echo "case-synthetic: assertions complete"
exit 0