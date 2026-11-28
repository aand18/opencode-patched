# opencode-patched

Fork of [OpenCode](https://github.com/anomalyco/opencode) that historically carried a
local patch stack over upstream release tags, aligned with the
[johnnymo87/opencode-patched](https://github.com/johnnymo87/opencode-patched) parent
fork. Since 2026-10-25 the tracked tree is **vanilla upstream v2** — no patch stack is
applied. The repo now hosts this box's release tooling (atomic binary swap +
deterministic check harness), steering docs, and the research/plan record.

**Current state:** tracks the latest upstream v2 tag. The version is never pinned in
this README — `AGENTS.md` carries the live lookups (target tag from origin, running
prod binary via `/proc/<pid>/exe`, tree via `git describe --tags`).

## v2 flow (what prod runs)

Tag lookup → vanilla build (`packages/cli`, `--single`) → versioned staging in
`~/.opencode/bin/` → DB `.backup` → `bash tests/upgrade-prod/run.sh` → swap with
`scripts/upgrade-prod.sh` (real model round-trip on a DB copy is the gate before prod
is touched). `AGENTS.md` is the authority for every command, invariant, and gotcha;
`scripts/upgrade-prod.sh --help` owns the swap flow. This README restates no commands.

## Repo layout

| Path | Role |
|------|------|
| `AGENTS.md` | steering authority (build, swap, gotchas) |
| `scripts/upgrade-prod.sh` | atomic prod-binary swap |
| `tests/upgrade-prod/` | deterministic check harness (`run.sh`; `RUN_SWAP_E2E=1` gates the destructive section) |
| `docs/research/` | v2-current research (autoupdate mechanism, v2 fingerprinting) |
| `docs/plans/` | live environment findings (WSL2 NAT, LSP trust, Windows-native) |
| `docs/archive/` | v1-era records: patch stack, upgrade runbook, superseded plans |
| `docs/superpowers/` | agent-executed plans/specs |
| `opencode-src/` | separate source clone, kept at a pristine tag |
| `bench/` | MTP/KV benchmark fixture |
| `patches/`, `dev-serve.sh`, `.github/workflows/` | **v1-era, frozen** — `patches/apply.sh` header is the v1 patch-set source of truth |

## v1 history

From 2026-04 to 2026-10-25 this fork tracked opencode v1 with a local patch stack of up
to 37 patches, rebased onto each upstream release and aligned to the parent fork. The
stack is obsolete; the patch summary, implementers, details, independence matrix,
dropped-patch ledger, v1 build/install commands, and per-patch rebase guides are
preserved in [`docs/archive/v1-patch-stack.md`](docs/archive/v1-patch-stack.md) (which
also holds the former README patch record); the v1 step-by-step runbook is at
[`docs/archive/2026-08-10-upgrade-procedure-opencode-and-patches.md`](docs/archive/2026-08-10-upgrade-procedure-opencode-and-patches.md);
the operative patch files remain in `patches/`.

## Credits

- **OpenCode**: [anomalyco/opencode](https://github.com/anomalyco/opencode)
- **Upstream fork**: [johnnymo87/opencode-patched](https://github.com/johnnymo87/opencode-patched)
- v1-era PR credits (tool fix #16751, cache-thinking-skip #17883, orphan-parent
  revert cleanup #38864) travel with the archive record.

## License

MIT (same as upstream OpenCode)