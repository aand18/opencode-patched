> Note (2026-11-28): code citations are pinned to opencode v1.18.21 — re-verify the
> paths against the v2 tree before following them.

# Future patch: `lsp-tsserver-trust`

Status: planned — research + implement, not in the patch stack.
Researched: 2026-08-30 (against v1.18.21).

## Threat

With `"lsp": true`, opening any `.ts`/`.tsx`/`.js` file in a repo makes opencode:

1. Resolve `typescript/lib/tsserver.js` via
   `Module.resolve("typescript/lib/tsserver.js", ctx.directory)`
   (`opencode-src/packages/opencode/src/lsp/server.ts:123`).
   `Module.resolve` is `createRequire(path.join(dir, "package.json")).resolve(id)`
   (`packages/core/src/util/module.ts`) — i.e. standard Node resolution **rooted at the repo**,
   walking the repo's own `node_modules`.
2. Spawn `typescript-language-server --stdio` (from opencode's managed npm store — trusted,
   `server.ts:125`).
3. Pass the repo-resolved tsserver.js as `initializationOptions.tsserver.path`
   (`server.ts:135-139`); the language server then spawns it.

Result: a repo that commits a doctored `node_modules/typescript/lib/tsserver.js`
(git can ship node_modules; the attacker controls the clone's `.gitignore`) gets
**arbitrary code execution with the user's privileges just by opening a file** —
no `npm install`, no agent action, nothing observable.

Matters because opencode-patched runs on a work PC and is used to test random
open-source projects.

### Secondary vector (moot once fixed)

tsserver resolves tsconfig `plugins` relative to tsserver.js itself, *by design*
to prevent exactly "clone malicious repo → open .ts → code runs"
(microsoft/TypeScript#42688, TS team: "This is by design for security reasons").
A repo tsconfig therefore cannot inject plugin code unless tsserver.js is already
attacker-controlled — which is precisely the threat above.

## Proposed fix

Resolve tsserver from opencode's managed npm store instead of the repo:

```ts
const ts = await Npm.which("typescript")   // installs into opencode's store if missing
const tsserver = ts ? path.join(ts, "lib", "tsserver.js") : undefined
```

in `Typescript.spawn` (`lsp/server.ts:122-141`), replacing the
`Module.resolve(..., ctx.directory)` call. `Npm.which` is the same trusted
install path already used for `typescript-language-server` two lines below.

## Side benefits

- TS LSP currently silently never starts unless `typescript` is resolvable from
  the repo tree (the `if (!tsserver) return` at `server.ts:124`). Most repos
  don't have `node_modules` on a fresh clone, so LSP is effectively off there.
  Store-based resolution fixes this.
- Removes the last repo-controlled executable from the LSP spawn chain.

## Costs / tradeoffs

- tsserver version (from the store) can skew from the repo's TS version.
  Fine for navigation (definitions/references/symbols); occasional diagnostic
  noise when the repo uses newer TS syntax/behavior.
- One extra npm install (`typescript`) into the managed store on first use.

## Open questions for implementation

- Does `Npm.which("typescript")` return the package root dir or a bin path?
  (It returns an executable for bin packages — confirm behavior for a package
  with no `bin` and pin the exact join.) Check `packages/core/src/npm.ts`.
- Should the store `typescript` version be pinned (e.g. latest stable) or
  follow the repo's declared version when it matches a known-good one?
  Keep it simple for v1: latest stable, document the skew.
- Consider the same treatment for other LSPs that exec repo-resolved binaries
  (audit `lsp/server.ts` for other `Module.resolve` call sites, e.g. biome at
  line ~338).

## Config status (as of 2026-08-30)

Global `~/.config/opencode/opencode.json` has `"lsp": true` +
`"permission": {"lsp": "ask"}` (each lsp tool call prompts for approval).
The `lsp` tool itself is gated by env `OPENCODE_EXPERIMENTAL_LSP_TOOL=true`
(`src/effect/runtime-flags.ts:45`, `src/tool/registry.ts:247`) or the broad
`OPENCODE_EXPERIMENTAL=true`. Per-project `"lsp": true/false` overrides global.
