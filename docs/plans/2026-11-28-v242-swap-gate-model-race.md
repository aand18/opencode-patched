# Swap runbook: upgrading the running prod server (v2.3.2 -> v2.4.2)

Generic runbook for rolling the live prod `opencode serve` instance (the one this
agent rides, `:4096`) onto a newer build using `scripts/upgrade-prod.sh`, plus two
durable lessons learned on 2026-11-28. Personal paths, hostnames, internal model
and provider names, and ephemeral pids are deliberately omitted.

## What the swap does (invariants)

- The script **detaches (`setsid`)** before it stops prod, so it survives its own
  prod stop and the relaunch.
- It **gates** on a real PONG round-trip from the gate model, run on a *dev*
  instance over a *copy* of the prod DB, **before** prod is touched.
- On any post-stop failure it rolls back the binary **and** the DB from the
  pre-swap snapshot.
- The gate model (`--model`) must be the one the calling session actually uses;
  the script re-verifies it against `$OPENCODE_SESSION_ID` and aborts on mismatch.
- Never delete DB snapshots unless the operator explicitly asks.

## Procedure

1. Resolve the target tag from `origin` (release tags only); fetch it into
   `opencode-src`.
2. Build and stage the new binary under a versioned name.
3. `bash tests/upgrade-prod/run.sh` (default cases, no full DB copies). For a
   real-data rehearsal of the swap path, run `RUN_SWAP_E2E=1 bash tests/upgrade-prod/run.sh`.
4. `scripts/upgrade-prod.sh <new-binary> --model <provider/model>`:
   - `--check-only` first (skips the DB copy / dev instance),
   - then `--dry-run` (prod untouched; copies the whole prod DB),
   - then the real run, **detached**.
5. Read the per-run log (`/tmp/upgrade-prod-<ts>.log`) for the final `VERDICT:`
   sentinel; confirm `:4096` serves the new version.

## Lesson 1 — the model gate must poll for the *specific* model

**Symptom.** `--dry-run` aborted at the gate: the gate model reported as absent
under the new build, even though it serves fine once prod is up.

**Root cause.** A cold `Location` serves the built-in model catalog first, then
merges plugin/config-contributed custom providers ~1-2 s later. The old gate used
`wait_ready()`, which returned on the **first non-empty** `/api/model` and then
filtered once for the gate model — catching the built-in catalog before the custom
providers had merged in. Newer builds made that merge async; older builds loaded
providers synchronously, so the gate passed.

**Fix (in `scripts/upgrade-prod.sh`).** Add `wait_for_model()`, which polls
`/api/model` until the specific `(providerID, modelID)` is present (or a deadline),
and use it for the `model-present` and `prompt` model-gates. `health` keeps
`wait_ready` for plain liveness.

**Misleading dead end (do not repeat).** An earlier hypothesis — that the new
build "drops all custom providers" and that a plugin in the user config was the
cause — looked confirmed in isolation but was wrong. The config content and plugins
were innocent; the real cause was the timing race above. The lesson: a one-shot
client must poll for the specific model, not break on the first non-empty list.

## Lesson 2 — do not watch the swap from a child of the server it stops

`shell`-tool jobs and the agent loop run **under** the prod server. When the swap
SIGTERMs `:4096`, those children die mid-task and their results are lost. The swap
script itself survives because it `setsid()`s into a new session. So: launch it,
note the printed per-run log path, and **read that log after the fact** once the
server is back — do not poll the live endpoint from a child of it.

## Note on WSL disk headroom

On a WSL2 guest, `df`/`lsblk` report the ext4 filesystem *inside* the
`ext4.vhdx`, which can read far larger than the actual free space on the host
volume that stores the vhdx. For a disk-heavy step (a full DB copy), check the
**host** volume's free space, not the guest figure.