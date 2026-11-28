## opencode-patched fork (aand18/opencode-patched)

**Repo:** `/home/dev/opencode-patched/` (patches repo)
**Source:** `/home/dev/opencode-patched/opencode-src/` (separate git clone)
**Remotes (patches repo):** origin=aand18/opencode-patched, upstream=johnnymo87/opencode-patched.
**Remotes (opencode-src/):** origin=anomalyco/opencode — the release-tag source (`git ls-remote --tags origin | sed 's|.*refs/tags/||' | grep -E '^v[0-9]+\.[0-9]+\.[0-9]+$' | sort -V | tail -1`), upstream=johnnymo87/opencode, aand18=aand18/opencode.

**CRITICAL:** Default bash workdir is `/home/dev/opencode-patched` (patches repo). All opencode-src git commands MUST use `workdir="/home/dev/opencode-patched/opencode-src"` to avoid accidentally resetting the wrong repo.

**Pre-build gate (v2):** build only on a clean source tree. Before building, confirm the tag with `git -C opencode-src describe --tags` and that `git -C opencode-src status --porcelain` is empty. A dirty tree (typically `bun.lock`, which the prior build's `bun install` rewrites) means the output is not a faithful build of the tag — restore it (`git -C opencode-src restore <path>`) so the status is empty, then build.

**Build (v2 — what prod runs, vanilla):** `OPENCODE_VERSION=<X.Y.Z> OPENCODE_CHANNEL=latest bun run --cwd packages/cli build --single` — both vars are required; the version number is never pinned here, look it up: target tag from origin (above), live prod binary via `readlink /proc/$(ss -tlnpH | grep -oP ':4096\s.*pid=\K[0-9]+' | head -1)/exe`, tree via `git -C opencode-src describe --tags`.
- v2 restructure: the package is `packages/cli` (`@opencode/cli`), not `packages/opencode`; output is `packages/cli/dist/cli-linux-x64/bin/opencode` (the target name uses `cli` where v1 used `opencode`). Layout verified 2026-10-05; build flags live in `packages/cli/script/build.ts`.
- v2 needs bun `^packageManager` (root `package.json`; 1.4.4 since v2.1.4) — an older host bun hard-fails `packages/script`. Host bun is 1.4.4 (since Nov 2026); if it ever falls behind, `npm i --prefix /tmp/bun144 bun@<ver>` and PATH-prepend for the install + build only. After a tag move, run `bun install` with that bun version before the first v2 build — `node_modules`/`dist` lag the checkout, and build.ts spawns `bun install` itself.
- Channels are `latest`/`beta`/`dev` (not `prod`). `latest` maps to the plain `opencode.db`, writes `service.json`, and defaults the service port to 0xc0de (49374) — a second instance must set `OPENCODE_DB`. Plain `serve` runs `--service=false` (no registration).
- Server password env is `OPENCODE_PASSWORD`; `OPENCODE_SERVER_PASSWORD` is the fallback (`packages/cli/src/env.ts`).
- Unpatched v2 builds are named `opencode-v{VERSION}-{CHANNEL}-{TIMESTAMP}` — no `patched` infix.

**After build:**
1. Stage the build output under a versioned name — the durable copy that survives later tag moves and forms the rollback pool: `cp opencode-src/packages/cli/dist/cli-linux-x64/bin/opencode ~/.opencode/bin/opencode-v{VERSION}-{CHANNEL}-{TIMESTAMP}` (naming above; timestamp from `--version` output).
2. Backup database with sqlite online backup API (plain `cp` MISSES the WAL tail — verified 2026-08-09: cp-backed .bak was 50 messages/12 min stale while live db is in WAL mode): `sqlite3 ~/.local/share/opencode/opencode.db ".backup $HOME/.local/share/opencode/opencode.db.bak.{TIMESTAMP}"` (note: sqlite3 does NOT expand `~` in the .backup target; use `$HOME` or absolute path)
   Each upgrade leaves a full snapshot next to the DB (~4.9 GB as of 2026-11-28). Never delete a snapshot unless the user explicitly asks for it in the current session; when they do, the removal is a manual step, not script logic: keep the newest 3, confirm the live `opencode.db`/`-wal` are not in the candidate list, check `fuser` for open handles, then remove.

**Dev (v2 source, no build):** `bun run dev` (server from source), `bun run dev:vite` / `dev:web` (web app) — scripts in root `package.json`. The `dev:live` scripts wire `OPENCODE_PASSWORD` and `--server` from the running service.

**v1 patch stack (obsolete; archived 2026-11-27):** `patches/apply.sh` header is the source of truth for patch set, apply order, dependency constraints, and dropped patches. Build/dev/roll-forward/align/patch-order/UI-toggle details + the former README patch record: `docs/archive/v1-patch-stack.md`; the v1-era step-by-step runbook: `docs/archive/2026-08-10-upgrade-procedure-opencode-and-patches.md`.

**Workflows — v2 release roll-forward (the flow prod runs today):** look up the newest tag (Remotes above) → fetch into opencode-src → **Build (v2)** above → stage per **After build** → `bash tests/upgrade-prod/run.sh` (`RUN_SWAP_E2E=1` before shipping any change to the swap path) → swap with `scripts/upgrade-prod.sh` (next section).

Swapping the **running prod binary** (:4096) without a manual restart: `scripts/upgrade-prod.sh <new-binary> --model <providerID/modelID>`.
- Invariants: the gate demands a real PONG round-trip on `--model` from a dev instance running over a copy of the prod DB **before prod is touched**; any failure after prod stops restores the DB backup and relaunches the previous binary. Flow and flags: `./scripts/upgrade-prod.sh --help`.
- Use `--check-only` first — it skips the DB copy / dev instance entirely; the full `--dry-run` copies the whole prod DB (multi-GB).
- The swap moves `:4096` only. The `:49374` `serve --service` daemon keeps whatever binary it booted with and hosts **only** sessions attached to it — on this box none are (retired 2026-11-19, e2e-verified; a respawn via PATH takes the symlink), and prod sessions ride `:4096`. Which server your own session rides is read from ancestry: `readlink /proc/$PPID/exe` walked up to a listener pid from `ss -tlnpH`. Mechanism and version-skew consequences: `docs/research/autoupdate-mechanism.md`.
- On verified success step 8 repoints `~/.opencode/bin/opencode` → the new binary (`--path-symlink <path>` overrides; empty disables). `~/.local/bin/opencode` → that symlink is the PATH entry client respawns resolve; timestamped binaries are never removed by the script.
- At boot, prod is started by the **systemd user unit** `opencode-prod.service` (linger enabled; WSL `systemd=true`): `ExecStart=%h/.opencode/bin/opencode serve --hostname 0.0.0.0 --port 4096`, secrets from `~/.config/opencode/prod.env` (0600), `Restart=no` — during a swap the script SIGTERMs the server, and systemd must not respawn an unverified build; the unit takes over again at the next boot (verified on isolated :4121, 2026-11-23). For any manual start, go through the `~/.opencode/bin/opencode` symlink — a versioned filename in shell history left prod on v2.2.6 from Nov 21 until the Nov 23 swap.
- `--model` names the model that must keep working — pass the one the calling session uses. Resolve it from `$OPENCODE_SESSION_ID` via `GET /api/session/{id}` (`model.providerID`/`model.id`) before invoking; the script verifies `--model` against it and aborts on mismatch — never reuse a remembered model.
- Run `--dry-run` first (foreground, prod untouched); the real run detaches so it survives its own prod stop. Progress: the detach message names the per-run log; `/tmp/upgrade-prod.log` is a symlink to the newest one; the last line of every run is a `VERDICT:` sentinel.
- Exercise the destructive path against a throwaway instance instead of prod: `--prod-port 4120 --config-file … --last-good …`.

**Gotchas:**
- opencode-src is kept at a pristine tag checkout — 0 modified expected (`git -C opencode-src describe --tags` says which). Build patched variants in a worktree (`git worktree add ../<name> <tag>`) and keep this tree at a tag, so a patch experiment never costs the tree
- Patches repo shows spurious "modified" files from CRLF/autocrlf stat-cache noise — running `bun install` or writes to tracked files resets them; skip unrelated noise when staging

**The live HTTP surface is v2's `/api/…`, not the v1 `/session` routes** (the v1 tree cost a wrong turn on 2026-10-24):
- Live surface is `/api/…`: `POST /api/session` (create, `{model:{providerID,id}}`), `POST /api/session/{id}/prompt` (`{text}` — admits only), `GET /api/session/{id}/message`, `POST /api/experimental/session/{id}/wait` (blocks until the agent loop is idle — the completion signal), `GET /api/model?directory=`, `GET /api/info` (version/pid — the useful liveness probe). Legacy `POST /session` returns 405.
- `Model.Ref` is `{id, providerID}`, not `modelID`; assistant messages carry `model` plus `content[]`.
- A fresh `serve` binds its port before location plugins activate and answers 503 `Location plugins did not finish activating` for ~10–45 s — poll for readiness. `/global/health` and `/health` return the SPA HTML catch-all, not JSON.
- Other tags read with `git show <tag>:<path>` — all v2 tags are fetched locally. Before computing any cross-tag delta, check `git -C opencode-src rev-parse --is-shallow-repository`: a shallow clone makes `merge-base` fail and tag logs count 1 (cost six calls on 2026-11-08); fix with `git fetch --unshallow origin`.
