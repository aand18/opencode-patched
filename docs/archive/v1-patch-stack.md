# v1 patch stack — archived

Archived 2026-11-27 from `AGENTS.md`. The tree moved to v2 on 2026-10-25; these
sections describe the obsolete v1 build/dev/roll-forward flow and are kept for
history and for the rare pass over the old tags. `patches/apply.sh` remains the
source of truth for the patch set itself.

## Build (v1 patch stack — obsolete; tree moved to v2.1.4 on 2026-10-25)

`OPENCODE_VERSION=1.18.32 OPENCODE_CHANNEL=prod bun run --cwd packages/opencode build`
- **Fast path (local iteration): append `--single`** — builds only the current platform (`opencode-linux-x64`) instead of all 12 targets. Verified 2026-08-30: ~29 s vs ~5 min for the full build, smoke test included. Use for patch iteration; the full multi-target build is only needed for release/publishing. Optional extra: `--skip-install` additionally skips the cross-platform `bun install --os="*"` steps — only safe when dependencies have not changed since the last `bun install`.
- `OPENCODE_VERSION` MUST be set to a version that exists on npm (e.g., `1.18.32`), otherwise plugin dependency resolution will fail: `@opencode-ai/plugin@0.0.0-prod-...` 404s on npm.
- After switching to a new release tag, run `bun install` first — v1.18.15+ vendors `@opencode-ai/client` as a tarball (`packages/app/vendor/`), and without it the app build fails on `@opencode-ai/client/promise` resolution.
- Without `OPENCODE_CHANNEL=prod`, channel defaults to git branch name (non-prod), which defaults the new UI layout to `true` and hides the old UI toggle.
- Binary output: `packages/opencode/dist/opencode-linux-x64/bin/opencode`
- Binaries stored at: `~/.opencode/bin/`

## Dev (v1 patch stack — obsolete)

Run the patched source directly — no binary build needed for testing changes/patches. `./dev-serve.sh` (repo root) mirrors the built binary: same env (`OPENCODE_SERVER_PASSWORD`, `OPENCODE_DB`) + `serve --hostname 0.0.0.0 --port 4096 --mdns`. Edit a file → `Ctrl-C` → rerun.
- Command is `bun --conditions=browser --define 'OPENCODE_VERSION="1.18.32"' --define 'OPENCODE_CHANNEL="prod"' <src>/packages/opencode/src/index.ts serve …`. Run the file **directly** (`bun [flags] file.ts`), not `bun run file.ts` — `--define` is not a `bun run` subcommand flag (it prints usage and exits).
- The `--define` flags mirror the prod binary (source otherwise falls back to `version="local"`, `channel="local"`); keep `channel=prod` or the new-UI layout default flips.
- **Web UI:** source mode proxies it from `https://app.opencode.ai` — the embedded `opencode-web-ui.gen.ts` only resolves under `Bun.build` (a no-`./` import specifier). Fine for backend/patch testing (UI still hits your patched API); run `bun run dev:web` (Vite) separately for the patched UI. The backend's own port therefore never shows local session-ui/app changes — always verify UI patches in the Vite dev UI.
- `OPENCODE_MODELS_DEV` is unset at source, so the first model-list load fetches `models.opencode.ai` (5-min cache under `Global.Path.cache`).
- Overrides: `DEV_SERVE_HOST`, `DEV_SERVE_PORT`, `DEV_SERVE_MDNS` (0/1), `OPENCODE_SERVER_PASSWORD`, `OPENCODE_DB`, `DEV_SERVE_NO_AUTH` (0/1). Extra args forward to `opencode serve`.
- Testing without a password: `DEV_SERVE_NO_AUTH=1` unsets `OPENCODE_SERVER_PASSWORD` (server auth is skipped when it is unset/empty), so dev servers can be added in the dev UI with no credentials. Testing-only — prod always keeps its password.
- Dev database: never point a dev backend at the prod DB file (SQLite lock contention with the prod server). Copy it to tmp first via the online backup API — plain `cp` misses the WAL tail: `sqlite3 $HOME/.local/share/opencode/opencode.db ".backup /tmp/opencode-dev.db"`, then `OPENCODE_DB=/tmp/opencode-dev.db`. Re-copy when the copy goes stale (prod keeps changing).
- Cleanup when done: stop the dev backend + Vite dev UI, then `rm -f /tmp/opencode-dev.db*` (also removes `-wal`/`-shm` sidecars). Optionally remove the test server entries in the dev UI server picker.
- Dev UI against prod backend: works from desktop only — the CORS allowlist covers any `http://localhost:<port>` origin, so the Vite dev UI can add `http://localhost:4096` (+ password) with no restarts. From a LAN IP it is blocked (prod can't take `--cors` without a restart — don't). Sensible only for read-only checks of display-only changes when versions match (verified 2026-09-04: prod binary and source both at v1.18.21); the dev UI can otherwise issue real mutations (prompts, revert, fork, delete) against prod sessions, so interactive testing stays on the dev backend.
- LAN testing: backend CORS allowlist defaults to localhost / 127.0.0.1 / tauri / `opencode.ai` only — a dev UI opened from another device (phone via LAN IP) shows "could not connect" until the exact UI origin is passed, e.g. `DEV_SERVE_PORT=4097 ./dev-serve.sh --cors http://192.168.88.11:4098` (verified 2026-09-04).
- Adding the server in the dev UI: server picker → "Servers" → Add server → address `http://<host>:<port>` (name optional, username optional defaulting to `opencode`, password = `OPENCODE_SERVER_PASSWORD`), then set it as default server.
- Auto-populate (dev UI only, `packages/app/src/entry.tsx`): `VITE_OPENCODE_SERVER_HOST` / `VITE_OPENCODE_SERVER_PORT` at vite startup set the initial server (default `localhost:4096`) — e.g. `VITE_OPENCODE_SERVER_HOST=192.168.88.11 VITE_OPENCODE_SERVER_PORT=4097 bun dev -- --port 4098`. Credentials via `?auth_token=<base64("user:password")>` (seeded as Basic auth, stripped from the URL after read). Caveat: a previously stored `defaultServerUrl` in that browser's localStorage wins — clear it or re-pick the server.
- **Mobile Web UI testing — dev backend `:4097` + dev UI `:4098` (verified 2026-09-04, prod `:4096` untouched throughout):**
  1. Fresh prod copy (stop dev backend first if it holds the file): `sqlite3 $HOME/.local/share/opencode/opencode.db ".backup /tmp/opencode-dev-4097.db"`
  2. Dev backend (no password, LAN CORS for the phone UI): `DEV_SERVE_PORT=4097 DEV_SERVE_MDNS=0 DEV_SERVE_NO_AUTH=1 OPENCODE_DB=/tmp/opencode-dev-4097.db ./dev-serve.sh --cors http://192.168.88.11:4098` (drop `--cors` for desktop-only testing)
  3. Dev UI (pre-pointed at the dev backend so the phone needs no manual server add): `VITE_OPENCODE_SERVER_HOST=192.168.88.11 VITE_OPENCODE_SERVER_PORT=4097 bun dev -- --port 4098` from `opencode-src/packages/app`
  4. On the phone open `http://192.168.88.11:4098` (desktop: `http://localhost:4098`); the `:4097` dev backend is already the default server and needs no credentials; validate against sessions containing the relevant tool calls
  5. Iterate: UI edits hot-reload via Vite (phone needs only a refresh); backend edits need dev-backend restart; re-copy the DB when it goes stale
  6. Cleanup per above when done

## Roll forward to a new upstream release (v1 patch stack)

1. Fetch new tag into opencode-src (detached HEAD at tag; create local tag from FETCH_HEAD)
2. Run `bun install` (v1.18.15+ vendors `@opencode-ai/client` tarball)
3. `./patches/apply.sh opencode-src` — fix/rebase any failing patch, verify fresh-clone apply (37/37 at v1.18.32)
4. Build, install binary (versioned name + `.bak.{TIMESTAMP}` DB backup)
5. Update version pins: `AGENTS.md`, `README.md`, `apply.sh` header
6. Commit in patches repo only (never commit in opencode-src)

## Align with johnnymo87/opencode-patched upstream/main (v1 patch stack)

1. `git fetch upstream` (johnnymo87) in patches repo; diff `upstream/main` patches vs ours
2. Per patch: adopt (rebased into our stack) / skip (only if verified heavy friction at current tag) / drop (user preference)
   - **USER-REQUESTED EXCLUSIONS (diverge from parent intentionally, documented here):** `gemini-empty-parts.patch` (PR #28669), `vim.patch` (PR #12679), `opus5-adaptive-thinking.patch` (cherry-pick #38757) — upstream still carries them; we drop per user preference.
   - All other parent patches are adopted (as of 2026-08-23: `db-isolation-guard`, `message-serve-provenance`, `tui-door-attach`, `tui-reconcile-bound` all adopted; `retry-cap` dropped as upstreamed `c78986831c` with stricter `MAX=5`; as of 2026-09-28: `permission-refresh-per-step`, `tui-message-scroll` adopted byte-identical; `sse-cancel-rejection` not adopted — sunset, already upstreamed as PR #44944 in v1.18.32).
   - Local-only patches kept as safety (parent does not carry, still useful at v1.18.32): `vcs-untracked-normal` (VCS crash), `revert-orphan-parents` (#38864).
3. Update `apply.sh` header + README table; verify clean-clone apply + build before committing

## New UI patches (web app, v1 patch stack)

Verify cosmetics live BEFORE cutting the patch — swap
classes in the running app via chrome-devtools `evaluate_script` and measure the
result (e.g. element `scrollWidth` vs `offsetWidth`), which is much cheaper than a
build/install cycle. Tailwind arbitrary-value classes (`w-[360px]`) beat non-important
inline `style` in live DOM tests — use `!important` to override them. Record the
measured sizing basis (real strings + max width) in the `apply.sh` header comment so
rebase/re-derivation has a why, not a guess.

## Patch dependency order (v1 apply.sh)

#9 after #4, #22 after #6, #19 after #16, #17 after #7, #21 last, #24 after #3 (see header for all). Legacy 24-patch stack was #11 after #10 etc.

## VCS large repo fix (v1, v1.18.3+)

`vcs-untracked-normal.patch` switches `git status --untracked-files=all` to `--untracked-files=normal` and filters directory entries. Prevents CPU saturation and VCS crash on repos with many untracked files (upstream #33928, #21699, #3176).

## UI toggle bug (v1.18.x)

The "New layout" toggle in Settings → General is hidden by default because `layoutTransitionEligible` defaults to `false` and nothing ever sets it to `true`. To show the toggle and switch to old layout, run in browser console:
```javascript
const s = JSON.parse(localStorage.getItem("settings.v3") || "{}");
s.general = s.general || {};
s.general.layoutTransitionEligible = true;
s.general.newLayoutDesigns = false;
localStorage.setItem("settings.v3", JSON.stringify(s));
location.reload();
```

---

## README patch record (archived 2026-11-28)

Moved verbatim from `README.md` when it was rewritten for the v2 flow. This is the only
docs copy of the 37-patch summary table, implementers, details, independence matrix,
dropped-patch highlights, v1 installation/build commands, and the per-patch rebase +
sunset guides. `patches/apply.sh` header remains the operative source of truth for the
patch set and the full dropped ledger. Original README heading levels demoted one step.

### Patch stack

Patches live in `patches/` and are applied in order by `patches/apply.sh`.
The header of that script is the source of truth for the patch set, apply
order, dependency constraints, and the dropped-patch ledger. The table below
is a summary.

| # | Patch | Origin | What it does |
|---|-------|--------|--------------|
| 1 | `tool-fix.patch` | upstream PR #16751 | synthetic step-start boundaries (tool_use/result mismatch) |
| 2 | `cache-thinking-skip.patch` | upstream PR #17883 | cache breakpoints scan past trailing thinking/reasoning blocks |
| 3 | `sqlite-foreign-key-wrap.patch` | local | catch nested/wrapped FK constraints on modern error wrappers |
| 4 | `event-session-scope.patch` | local | optional `?session_ids=` filter on `GET /event` (pool-of-K serves) |
| 5 | `createnext-readback.patch` | local | `Session.createNext` reads durable row back after `Created` |
| 6 | `serve-lease.patch` | local | serve-side session-lease participation (routing-lease CAS, heartbeat, fenced run loop; `OPENCODE_ROUTING_DB`-gated) |
| 7 | `attach-route-resolve.patch` | local | pool-aware `opencode attach` + per-attempt SSE teardown (leak fix) |
| 8 | `bootstrap-disposed-filter.patch` | local | filter + debounce TUI disposed storm |
| 9 | `event-cold-start-directory.patch` | local | fix cold-start live-delivery race (apply after #4) |
| 10 | `project-copy-debounce.patch` | local | single-flight dedup + concurrency cap on `ProjectCopy.refresh` |
| 11 | `step-end-diff-bound.patch` | local | bound step-end summary diff to prevent CPU pin freeze |
| 12 | `globalbus-maxlisteners.patch` | local | uncap GlobalBus listener ceiling |
| 13 | `event-log-gate.patch` | local | gate durable event log behind `OPENCODE_EXPERIMENTAL_WORKSPACES` |
| 14 | `compaction-bounded-load.patch` | local | bound prompt-loop message load to compaction window |
| 15 | `available-cache.patch` | local | herd-collapse cache for CatalogV2 provider/model availability |
| 16 | `session-door-routes.patch` | local | `?session_ids=` on `event.subscribe` schema + session-scoped permission/question routes |
| 17 | `tui-door-attach.patch` | parent `johnnymo87` | Phase 8 front-door TUI: session-scoped `/event?session_ids=` + door-owned REST (apply after #7) |
| 18 | `tui-door-tests.patch` | local | client contract test for session-scoped door SDK |
| 19 | `session-mcp-routes.patch` | local | session-scoped MCP status/connect/disconnect routes (apply after #16) |
| 20 | `tui-mcp-dialog.patch` | local | MCP status/connect/disconnect dialog UI |
| 21 | `tui-reconcile-bound.patch` | parent `johnnymo87` | bound TUI pending-reconcile, proceed degraded after N=3 (apply last) |
| 22 | `registry-port-fence.patch` | local | PID fence on serve pool slots (apply after #6) |
| 23 | `plugin-loader-observability.patch` | local | structured plugin load-failure logging |
| 24 | `message-serve-provenance.patch` | parent `johnnymo87` | stamp serve provenance on assistant rows for sweeper (apply after #3) |
| 25 | `db-isolation-guard.patch` | parent `johnnymo87` | refuse DB open when `XDG_DATA_HOME` isolation requested but `OPENCODE_DB` outside it |
| 26 | `vcs-untracked-normal.patch` | local | respect `.gitignore`, prevent VCS crash on large repos (parent does not carry; kept as local safety) |
| 27 | `revert-orphan-parents.patch` | local | reparent orphaned messages after `/undo` revert cleanup (upstream #38864; parent does not carry; kept) |
| 28 | `status-popover-widen.patch` | local | widen status popover 360px → 600px so plugin/MCP identifiers aren't truncated to their URL/path prefix |
| 29 | `plugin-outdated-indicator.patch` | local | plugin version/outdated indicator: `GET /plugin` route + `isOutdated` (semver vs latest stable) + status-popover plugin tab (targeted v2 SDK additions, not full regen) |
| 30 | `sse-heartbeat-4s.patch` | local | lower SSE heartbeat tick 10s → 4s (prevents WSL2 NAT idle-kill of idle SSE streams) (apply after #5) |
| 31 | `ui-asset-compression-cache.patch` | local | embedded UI assets: gzip-eligible body (2,741,090 B → 814,864 B gz) + cache-control (hashed `assets/*` immutable, stable names no-cache) |
| 32 | `popover-nested-overlay.patch` | local | popover dismiss: focus/pointer inside a portaled overlay opened from within the popover (e.g. plugin version menu) no longer closes the popover |
| 33 | `generic-tool-expand.patch` | local | expandable generic (unknown/MCP/custom) tool calls: bordered card, input + JSON-object output as key/value rows (no JSON blob), other output as Markdown, separator instead of labels, per-section copy |
| 34 | `mobile-landscape-theater.patch` | local | short-landscape theater for touch phones: hide titlebar + mobile tabs + composer (unlayered CSS), auto-fullscreen push with first-tap capture, once-per-load hint pill; Context button toggles the side panel so stuck review is closable (apply after #29) |
| 35 | `heic-support.patch` | local | phone HEIC photo attach end-to-end (unified from heic-images + heic-images-v2 + heic-images-csp + heic-converting-toast): whitelist heic/heif in v1 + v2 attach pipelines, HEIC → JPEG via lazy heic2any (WASM, capped at 2000px, resilient export resolution), CSP worker-src + unsafe-eval for its blob worker, persistent converting toast; hardcoded English copy per i18n waiver; canvas smoothing=high measured ≈ photon CatmullRom legibility (multi-step halving byte-identical in Chrome, not adopted) (apply after #31) |
| 36 | `permission-refresh-per-step.patch` | parent `johnnymo87` | re-read `session.permission` at the top of every run-loop step so a mid-run MCP grant takes effect (order-independent) |
| 37 | `tui-message-scroll.patch` | parent `johnnymo87` | scroll the TUI to a specific message (`POST /session/:id/scroll-to-message`, session-scoped; reactive effect fires when the message exists) (apply after #19) |

Dependency constraints: #9 after #4, #22 after #6, #19 after #16, #17 after #7, #21 last, #24 after #3, #30 after #5, #34 after #29, #37 after #19.

#### Patch implementers

Model that implemented each patch (#1–32 predate attribution — unknown):

| Patch | Implemented by |
|-------|---------------|
| 33 `generic-tool-expand.patch` | Muse Spark 1.3 (Xhigh) |
| 34 `mobile-landscape-theater.patch` | Muse Spark 1.3 (Xhigh) |
| 35 `heic-support.patch` | Muse Spark |
| 1–32 | unknown |

### Patch details

Detailed writeups for the patches shared with the upstream fork
(johnnymo87/opencode-patched).

#### Adopted from parent `johnnymo87` (2026-08-23 alignment to `853da6382`)

- **`tui-door-attach.patch` + `tui-reconcile-bound.patch`** — Phase 8 front-door TUI + bound reconcile (workstation-mlve / fdb1). Door owns `GET /event?session_ids=` and `session/` REST routing, TUI drops pigeon `/route` self-resolve; reconcile after `N=3` proceeds degraded with slow-cadence retry. Verified at `v1.18.21`: both apply clean on top of full stack, 6 + 9 files, no conflict with `attach-route-resolve`/`tui-mcp-dialog`. Heavy but order-independent except #21 last.

- **`message-serve-provenance.patch`** — stamps `{serveId,invocationId,port,pid}` into assistant rows via `projector.ts:75` (gated on `OPENCODE_SERVE_ID` + `/proc/self/cgroup` containing `opencode-serve@<port>.service`), so sweeper can finalize orphans promptly instead of ~24h. Disjoint from `sqlite-foreign-key-wrap` (different hunks), applies clean at `v1.18.21`, adds 4 files/340 lines + 16 tests. Useful for phantom-busy sweeper.

- **`db-isolation-guard.patch`** — `packages/core/src/database/database.ts:42` + new `isolation.ts` (incident 2026-08-14). `OPENCODE_DB` absolute wins over `XDG_DATA_HOME`, so throwaway `XDG_DATA_HOME` copy recipe left DB on prod; guard refuses when `XDG_DATA_HOME` set and `OPENCODE_DB` outside it (escape `OPENCODE_DB_ALLOW_FOREIGN_XDG=1`). Armed only when `XDG_DATA_HOME` set (prod pool has it unset), so no break. Applies clean at `v1.18.21`, order-independent, 1 + 184 lines, 14 tests.

- **`retry-cap.patch` dropped** — upstream `c78986831c` in `v1.18.17` now caps at `RETRY_MAX_RETRIES=5` with `RETRY_JITTER_FACTOR=0.25` (`packages/opencode/src/session/retry.ts:31`); parent tombstone 4 says do not re-litigate `5-vs-8`. Verified at `v1.18.21`: cap present, so local `5->8` bump removed to align.

#### Adopted from parent `johnnymo87` (2026-09-28 alignment to `ef55b9d76`, tracked tree `v1.18.32`)

- **`permission-refresh-per-step.patch`** — re-reads `session.permission` at the top of every run-loop step (`session/prompt.ts` + test). A run outlives its prompt, so a mid-run `PATCH /session/:id` grant stayed invisible until the run ended. Adopted byte-identical; `--check` clean on `v1.18.32` over the full stack, carried test passes. Order-independent.

- **`tui-message-scroll.patch`** — scrolls the TUI to a specific message (`POST /session/:id/scroll-to-message`, session-scoped so the front door owner-routes it; reactive effect fires when the message exists). Adopted byte-identical; `--check` clean on `v1.18.32` over the full stack, 42 carried tests pass. Must apply after #19 (shared session route files, disjoint regions); generated SDK types hand-carried, no wholesale regen (cf. #29).

- **`sse-cancel-rejection.patch` NOT adopted** — sunset condition met: parent carries it as a backport of upstream PR #44944 with instructions to drop once the tracked tree contains it. `v1.18.32` contains it (verified by content: both `wrapSSE` sites already read `reader.cancel(err).catch(() => {})`).

- **Ported parent improvements to shared patches** — `createnext-readback`: `Effect.orDie` on the readback (missing row = broken invariant, never-channel); `event-log-gate` test: `event.seq` → `event.durable?.seq` (publish returns the seq under `durable` on this line — the old assertion is `undefined`).

#### Cache thinking-skip (`cache-thinking-skip.patch`)

Upstream `applyCaching` marks the conversation cache breakpoint on
`msg.content[msg.content.length - 1]` — blindly the last content block. When the last
block is a `reasoning`/`redacted-reasoning` (thinking) block, Anthropic rejects the
request with HTTP 400 because `cache_control` isn't allowed on thinking blocks (bites
whenever adaptive reasoning is on). The patch makes the breakpoint scan backwards to
the last *cacheable* content block, skipping trailing reasoning and tool-approval
pseudo-blocks. ~15 lines in `applyCaching`, `packages/opencode/src/provider/transform.ts`.
Tracked upstream as [Issue #17883](https://github.com/anomalyco/opencode/issues/17883).

#### Tool use/result fix (`tool-fix.patch`)

Fixes the widespread `tool_use ids were found without tool_result blocks` error
([#16749](https://github.com/anomalyco/opencode/issues/16749), upstream
[PR #16751](https://github.com/anomalyco/opencode/pull/16751)) that corrupts sessions
when stream errors cause lost step boundaries. Injects synthetic step-start boundaries
at message reconstruction time in `packages/opencode/src/session/message-v2.ts`.

#### Local: status popover widen (`status-popover-widen.patch`)

Status popover plugin/MCP/LSP list truncated raw specifiers from the right — keeping
the redundant URL/path prefix and cutting the informative name at the end. Widens the
popover 360px → 600px (7 real specifiers measured 372–474px at `text-14-regular`, so
~120px headroom; ≥530px is the floor). Rejected alternatives: `break-words` (URLs have
no spaces → overflow), `break-all` (forces 2 lines per entry, list 2× taller), and
name-extraction (changes displayed content, loses the path). The width is duplicated in
six places (old-layout + V2 popover classes + 2 Suspense fallbacks + 2 body
containers) and must stay in sync; placement `bottom-end` + `shift -168` stays anchored
with the wider panel. All six sites carry `max-w-[calc(100vw-40px)]` — the 4 inner ones
(2 Suspense fallbacks + 2 body containers) were previously uncapped, and on a 390px
viewport the 600px inner overflowed 242px (right edge 632 → 382 after the cap), cutting
the plugin list + version chevrons off the right edge.

### Patch independence

Files touched per patch (from patch headers; overlaps apply cleanly in `apply.sh` order
because they modify disjoint regions):

| Patch | Files |
|-------|-------|
| tool-fix | `session/message-v2.ts`, `test/session/message-v2.test.ts` |
| cache-thinking-skip | `provider/transform.ts` |
| sqlite-foreign-key-wrap | `core/src/session/projector.ts` |
| event-session-scope | `httpapi/handlers/event.ts` + test |
| event-cold-start-directory | `httpapi/handlers/event.ts` (same file as event-session-scope) |
| createnext-readback | `session/session.ts` + test |
| serve-lease | `core/src/flag`, `cli/cmd/serve.ts`, `session/prompt.ts`, serve-process tests |
| attach-route-resolve | `cli/cmd/attach.ts`, `tui/app.tsx`, `tui/context/sdk.tsx` |
| bootstrap-disposed-filter | `tui/context/sync.tsx` |
| project-copy-debounce | `core/src/project/copy.ts` + test |
| step-end-diff-bound | `snapshot/index.ts` |
| globalbus-maxlisteners | `bus/global.ts` |
| event-log-gate | `core/src/event.ts` |
| compaction-bounded-load | `session/message-v2.ts` + test (same file as tool-fix, disjoint region) |
| available-cache | `core/src/catalog.ts` + test |
| session-door-routes | `httpapi/groups/{event,session}.ts`, sdk gen files |
| tui-door-attach | `cli/cmd/attach.ts`, `tui/context/sdk.tsx`, `tui/context/sync.tsx`, `tui/util/sse.ts` + `permission`/`question` routes |
| tui-door-tests | new client contract test |
| session-mcp-routes | same files as session-door-routes (disjoint regions) |
| tui-mcp-dialog | `dialog-mcp.tsx`, `context/{sync,local}.tsx`, `util/session.ts` |
| tui-reconcile-bound | `tui/util/reconcile.ts` (new), `tui/util/sse.ts`, `tui/context/{sdk,sync}.tsx` + tests |
| registry-port-fence | extends serve-lease files (`core/src/serve/routing-lease.ts`, `serve.ts`, flag) |
| plugin-loader-observability | `plugin/index.ts` |
| message-serve-provenance | `core/src/session/projector.ts` (disjoint from sqlite-foreign-key-wrap), `schema/src/v1/session.ts` + tests |
| db-isolation-guard | `core/src/database/database.ts`, new `core/src/database/isolation.ts` + test |
| vcs-untracked-normal | `git/index.ts` |
| revert-orphan-parents | `session/revert.ts` |
| status-popover-widen | `app/src/components/status-popover.tsx`, `app/src/components/status-popover-body.tsx` |
| sse-heartbeat-4s | `httpapi/handlers/{global,event}.ts` (event.ts: same file as event-session-scope / event-cold-start-directory, disjoint region) |
| popover-nested-overlay | `ui/src/components/popover.tsx` |
| generic-tool-expand | `session-ui/src/components/basic-tool.{tsx,css}`, new `generic-tool-input.ts` + test |
| mobile-landscape-theater | `app/src/components/titlebar.tsx`, `app/src/pages/session.tsx`, `app/src/components/session-context-usage.tsx`, `app/src/index.css`, `app/src/i18n/` (1 key × 62 locales) |
| heic-support | HEIC-only regions across app + session-ui + opencode server (ui.ts csp shared with #31, disjoint; single bun.lock heic2any dep) |
| permission-refresh-per-step | `session/prompt.ts` + test (no overlap with any other patch) |
| tui-message-scroll | `httpapi/groups/session.ts`, `handlers/session.ts` (same files as session-mcp-routes #19, disjoint regions; apply after #19) |

### Dropped patches

Full ledger with reasons lives in the `patches/apply.sh` header. Highlights:

- `retry-cap.patch` — dropped 2026-08-23 to align with parent (upstreamed `c78986831c` in `v1.18.17`, `MAX=5` stricter than local `8`; parent tombstone 4)
- `prompt-loop-cache.patch` (#25367) + `cache-aligned-compaction.patch` (#25100) — dropped by upstream, pending a measured cache-economics pass
- `mcp-reconnect.patch` — incompatible with OAuth-aware MCP in v1.17+; upstream removed it too
- `eager-input-streaming.patch`, `prefill-fix.patch` — merged upstream
- `caching.patch` — dropped by upstream (opencode-cached PR #5422)
- `gemini-empty-parts.patch`, `vim.patch`, `opus5-adaptive-thinking.patch` — **USER-REQUESTED EXCLUSIONS** (upstream still carries; we drop per user preference, documented in `AGENTS.md:42`)
- `sse-cancel-rejection.patch` — NOT adopted 2026-09-28: parent's backport of upstream PR #44944, already contained in the `v1.18.32` tree (verified by content); adopting would fail `--check`
- `tui-follow-owner.patch`, `integration-list-batch.patch`, `instance-state-partition.patch` — upstream removed them

### Installation

#### From a release

Releases are published by the `build-release.yml` workflow
(`gh workflow run build-release.yml --field version=X.Y.Z`) as `vX.Y.Z-patched`:

```bash
curl -sL https://github.com/<owner>/opencode-patched/releases/latest/download/opencode-linux-x64.tar.gz | tar xz
sudo mv bin/opencode /usr/local/bin/
opencode --version
```

#### Build locally

```bash
# source clone (separate from this repo) checked out at the target tag
git clone https://github.com/anomalyco/opencode.git opencode-src
git -C opencode-src checkout v1.18.32

# apply the patch stack
./patches/apply.sh opencode-src            # must print "All patches applied successfully"

# build (bun install is REQUIRED for v1.18.15+ — vendored @opencode-ai/client tarball)
bun install --cwd opencode-src
OPENCODE_VERSION=1.18.32 OPENCODE_CHANNEL=prod \
  bun run --cwd opencode-src/packages/opencode build

# binary lands at opencode-src/packages/opencode/dist/opencode-linux-x64/bin/opencode
```

#### Run from source (no build)

To test changes/patches without a full binary build, run the patched source
directly. `dev-serve.sh` (repo root) wraps the exact command with the right flags
and env:

```bash
./dev-serve.sh   # = bun --conditions=browser --define 'OPENCODE_VERSION="1.18.32"' --define 'OPENCODE_CHANNEL="prod"' opencode-src/packages/opencode/src/index.ts serve --hostname 0.0.0.0 --port 4096 --mdns
```

Edit a file → `Ctrl-C` → rerun; no build step. The Web UI is proxied from
`app.opencode.ai` in source mode (the embedded `opencode-web-ui.gen.ts` only
resolves at build time); run `bun run dev:web` (Vite) separately if you need the
patched UI. See `AGENTS.md` for the full flag list and the
`DEV_SERVE_HOST` / `DEV_SERVE_PORT` / `DEV_SERVE_MDNS` / `OPENCODE_DB` overrides.


#### When a patch breaks (build failure)

`apply.sh` fails on the first patch that doesn't apply; that's the one needing a rebase.
Behavioral guides per patch:

- **retry-cap**: **DROPPED** as of `2026-08-23` (upstreamed `c78986831c`); if upstream changes cap, no action needed. Previously: re-derive `MAX_RETRIES` cap + jitter against `packages/opencode/src/session/retry.ts`, verify with `bun test test/session/retry.test.ts`.
- **cache-thinking-skip**: re-derive the backward-scan hunk against the new
  `applyCaching` in `provider/transform.ts` (replace the blind last-block breakpoint
  pick with a scan past `reasoning`/`redacted-reasoning`/`tool-approval-*` blocks).
  Drop if upstream fixes [Issue #17883](https://github.com/anomalyco/opencode/issues/17883).
- **tool-fix**: prefer **drop over refresh** — if the upstream release includes the fix
  (verify by running PR #16751's regression test against a plain upstream checkout),
  remove the patch entirely. Otherwise regenerate:
  `gh pr diff 16751 --repo anomalyco/opencode > patches/tool-fix.patch`.
- **tool-fix drift** (`sync-tool-fix-pr.yml`, every 8h): hash mismatch vs the upstream
  PR diff is a *review signal, not breakage* — the committed patch still builds; treat
  the drift issue as a prompt to review and adopt.

#### Sunset criteria

Monthly `check-sunset.yml` monitors upstream PRs/issues:

- **Any PR merged (or tracked issue closed)**: drop the corresponding patch from
  `apply.sh`, update this README + AGENTS.md pins.
- **All merged**: switch to the upstream release and archive this repo.
