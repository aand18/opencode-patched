# 2026-08-28 — Web UI “Failed to reload” toasts: WSL2 NAT connection-burst race + staggered-proxy fix

## TL;DR

- **Root cause (measured 2026-08-28):** the burst of **“Failed to reload \<project\>” /
  “failed to fetch”** toasts on Web UI load/reload is a **simultaneous-connection race in
  the Windows-side WSL2 forwarder**. A browser opens up to **6 TCP connections per origin in
  the same instant**; the forwarder (the `netsh` portproxy / svchost NAT path that owns
  `:4096`) establishes only ~1 of the near-simultaneous dials to the WSL VM and
  **resets the rest** → `net::ERR_EMPTY_RESPONSE` on the JS bundle + bootstrap REST
  → the toasts.
- **Not the server, not a capacity limit:** 6-way parallel = 6/6 WSL-direct, but via the
  Windows forwarder path **6 → 2, 4 → 1, 2 → 1**; a single fresh connection always
  succeeds (8/8), and sequential keep-alive reuse is fine (3/3 on one connection).
- **Decisive test:** the same 6 requests **staggered 50 ms apart** through the forwarder
  path → **6/6**. The NAT chokes on *simultaneous SYNs*, not on concurrency or load.
- **Constraint:** the host is **Windows 10 (build 19045)** — WSL2 *mirrored* networking
  is Windows 11-only, so the NAT cannot be switched off. The fix must sit **in front of
  the forwarder, on the Windows side**.
- **Fix (this doc, design + reference impl): a staggered TCP reverse proxy on Windows**
  that fronts `:4096` (replacing the `netsh` portproxy rule), accepts the browser’s
  simultaneous connections in the normal Windows TCP stack (no race there), and dials the
  WSL VM **one at a time, ≥ 60 ms apart** — then pipes bytes transparently (SSE-safe).
  Node 18+ and Python 3 reference implementations below, plus deploy/verify/revert.
  **Requires user action on the Windows host** (nothing is installed here automatically).
- **Complementary, separate — IMPLEMENTED 2026-08-28 (patch #31, binary
  `opencode-v1.18.21-patched-prod-202608281537`):** server rebuild adding
  `Cache-Control: immutable` + gzip for hashed assets reduces *how often* a full burst
   happens (the phone stops re-downloading the 2.7 MB bundle on every reload) — but does
   **not** fix a cold-load burst. Deployed to prod `:4096` and browser-verified 2026-08-28
   (warm reload: all hashed assets `transferSize: 0` from disk cache). See “Complementary”.
- **Relation to the 2026-08-27 findings doc:** same WSL2 NAT family, *different failure
  class*. There = idle-kill of a *silent* SSE at ~5–10 s (fixed by patch #30’s 4 s
  heartbeat; verified 168 s+ survival end-to-end). Here = drops of *simultaneous new
  connections* on load/reload. The heartbeat does **not** fix this class. Postscript 4
  of that doc already observed the burst symptom (`ERR_EMPTY_RESPONSE` on the initial
  REST burst); this doc pins the cause and provides the fix.

## Symptoms

- Reloading the Web UI (phone over the LAN → host IP:4096; also the Windows Brave tab →
  `127.0.0.1:4096`) shows a burst of toasts: **“Failed to reload \<project\>”** +
  **“failed to fetch”**. Both paths converge on the same portproxy `:4096` rule.
- DevTools: `net::ERR_EMPTY_RESPONSE` (and occasionally
  `ERR_CONTENT_LENGTH_MISMATCH`) on the large `index-*.js` bundle (2 741 090 B,
  `index-KXP1iLE3.js` in the current build) and on bootstrap REST endpoints; HTML/CSS
  usually get through. A manual retry/reload usually succeeds.
- Server is healthy throughout: WSL-direct fetch of the same bundle = 200 in ~15–60 ms.

## Environment / topology (as of 2026-08-28)

- WSL2, **NAT mode** on **Windows 10 Pro, build 19045 (22H2)**. `.wslconfig`:
  `[wsl2] memory=25165824000 (24 GB), processors=30, swapFile=…` — no
  `networkingMode` (and mirrored mode is unavailable on Win10 anyway).
- WSL VM eth0 = `172.23.51.127/20`; Windows host vEthernet (gateway as seen from WSL)
  = `172.23.48.1`.
- Forwarder = explicit `netsh interface portproxy` rules (verified live 2026-08-28):
  `0.0.0.0:4096 → 172.23.51.127:4096` and `0.0.0.0:4097 → 172.23.51.127:4097`.
  Only portproxied ports are forwarded — a fresh test server on `:4399` was reachable
  WSL-direct but **timed out** via the `172.23.48.1` relay path.
- Server: `opencode-v1.18.21-patched-prod-202608280344` (patch #30 = 4 s heartbeat),
  listening `0.0.0.0:4096` (pid 937 at measurement time).
- Browser: Brave 151 (see the 2026-08-27 doc, Postscript 4 correction).
- “Relay path” probes from WSL dial `172.23.48.1:4096` — WSL cannot reach the Windows
  `127.0.0.1` loopback, but the host vEthernet IP hits the **same** portproxy rule and
  the same NAT dial to the WSL VM, so it reproduces the browser’s path (the 2026-08-27
  doc used `curl.exe` via interop; both work).

## Root cause + evidence (all measured 2026-08-28)

| # | Probe (GET of the 2.7 MB bundle unless noted) | Path | Result |
|---|------|------|--------|
| 1 | 6 parallel | WSL loopback (no Windows forwarder) | **6/6 = 200**, ~40 ms each |
| 2 | 6 parallel | relay (host vEthernet → portproxy → NAT) | **2/6** = 200; 4 dropped (empty reply) |
| 3 | 4 parallel | relay | **1/4** |
| 4 | 2 parallel | relay | **1/2** (both trials) |
| 5 | single fresh connection, 8× | relay | **8/8** |
| 6 | 3 sequential on one keep-alive connection | relay | **3/3** |
| 7 | 6, **staggered 50 ms** | relay | **6/6** |
| 8 | bundle response headers | relay | `content-type: text/javascript`, `content-length: 2741090` only — **no** `cache-control`/`etag`/`expires`, **no** `content-encoding` |

Conclusions:

- **Server is exonerated** (#1: 6-way parallel, full 2.7 MB, no forwarder).
- **Not a hard concurrency limit** (#4: even 2 simultaneous dials → one dropped) and
  **not load-dependent**: the reload failure reproduced at both high (~314) and low
  (~18) stalled-ESTAB counts on `:4096` (stalled = ESTAB with data buffered per
  `ss -tn`). Zombie load aggravates things (see 2026-08-27 doc) but is not the trigger.
- **Single fresh connections always pass** (#5) and **keep-alive reuse passes** (#6) →
  the race is specifically on **simultaneous connection *establishment*** (simultaneous
  SYNs to the same destination through the forwarder’s NAT).
- **Staggering defeats it** (#7): 50 ms between dials → 6/6. The forwarder’s NAT
  handles *open* connections and *spread-out* establishments; it drops *simultaneous*
  ones.
- Ruled out: compression (server sends the bundle raw — #8 — so `accept-encoding`
  plays no part), HTTP/2 (server is plaintext HTTP/1.1), FD exhaustion
  (~307/1 048 576), listen backlog (somaxconn 4096, accept queue never filled).

**Mechanism:** the browser’s per-origin burst (≤ 6 connections in the same instant on
load/reload) reaches the forwarder as simultaneous dials to `172.23.51.127:4096`; the
forwarder establishes ~1 and RSTs the rest (client sees an empty reply →
`ERR_EMPTY_RESPONSE`). A normal Windows TCP listener does not have this race — the race
is specific to the WSL2 forwarder’s NAT dial path (same wslrelay/forwarder flakiness
family as the 2026-08-27 doc’s issue list).

## Fix design: staggered TCP reverse proxy on Windows

### Why it works

- The browser’s simultaneous SYNs land in the **normal Windows TCP stack** (the proxy’s
  own listener on `0.0.0.0:4096`, replacing the portproxy rule) — no race there.
- The proxy then opens the upstream connections to the WSL VM **one at a time,
  ≥ 60 ms apart** — exactly what probe #7 showed succeeds through the NAT.
- After establishment, the proxy pipes bytes **both ways, unbuffered**: established
  connections are not gated, so SSE streams (with patch #30’s 4 s heartbeats) run
  concurrently through the proxy just as they do today.
- Keep-alive reuses never re-enter the gate (no new SYN), so only *new* connections
  pay the stagger. A 6-connection cold burst opens in ~360 ms instead of racing to
  ~1/6 success; subsequent requests are instant.
- The phone (LAN IP) and the Windows tab (127.0.0.1) both hit the proxy listener; both
  are fixed by the same fronting.

### What it is / is not

- **Is:** a plain TCP proxy (no HTTP parsing, no TLS, no auth — `Authorization`/cookies
  pass through byte-for-byte). Protocol-agnostic by construction: static assets,
  chunked REST, and `/global/event` SSE all work.
- **Is not:** a production reverse proxy (no rate limiting, no explicit backpressure in
  the Node variant — kernel buffering, fine at personal scale), and not a fix for
  one-sided-kill zombie detection (a NAT-killed upstream socket stays half-open until
  writes fill the buffer — same limitation as the raw portproxy; in practice the 4 s
  heartbeat prevents the idle-kill that created the zombies).

### Reference implementation — Node 18+ (`wsl-nat-stagger-proxy.mjs`)

```js
// Run on WINDOWS (not inside WSL). Fronts 0.0.0.0:4096 (replacing the netsh
// portproxy rule) and forwards to the WSL VM, staggering upstream connects by
// >= STAGGER_MS so the Win10 WSL2 NAT never sees two simultaneous SYNs (the race
// that drops a browser's per-origin connection burst -> "Failed to reload" toasts).
// Plain TCP proxy: streams bytes both ways (SSE passes through untouched).
// Env: PROXY_LISTEN_PORT (4096), PROXY_UPSTREAM_PORT (4096),
//      PROXY_UPSTREAM_HOST (auto: `wsl.exe hostname -I`), PROXY_STAGGER_MS (60)
import net from "node:net";
import { execFile } from "node:child_process";
import { promisify } from "node:util";
const pexec = promisify(execFile);

const LISTEN_HOST = "0.0.0.0";
const LISTEN_PORT = Number(process.env.PROXY_LISTEN_PORT || 4096);
const UPSTREAM_PORT = Number(process.env.PROXY_UPSTREAM_PORT || 4096);
const STAGGER_MS = Number(process.env.PROXY_STAGGER_MS || 60);
const CONNECT_TIMEOUT_MS = 10_000;

// The WSL VM IP is dynamic (changes after `wsl --shutdown`). Discover it; a failed
// dial clears the cache so the next dial re-resolves (WSL restart = new IP).
let upstreamHost = process.env.PROXY_UPSTREAM_HOST || "";
async function resolveUpstream() {
  if (upstreamHost) return upstreamHost;
  const { stdout } = await pexec("wsl.exe", ["hostname", "-I"], { timeout: 5000 });
  const host = stdout.trim().split(/\s+/).filter(Boolean)[0];
  if (!host) throw new Error("wsl.exe hostname -I returned no IP");
  upstreamHost = host;
  return host;
}

// Connect gate: at most ONE upstream dial in flight, >= STAGGER_MS between dial
// starts. Held only while dialing — established connections are never gated.
let chain = Promise.resolve();
let nextSlot = 0;
function gatedConnect() {
  const dial = async () => {
    const host = await resolveUpstream();
    const now = Date.now();
    const wait = Math.max(0, nextSlot - now);
    nextSlot = Math.max(now, nextSlot) + STAGGER_MS;
    if (wait) await new Promise((r) => setTimeout(r, wait));
    try {
      return await new Promise((resolve, reject) => {
        const s = net.connect({ host, port: UPSTREAM_PORT });
        const timer = setTimeout(
          () => s.destroy(new Error("upstream connect timeout")),
          CONNECT_TIMEOUT_MS,
        );
        s.once("connect", () => { clearTimeout(timer); resolve(s); });
        s.once("error", (e) => { clearTimeout(timer); reject(e); });
      });
    } catch (e) {
      upstreamHost = ""; // WSL may have restarted with a new IP; re-resolve next dial
      throw e;
    }
  };
  const next = chain.then(dial, dial); // serialize; keep going even after failures
  chain = next.then(() => {}, () => {});
  return next;
}

function pipe(src, dst, onDone) {
  src.on("data", (c) => { if (dst.writable) dst.write(c); });
  src.on("end", () => { if (dst.writable) dst.end(); });
  src.on("error", onDone);
  src.on("close", onDone);
  dst.on("error", onDone);
}

net.createServer((client) => {
  gatedConnect().then(
    (upstream) => {
      console.log(`[proxy] ${client.remoteAddress}:${client.remotePort} -> ${upstream.remoteAddress}:${upstream.remotePort}`);
      const done = () => { try { client.destroy(); } catch {} try { upstream.destroy(); } catch {} };
      pipe(client, upstream, done);
      pipe(upstream, client, done);
    },
    (e) => {
      console.error(`[proxy] upstream dial failed (${e.message}); dropping client. If WSL was just restarted, the next connection re-resolves the VM IP.`);
      client.destroy();
    },
  );
}).listen(LISTEN_PORT, LISTEN_HOST, () => {
  console.log(`[proxy] ${LISTEN_HOST}:${LISTEN_PORT} -> wsl:${UPSTREAM_PORT} (stagger ${STAGGER_MS} ms)`);
});
```

### Reference implementation — Python 3 (`wsl-nat-stagger-proxy.py`)

```python
#!/usr/bin/env python3
"""Run on WINDOWS (not inside WSL). Fronts 0.0.0.0:4096 (replacing the netsh
portproxy rule) and forwards to the WSL VM, staggering upstream connects by
>= STAGGER_MS so the Win10 WSL2 NAT never sees two simultaneous SYNs (the race
that drops a browser's per-origin connection burst -> "Failed to reload" toasts).
Plain TCP proxy: streams bytes both ways (SSE passes through untouched).
Env: PROXY_LISTEN_PORT (4096), PROXY_UPSTREAM_PORT (4096),
     PROXY_UPSTREAM_HOST (auto: `wsl.exe hostname -I`), PROXY_STAGGER_MS (60)
"""
import os
import socket
import subprocess
import threading
import time

LISTEN_HOST = "0.0.0.0"
LISTEN_PORT = int(os.environ.get("PROXY_LISTEN_PORT", "4096"))
UPSTREAM_PORT = int(os.environ.get("PROXY_UPSTREAM_PORT", "4096"))
STAGGER_MS = int(os.environ.get("PROXY_STAGGER_MS", "60"))
CONNECT_TIMEOUT = 10.0

_host_lock = threading.Lock()
_upstream_host = os.environ.get("PROXY_UPSTREAM_HOST", "")

def resolve_upstream():
    global _upstream_host
    with _host_lock:
        if _upstream_host:
            return _upstream_host
    out = subprocess.check_output(["wsl.exe", "hostname", "-I"], timeout=5)
    host = out.decode().split()
    if not host:
        raise OSError("wsl.exe hostname -I returned no IP")
    with _host_lock:
        _upstream_host = host[0]
    return host[0]

_gate = threading.Lock()
_next_slot = [0.0]

def gated_connect():
    """One upstream dial in flight at a time, >= STAGGER_MS between starts."""
    try:
        host = resolve_upstream()
        with _gate:
            now = time.monotonic()
            wait = _next_slot[0] - now
            if wait > 0:
                time.sleep(wait)
            _next_slot[0] = max(now, _next_slot[0]) + STAGGER_MS / 1000.0
            s = socket.create_connection((host, UPSTREAM_PORT), timeout=CONNECT_TIMEOUT)
        s.settimeout(None)
        return s
    except (OSError, subprocess.SubprocessError):
        with _host_lock:  # WSL may have restarted with a new IP; re-resolve next dial
            _upstream_host = ""
        raise

def pump(src, dst):
    try:
        while True:
            data = src.recv(65536)
            if not data:
                break
            dst.sendall(data)
        dst.shutdown(socket.SHUT_WR)
    except OSError:
        pass

def handle(client):
    try:
        upstream = gated_connect()
    except (OSError, subprocess.SubprocessError) as e:
        print(f"[proxy] upstream dial failed: {e}; dropping client", flush=True)
        client.close()
        return
    print(f"[proxy] {client.getpeername()} -> {upstream.getpeername()}", flush=True)
    t = threading.Thread(target=pump, args=(upstream, client), daemon=True)
    t.start()
    pump(client, upstream)
    t.join(timeout=5)  # let the other direction drain briefly after our side ends
    for s in (client, upstream):
        try:
            s.close()
        except OSError:
            pass

def main():
    listener = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    listener.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    listener.bind((LISTEN_HOST, LISTEN_PORT))
    listener.listen(512)
    print(f"[proxy] {LISTEN_HOST}:{LISTEN_PORT} -> wsl:{UPSTREAM_PORT} (stagger {STAGGER_MS} ms)", flush=True)
    try:
        while True:
            client, _ = listener.accept()
            threading.Thread(target=handle, args=(client,), daemon=True).start()
    except KeyboardInterrupt:
        pass

if __name__ == "__main__":
    main()
```

### Tuning

- `PROXY_STAGGER_MS=60` default: 50 ms was validated (probe #7); 60 adds margin.
  Lower (e.g. 40) if cold loads feel slow; raise if drops persist.
- Worst-case added latency = stagger × queued dials (a 6-connection burst opens in
  ~360 ms). Steady traffic and keep-alive reuses are unaffected.

## Deployment (Windows host — user action)

Nothing here is installed or run automatically on the host; the user executes these.

1. **Check a runtime exists on Windows:** `node --version` (≥ 18) or
   `python --version` (≥ 3.8). If neither exists, say so — a PowerShell variant can
   be written, it is not included here.
2. **Save the script**, e.g. `C:\Users\<you>\bin\wsl-nat-stagger-proxy.mjs` (or `.py`).
3. **Elevated (Administrator) PowerShell** — remove the existing portproxy rule for
   `:4096` (proxy and portproxy both want `0.0.0.0:4096`; they cannot coexist).
   Syntax verified on this host 2026-08-28 (`netsh interface portproxy add v4tov4 -?`):

   ```powershell
   netsh interface portproxy delete v4tov4 listenport=4096 listenaddress=0.0.0.0
   netsh interface portproxy show all   # :4096 gone; :4097 (test port) untouched
   ```
4. **Start the proxy** (normal terminal is fine — 4096 > 1024, no elevation needed):

   ```powershell
   node C:\Users\<you>\bin\wsl-nat-stagger-proxy.mjs
   # or: python C:\Users\<you>\bin\wsl-nat-stagger-proxy.py
   ```

   Expect `[proxy] 0.0.0.0:4096 -> wsl:4096 (stagger 60 ms)`; the VM IP
   (172.23.51.127) is auto-resolved via `wsl.exe hostname -I`.
5. **Verify** (from WSL; same probes as the root-cause session):

   ```bash
   # Connection-establishment check, no auth needed: pre-fix this printed 000s,
   # want six HTTP status codes (401 without creds proves a full round trip).
   for i in 1 2 3 4 5 6; do
     curl -s -o /dev/null -w "%{http_code} " --max-time 10 http://172.23.48.1:4096/ &
   done; wait; echo
   # want: 401 401 401 401 401 401

   # Full check: the 2.7 MB bundle, 6 parallel (was 2/6 pre-fix; want 6/6 = 200)
   PW=$(tr '\0' '\n' </proc/937/environ | sed -n 's/^OPENCODE_SERVER_PASSWORD=//p' | head -1)
   for i in 1 2 3 4 5 6; do
     curl -s -o /dev/null -w "r$i=%{http_code} " --max-time 10 -u "opencode:$PW" \
       "http://172.23.48.1:4096/assets/index-KXP1iLE3.js" &
   done; wait; echo

   # SSE must still stream through the proxy (4 s heartbeats, patch #30):
   # want repeated "server.heartbeat" lines for the full 30 s, no stall
   timeout 30 curl.exe -sS -N -u "opencode:$PW" http://127.0.0.1:4096/global/event | head -10
   ```

   (After a server restart the pid in `/proc/<pid>/environ` changes — find the
   listener with `ss -tlnp | grep :4096`; the bundle asset name changes per build —
   get it from the served `index.html`.)
6. **Real-world check:** reload the Web UI in the Windows tab **and** on the phone —
   no “Failed to reload” toasts, no `ERR_EMPTY_RESPONSE` in DevTools.
7. **Persist (optional, pick one):** Task Scheduler task at logon
   (action = `node C:\Users\<you>\bin\wsl-nat-stagger-proxy.mjs`); or a shortcut in
   `shell:startup` (console window stays open); or wrap as a service (overkill).
   After a host reboot or `wsl --shutdown`, the proxy re-resolves the WSL VM IP on
   the next dial; it survives WSL restarts without restarting itself.

## Reverting

```powershell
# 1. stop the proxy (Ctrl+C in its terminal, or stop the scheduled task)
# 2. elevated: re-add the portproxy rule (connectaddress = CURRENT WSL VM IP: `wsl hostname -I`)
netsh interface portproxy add v4tov4 listenport=4096 connectaddress=172.23.51.127 connectport=4096 listenaddress=0.0.0.0
```

## Caveats / limits

- Needs a runtime on Windows (Node ≥ 18 or Python ≥ 3.8) and user action; per the
  environment constraints nothing is installed on the host from here.
- **Adds ~stagger × queue depth to new-connection establishment** (~360 ms for a
  6-connection burst at 60 ms). Keep-alive reuses and established streams are
  unaffected.
- **WSL VM IP is dynamic** (changes after `wsl --shutdown`). The proxy auto-resolves
  via `wsl.exe hostname -I` and re-resolves after a failed dial. Multi-distro
  setups: `wsl hostname -I` may return several IPs — set `PROXY_UPSTREAM_HOST`
  explicitly.
- Not a production proxy: no TLS/auth/rate limiting; Node variant relies on kernel
  buffering (no explicit backpressure). Fine at personal scale.
- Does **not** cure one-sided-kill zombie detection (NAT-killed upstreams linger
  until writes fill the buffer) — same limitation as the raw portproxy; the 4 s
  heartbeat (patch #30) prevents the idle-kills in the first place.
- Bonus (unverified): with all browser traffic funneled through staggered,
  heartbeat-kept-alive dials, the forwarder’s per-port state churn (the 2026-08-27
  doc, Postscript 2/3 clog) should decrease — watch `ss` ESTAB growth after deploy.
- Assumes a single WSL distro owns `:4096` (true here; one distro running).

## Complementary (separate task): rebuild patch — cache headers + gzip

Chosen earlier as the lower-touch server-side mitigation; reduces **frequency**, not
cold loads:

- `packages/opencode/src/server/shared/ui.ts` (embedded UI/asset serving) sets only
  `content-type` (plus CSP for the HTML shell) — **no `Cache-Control`**. Hashed
  `assets/*` should be `public, max-age=31536000, immutable`; the HTML shell stays
  `no-cache`.
- The bundle is served **uncompressed** (probe #8: `content-length: 2741090`, no
  `content-encoding`) although the UI catch-all route DOES go through
  `.../httpapi/middleware/compression.ts` (Effect-4 middleware is baked into every
  route at registration — verified in effect 4.0.0-beta.83 dist). It declines the
  body at the `body._tag !== "Uint8Array"` gate (compression.ts:41):
  `embeddedUIResponse` builds bodies with `HttpServerResponse.raw` → `_tag: "Raw"`.
  One-line fix: `HttpServerResponse.uint8Array(body, { headers })` (ui.ts:61) —
  the body becomes `Uint8Array`-tagged with `contentType` picked up from the
  `content-type` header, and the bundle gzips (2,741,090 B → 814,864 B, ~3.4×).
  The layer only ever offers gzip/deflate — `br`/`zstd` in `accept-encoding`
  are never honored.
- Effect: after one successful load the phone/Brave **caches** the 2.7 MB bundle →
  reloads stop re-downloading it → far fewer full 6-connection bursts → far fewer
  toasts. A cold load still needs the staggered proxy above to be reliable.

**Status: IMPLEMENTED 2026-08-28** — `patches/ui-asset-compression-cache.patch`
(#31, 31/31 clean-clone apply at v1.18.21), built and installed as
`opencode-v1.18.21-patched-prod-202608281537` (DB backed up to
`opencode.db.bak.202608281522` before install). Two implementation details found
while wiring it:

- The `embeddedWebUI` map is **request-key → absolute disk path** (Bun
  `import ... with { type: "file" }` inlines the resolved path), so the cache rule
  must run on the dist-relative **key**, not the file value — `serveEmbeddedUIEffect`
  now derives `name` (`key in embeddedWebUI ? key : "index.html"`), which also makes
  the SPA-fallback shell serve as `index.html` (no-cache) rather than inheriting the
  requested path.
- Vite's 8-char hash charset here is `[A-Za-z0-9_-]` (hashes may themselves contain
  `-`/`_`, e.g. `am-B-XKn8Dv.js`); the only stable-named files under `assets/` are
  `Inter.ttf` and `JetBrainsMonoNerdFontMono-Regular.woff2` (7-char suffix →
  correctly no-cache). Rule verified against all 952 embedded files: 934 immutable,
  18 no-cache.

Live verification (fresh binary on isolated `:4398`, isolated XDG_DATA_HOME,
`env -u OPENCODE_DB` so the #25 db-isolation guard doesn't refuse):

| check | result |
|---|---|
| `GET /` + `Accept-Encoding: gzip` | 200, `content-encoding: gzip`, `cache-control: no-cache`, CSP intact |
| `GET /assets/index-KXP1iLE3.js` + gzip | `cache-control: public, max-age=31536000, immutable`, gzip, **823,905 B** on the wire (2,741,090 B raw; ~3.3×) |
| same, no `Accept-Encoding` | 2,741,090 B, no `content-encoding` |
| `GET /assets/Inter.ttf` | 200, `cache-control: no-cache` |
| `GET /assets/index-CvpsWOPQ.css` + gzip | 200, `immutable`, `content-encoding: gzip` |
| `gunzip` integrity of the gzipped bundle | exactly 2,741,090 B |
| missing path (SPA fallback) | 200 text/html, `no-cache` |

(The ~9 KB gap vs the 814,864 B direct-`gzipSync` measurement above is gzip
metadata/level details; the on-the-wire number is authoritative.)

**Restart done 2026-08-28 20:24 UTC (user action).** Prod `:4096` now runs the
new binary (pid 32706, `opencode-v1.18.21-patched-prod-202608281537`). Note: the
WSL NAT IP changed during testing, `172.23.48.1` → `172.23.51.127` (the
`netsh portproxy` rule was already updated to it: `0.0.0.0:4096 →
172.23.51.127:4096`).

Windows-side header check via the real user path (`curl.exe` →
`127.0.0.1:4096` → portproxy → new binary): `GET /assets/index-KXP1iLE3.js`
with `Accept-Encoding: gzip` → `content-encoding: gzip`,
`content-length: 823905`, `cache-control: public, max-age=31536000, immutable`,
823,905 B in 43 ms. (HEAD responses skip compression and report the raw length —
cosmetic only; browsers use GET.)

**Browser-level e2e (real Chrome, production origin, 2026-08-28 20:25 UTC):**
fresh tab `http://127.0.0.1:4096/?auth_token=…` (the `auth_token` query form is
consumed and stripped by the app entry — `entry.tsx` `authFromToken`/
`clearAuthToken`; asset `<script>` tags have no token, so on a cold profile the
browser 401s → native basic-auth pop-up → once entered, Chromium caches the
credentials for the origin and all later sub-resources (and fetches) ride the
cache; a warm profile never sees the pop-up):

| load | observation |
|---|---|
| 1 (cold) | full burst through the portproxy path: doc + `index-KXP1iLE3.js` (823,905 B gz) + `index-CvpsWOPQ.css` + lazy chunks (`gruvbox-*`, `markdown.worker-*`) all 200, no NAT loss |
| 2 (normal reload) | doc re-fetched (`transferSize: 1503`, no-cache working); **all hashed assets `transferSize: 0`, duration 0 ms — served from disk cache** (Resource Timing) |

Re-verified 2026-08-28 21:40 UTC in a **fresh isolated browser profile** (empty
cache + auth): cold load 200 across the board after one auth pop-up, then a
normal reload again showed every hashed asset `transferSize: 0` (JS 16 ms from
disk cache) and only the 1,503 B shell re-fetched.

That is the designed end state: warm reloads no longer push ~0.8 MB (2.7 MB raw)
through the flaky WSL NAT at all. The cold-load burst race is unchanged (still
needs the staggered proxy for phone reliability).

## Repro / test commands

```bash
# Burst repro — the race (pre-fix: ~1–2/6; post-fix proxy: 6/6)
for i in 1 2 3 4 5 6; do
  curl -s -o /dev/null -w "r$i=%{http_code} " --max-time 10 -u "opencode:$PW" \
    "http://172.23.48.1:4096/assets/index-KXP1iLE3.js" &
done; wait; echo

# Staggered control (succeeds even pre-fix — the decisive differentiator)
for i in 1 2 3 4 5 6; do
  curl -s -o /dev/null -w "s$i=%{http_code} " --max-time 10 -u "opencode:$PW" \
    "http://172.23.48.1:4096/assets/index-KXP1iLE3.js"; sleep 0.05
done; echo

# Loopback control (server exonerated)
for i in 1 2 3 4 5 6; do
  curl -s -o /dev/null -w "l$i=%{http_code} " --max-time 10 -u "opencode:$PW" \
    "http://127.0.0.1:4096/assets/index-KXP1iLE3.js" &
done; wait; echo

# Stalled-ESTAB context (aggravator, not trigger)
ss -tn state established '( sport = :4096 )' | awk 'NR>1{t++; if ($2+0>0) s++} END{print t+0" estab, "s+0" stalled"}'

# Forwarder rules (Windows, via interop)
netsh.exe interface portproxy show all
```

## Open items

1. **Deploy the proxy on the Windows host (user)** and run the step-5 verification
   (6/6 burst, 30 s SSE stream, clean reload on phone + Windows tab) before treating
   it as the standing fix for this class.
2. Decide persistence (Task Scheduler at logon vs startup shortcut).
3. **Complementary rebuild patch** (cache headers + gzip for `assets/*`) — separate
   task; needs build + DB backup + coordinated restart.
4. (Optional) PowerShell variant of the proxy if the host has neither Node nor Python.

## References

- Sibling findings: `docs/plans/2026-08-27-sse-wsl2-nat-idle-kill-findings.md` —
  idle-kill class (patch #30, verified end-to-end) + **Postscript 4**, which first
  observed the `ERR_EMPTY_RESPONSE` burst on load and the stalled-ESTAB metric.
- `netsh interface portproxy` syntax verified on this host 2026-08-28
  (`add v4tov4 [listenport=]… [connectaddress=]… [connectport=]… [listenaddress=]…`,
  `delete v4tov4 [listenport=]… [listenaddress=]…`).
- Upstream WSL issues (same forwarder flakiness family; repeated fixes, repeated
  regressions — only a Microsoft fix is a real cure): microsoft/WSL #4340 (idle
  localhost kill, 2019), #7979 (FIN never reaches peer = zombies, 2022), #10601
  (wslrelay dead per-port state, 2023), #8797 (random resets, 2022), #13690 (still
  open as of 2025-11).
- Server code: `packages/opencode/src/server/shared/ui.ts` (embedded UI serving, no
  cache headers), `.../httpapi/middleware/compression.ts` (existing, Uint8Array-only),
  `.../httpapi/server.ts` (UI catch-all route).
- Binaries: current = `opencode-v1.18.21-patched-prod-202608280344` (30 patches;
  #30 = commit `782db9496`, 4 s heartbeat).
