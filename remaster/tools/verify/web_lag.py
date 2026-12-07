#!/usr/bin/env python3
"""Click latency, frame times and audio underruns of the browser build, per screen (7 Dec 2026, weblag lane).

  python web_lag.py <url or build folder> <out_dir> [--cpu 1|4] [--tag NAME] [--settle-s 8] [--pass-bar]
                    [--flow quick|menu] [--gpu-load N]

Headed Chrome (default switches, window parked off-screen, BelowNormal) is driven title -> Quick Start -> the tutorial galaxy ->
star select -> system screen -> end turn. Every click is a real pointer down/up. For each click it records:
  - first_ms   : pointerup hardware timestamp -> the end of the first frame the page presents after it (what the player sees
                 first; an Event Timing style number measured with requestAnimationFrame + a MessageChannel hop after it)
  - worst_ms   : the longest frame gap in the 1.5 s after the click (the stall the player feels)
  - settle_ms  : click -> the last frame in the next 3 s that took over 50 ms (0 = the screen never stalled)
  - blocked_ms : sum of (gap - one 60 Hz frame) over that window
Audio (an underrun counts as audible only if sound was playing in the last 0.5 s): the game's AudioWorklet (index.audio.worklet.js) is served with a counter patched in (test only, the shipped file is not
touched): per second it reports how many 128-frame output quanta the worklet had to play as silence because the main thread had
not refilled the ring buffer in time (an underrun = an audible glitch, the "robotic" music), plus the ring size and the
AudioContext's sample rate and latencies. Chrome always runs with --mute-audio (nothing plays out loud; the audio graph still
runs, so underruns are still counted) and --autoplay-policy=no-user-gesture-required.
--pass-bar exits 1 when a limit in bar_for() is missed (used by verify.ps1 as web-click-bar).
"""
import argparse
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import perf_frames as pf  # noqa: E402

INIT = r"""
(() => {
  window.__fr = []; window.__lt = []; window.__ev = []; window.__au = {msgs: [], ring: 0, ctx: null};
  let last = performance.now();
  const tick = (t) => { window.__fr.push([t, t - last]); last = t; requestAnimationFrame(tick); };
  requestAnimationFrame(tick);
  try { new PerformanceObserver((l) => { for (const e of l.getEntries()) window.__lt.push([e.startTime, e.duration]); }).observe({entryTypes: ['longtask']}); } catch (e) {}
  // input -> first presented frame
  const mc = new MessageChannel();
  const pend = [];
  mc.port1.onmessage = () => { const n = performance.now(); while (pend.length) { const r = pend.shift(); r.paint = n; } };
  const rec = (e) => {
    const r = {type: e.type, ts: e.timeStamp, handled: performance.now(), raf: 0, paint: 0};
    window.__ev.push(r);
    requestAnimationFrame((t) => { r.raf = t; pend.push(r); mc.port2.postMessage(0); });
  };
  for (const t of ['pointerdown', 'pointerup', 'keydown']) window.addEventListener(t, rec, true);
  // audio

  // the worklet module is fetched, patched (counters only) and added from a blob: Playwright cannot route worklet fetches
  const patchW = (t) => {
    const a = t.replace("this.output = new RingBuffer(p_data[0], p_data[0].length, false);", "this.output = new RingBuffer(p_data[0], p_data[0].length, false); this.__ring = p_data[0].length; this.__u = 0; this.__a = 0; this.__sig = -9; this.__calls = 0; this.__ur = [];");
    const b = a.replace(/\}\s*else\s*\{\s*\/\/ this\.port\.postMessage\('Output buffer has not enough frames![^\n]*\n\s*\}/, "} else { this.__u++; if (currentTime - this.__sig < 0.5) { this.__a++; if (this.__ur.length < 4000) this.__ur.push(currentTime); } }");
    const c = b.replace(/this\.process_notify\(\);\s*return true;/, "if (this.output) { const o = outputs[0] && outputs[0][0]; if (o) { let m = 0; for (let i = 0; i < o.length; i++) { const v = o[i] < 0 ? -o[i] : o[i]; if (v > m) m = v; } if (m > 0.0005) this.__sig = currentTime; if (m > (this.__smax || 0)) this.__smax = m; } } if (this.output && ++this.__calls % 188 === 0) { this.port.postMessage({cmd: 'lagdbg', ring: this.__ring, under: this.__u, aud: this.__a, rmax: (() => { let r = 0; const b = this.output.buffer; for (let i = 0; i < b.length; i += 7) { const v = b[i] < 0 ? -b[i] : b[i]; if (v > r) r = v; } return r; })(), smax: this.__smax || 0, sig: this.__sig, calls: this.__calls, t: currentTime, ur: this.__ur.splice(0)}); } this.process_notify(); return true;");
    if (c === t || b === a || c === b) window.__au.patchFail = true;
    return c;
  };
  if (window.AudioWorklet) {
    const am = AudioWorklet.prototype.addModule;
    AudioWorklet.prototype.addModule = async function (url, o) {
      try { const t = await (await fetch(url)).text(); return await am.call(this, URL.createObjectURL(new Blob([patchW(t)], {type: 'text/javascript'})), o); }
      catch (e) { window.__au.patchErr = String(e); return am.call(this, url, o); }
    };
  }
  const AC = window.AudioContext;
  if (AC) window.AudioContext = class extends AC { constructor(...a) { super(...a); window.__au.ctx = this; window.__au.req = a; } };
  const AWN = window.AudioWorkletNode;
  if (AWN) window.AudioWorkletNode = class extends AWN {
    constructor(...a) { super(...a); this.port.addEventListener('message', (e) => { const d = e.data; if (d && d.cmd === 'lagdbg') { window.__au.msgs.push(d); window.__au.ring = d.ring; } }); this.port.start(); }
  };
})();
"""


GLFIRST = r"""
(() => {
  const P = WebGL2RenderingContext.prototype; window.__glslow = [];
  const psrc = new WeakMap(); const seen = new WeakSet(); const ids = new WeakMap(); let nid = 0;
  const tag = (p) => { let k = ids.get(p); if (!k) { k = ++nid; ids.set(p, k); } return k; };
  const label = (p) => { const src = psrc.get(p) || ''; const u = (src.match(/uniform [a-z0-9_]+ ([A-Za-z0-9_]+)/g) || []).filter(x => !/^uniform (highp|mediump|lowp)/.test(x)).slice(0, 4).join(','); return 'prog#' + tag(p) + ' len=' + src.length + ' ' + u; };
  const as = P.attachShader; P.attachShader = function(p, sh) { psrc.set(p, (psrc.get(p) || '') + (this.getShaderSource(sh) || '')); return as.call(this, p, sh); };
  const rec = (what, d, extra) => { if (d >= 12) window.__glslow.push([performance.now(), what, Math.round(d * 10) / 10, extra || '']); };
  const wrap = (n, f) => { const o = P[n]; if (!o) return; P[n] = function(...a) { const t = performance.now(); const r = o.apply(this, a); f(this, a, performance.now() - t); return r; }; };
  wrap('linkProgram', (g, a, d) => rec('link', d, label(a[0])));
  let cur = null; const uo = P.useProgram; P.useProgram = function(p) { cur = p; return uo.call(this, p); };
  for (const n of ['drawArrays', 'drawElements', 'drawArraysInstanced', 'drawElementsInstanced']) wrap(n, (g, a, d) => { if (cur && !seen.has(cur)) { seen.add(cur); rec('first-draw', d, label(cur)); } else rec('draw', d, label(cur)); });
  for (const n of ['texImage2D', 'texSubImage2D', 'texImage3D', 'texSubImage3D', 'compressedTexImage2D', 'compressedTexSubImage2D', 'generateMipmap', 'bufferData']) wrap(n, (g, a, d) => rec(n, d, ''));
  window.__progs = {};
  wrap('getProgramParameter', (g, a, d) => { rec('progParam', d, label(a[0])); const k = tag(a[0]); if (!window.__progs[k]) { const src = psrc.get(a[0]) || ''; window.__progs[k] = {ms: 0, len: src.length, defs: (src.match(/^#define [A-Z_0-9]+/gm) || []).map(x => x.slice(8)), uni: (src.match(/uniform [a-z0-9]+ [A-Za-z0-9_]+;\s*\/\/ ?(?!x)/g) || []).length}; } window.__progs[k].ms += d; });
  for (const n of ['getShaderParameter', 'getParameter', 'readPixels', 'finish', 'clientWaitSync']) wrap(n, (g, a, d) => rec(n, d, String(a[1] === undefined ? a[0] : a[1])));
})();
"""

# (name, x, y, wait_after_s, kind). 1280x720 viewport. Coordinates were read off the screenshots of 0.1.612.
FLOW = [
    ("title-emblem", 130, 131, 1.5),
    ("title-quickstart", 320, 477, 6.0),     # -> tutorial galaxy (the new game builds on this click)
    ("tut-dismiss-or-skip", None, None, 0),  # filled by flow_points()
]


def summarise_click(frames, ev, t0, t1):
    seg = [d for (t, d) in frames if t0 < t <= t1]
    over = [d for d in seg if d > 50]
    gaps = [(t, d) for (t, d) in frames if t0 < t <= t0 + 3000]
    last_long = max([t for (t, d) in gaps if d > 50] or [t0])
    seg15 = [d for (t, d) in frames if t0 < t <= t0 + 1500]
    return {"worst_ms": round(max(seg15), 1) if seg15 else 0.0,
            "settle_ms": round(last_long - t0, 1) if over else 0.0,
            "blocked_ms": round(sum(max(0.0, d - 16.7) for (t, d) in gaps), 1),
            "frames_over33": sum(1 for d in seg15 if d > 33.4)}


def click(pg, x, y, hover_ms=120, hold_ms=50):
    pg.mouse.move(x, y)
    pg.wait_for_timeout(hover_ms)
    pg.mouse.down()
    pg.wait_for_timeout(hold_ms)
    pg.mouse.up()


def do_click(pg, name, x, y, wait_s, out):
    """One real click; returns the measurement dict (also appended to out)."""
    n0 = pg.evaluate("window.__ev.length")
    click(pg, x, y)
    pg.wait_for_timeout(int(wait_s * 1000))
    evs = pg.evaluate("window.__ev.slice(%d)" % n0)
    ups = [e for e in evs if e["type"] == "pointerup"]
    frames = pg.evaluate("window.__fr")
    r = {"name": name, "x": x, "y": y}
    if ups:
        u = ups[0]
        r["first_ms"] = round(u["paint"] - u["ts"], 1) if u["paint"] else None
        r["input_delay_ms"] = round(u["handled"] - u["ts"], 1)
        r.update(summarise_click(frames, u, u["ts"], u["ts"] + 3000))
    out.append(r)
    return r


def audio_summary(pg, t_from_ms=None):
    au = pg.evaluate("""() => { const a = window.__au, c = a.ctx;
      return {msgs: a.msgs.map(m => ({under: m.under, aud: m.aud, smax: m.smax, rmax: m.rmax, sig: m.sig, calls: m.calls, t: m.t, ur: m.ur})), ring: a.ring,
              ctx: c ? {rate: c.sampleRate, base: c.baseLatency, out: c.outputLatency, state: c.state} : null}; }""")
    return au


def bar_for(cpu):
    """The click and audio bar (verify web-click-bar), measured on 0.1.612 vs the weblag fixes (RTX 4090 host, muted Chrome).
    4x runs, 0.1.612: Colony first open 4.0-6.3 s, audible music underrun bursts 32-50 a minute, Quick Start 3.4 s.
    4x runs, fixed: Colony first open 2.9 s (1.8 s in an earlier quiet run), 6.8 bursts a minute, Quick Start 3.0 s (the galaxy
    build, not changed). Runs vary by about a second, so the 4x click bar sits at 3.5 s: it fails 0.1.612 on Colony and audio.
    1x: first frame <= 1000 ms, worst gap <= 1000 ms, <= 6 audible underrun bursts a minute.
    4x (a mid-range PC): first frame <= 3500 ms, worst gap <= 3500 ms, <= 10 audible bursts a minute."""
    if cpu <= 1:
        return {"first_ms": 1000.0, "worst_ms": 1000.0, "underruns_per_min": 6.0}
    return {"first_ms": 3500.0, "worst_ms": 3500.0, "underruns_per_min": 10.0}


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("url")
    ap.add_argument("out")
    ap.add_argument("--cpu", type=float, default=1.0)
    ap.add_argument("--tag", default="lag")
    ap.add_argument("--w", type=int, default=1280)
    ap.add_argument("--h", type=int, default=720)
    ap.add_argument("--settle-s", type=float, default=8.0)
    ap.add_argument("--glfirst", type=int, nargs="?", const=8, default=0, help="log every GL call over 12 ms (link, first draw of a program, uploads, blocking queries)")
    ap.add_argument("--game-args", default="", help="space separated engine arguments put into GODOT_CONFIG.args of the game page (A/B without a rebuild), e.g. '--audio-output-latency 250'")
    ap.add_argument("--pass-bar", action="store_true")
    ap.add_argument("--explore", action="store_true", help="screenshot after every click only")
    ap.add_argument("--loadt", action="store_true", help="print the game's LOADT console lines under each click")
    ap.add_argument("--query", default="")
    ap.add_argument("--keep-profile", default="")
    ap.add_argument("--onscreen", action="store_true")
    ap.add_argument("--steps", default="", help="JSON list of [name,x,y,wait_s] replacing the built-in tutorial flow")
    a = ap.parse_args()
    os.makedirs(a.out, exist_ok=True)
    server = None
    if os.path.isdir(a.url):
        server = subprocess.Popen([sys.executable, "-u", os.path.join(os.path.dirname(os.path.abspath(__file__)), "serve_web.py"), "--dir", a.url, "--port", "0"],
                                  stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        line = server.stdout.readline()
        m = re.search(r"(http://127\.0\.0\.1:\d+/)", line)
        if not m:
            server.kill(); print("could not start the local server: " + line); return 2
        a.url = m.group(1)
    try:
        return run(a)
    finally:
        if server is not None:
            server.kill()


def run(a):
    from playwright.sync_api import sync_playwright
    with sync_playwright() as p:
        prof = a.keep_profile or tempfile.mkdtemp(prefix="botf-lag-")
        # Always muted: Simon's speakers must stay silent while this runs. --mute-audio only silences the sink; the page's
        # AudioContext and the game's worklet still run, so the underrun counters are unaffected (checked below).
        args = ["--autoplay-policy=no-user-gesture-required", "--mute-audio"]
        if not a.onscreen:
            args.append("--window-position=-10000,-10000")
        ctx = p.chromium.launch_persistent_context(prof, channel="chrome", headless=False, args=args, viewport={"width": a.w, "height": a.h}, service_workers="block")
        pf.lower()
        ctx.add_init_script(INIT)
        if a.glfirst:
            ctx.add_init_script(GLFIRST)

        if a.game_args:
            def page_route(route):
                resp = route.fetch()
                t = resp.text()
                t2 = t.replace('"args":[]', '"args":%s' % json.dumps(a.game_args.split()), 1)
                if t2 == t:
                    print("game-args: no \"args\":[] in the page")
                hd = {k: v for k, v in resp.headers.items() if k.lower() not in ("content-encoding", "content-length", "transfer-encoding")}
                route.fulfill(status=resp.status, headers=hd, body=t2)
            ctx.route(re.compile(r".*/(webgl|webgpu)/(index\.html)?(\?.*)?$"), page_route)
        pg = ctx.pages[0] if ctx.pages else ctx.new_page()
        cdp = ctx.new_cdp_session(pg)
        if a.cpu > 1:
            cdp.send("Emulation.setCPUThrottlingRate", {"rate": a.cpu})
        con = []
        pg.on("console", lambda m: con.append([time.time(), m.text]))
        t_nav = time.time()
        pg.goto(a.url + a.query, wait_until="load")
        up = None
        while time.time() - t_nav < 240 * max(1.0, a.cpu):
            if any("BOTF title up" in c[1] for c in con):
                up = time.time() - t_nav
                break
            pg.wait_for_timeout(250)
        if up is None:
            print("title never came up"); ctx.close(); return 2
        print("title up in %.1f s, url %s" % (up, pg.url))
        pg.wait_for_timeout(int(a.settle_s * 1000))
        clicks = []
        marks = {}
        now = lambda: pg.evaluate("performance.now()")

        def phase(name, secs):
            t = now(); pg.wait_for_timeout(int(secs * 1000)); marks[name] = (t, now())

        def shot(n):
            pg.screenshot(path=os.path.join(a.out, "%s-%s.png" % (a.tag, n)))

        phase("title-idle", 4)
        shot("title")
        if a.steps:
            steps = json.loads(a.steps)
        else:
            steps = [["title-emblem", 130, 131, 1.5], ["title-quickstart", 320, 477, 7.0]] + json.load(open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "web_lag_flow.json")))
        for i, st in enumerate(steps):
            name, x, y, w = st[0], st[1], st[2], st[3]
            t = now()
            tc0 = time.time()
            r = do_click(pg, name, x, y, w * (1.0 + (a.cpu - 1.0) * 0.5), clicks)
            marks[name] = (t, now())
            r["loadt"] = [c[1] for c in con if c[0] >= tc0 and ("LOADT" in c[1])][:12]
            if a.glfirst:
                r["glslow"] = pg.evaluate("window.__glslow.filter(x => x[0] >= %f)" % t)
            if a.explore:
                shot("%02d-%s" % (i, name))
            print("  click %-22s first %s ms, worst %s ms, settle %s ms, blocked %s ms, >33ms frames %s" % (
                name, r.get("first_ms"), r.get("worst_ms"), r.get("settle_ms"), r.get("blocked_ms"), r.get("frames_over33")))
            if a.glfirst:
                agg = {}
                for (_t, what, d, ex) in r.get("glslow", []):
                    k = (what, ex)
                    e = agg.setdefault(k, [0, 0.0]); e[0] += 1; e[1] += d
                for (what, ex), (n, tot) in sorted(agg.items(), key=lambda kv: -kv[1][1])[:int(a.glfirst)]:
                    print("        GL %-14s x%-3d %7.1f ms  %s" % (what, n, tot, ex))
            if a.loadt:
                for l in r["loadt"]:
                    print("        " + l)
        try:
            end_info = pg.evaluate("({url: location.href, ls: (function(){try{return localStorage.getItem('botf-renderer')}catch(e){return 'x'}})()})")
        except Exception as e:
            end_info = {"err": str(e)}
        print("end page:", end_info)
        t_end = now()
        phase("end-idle", 5)
        shot("end")
        frames = pg.evaluate("window.__fr")
        lts = pg.evaluate("window.__lt")
        au = audio_summary(pg)
        ph = {k: pf.stats(frames, v[0], v[1]) for k, v in marks.items()}
        res = {"cpu": a.cpu, "url": pg.url, "title_up_s": up, "clicks": clicks, "phases": ph, "audio": au,
               "longtasks_ge50": [[round(t), round(d)] for (t, d) in lts if d >= 50],
               "console_errors": [c[1] for c in con if "rror" in c[1] and "lagdbg" not in c[1]][:20]}
        m = au["msgs"]
        if m:
            dur_s = max(1e-9, m[-1]["t"] - m[0]["t"])
            res["audio_summary"] = {"ring_samples": au["ring"], "ring_ms": round(1000.0 * au["ring"] / 2 / (au["ctx"] or {}).get("rate", 48000), 1) if au["ctx"] else None,
                                    "underrun_quanta_any": m[-1]["under"], "underrun_quanta_audible": m[-1]["aud"], "max_signal": round(m[-1].get("smax", 0), 4), "ring_max_seen": round(max(x.get("rmax", 0) for x in m), 4), "last_signal_t": round(m[-1].get("sig", -9), 1), "seconds": round(m[-1]["t"], 1),
                                    "ctx": au["ctx"]}
            # when did they happen (page time of the first quantum of each burst)
            bursts = []
            prev = None
            for msg in m:
                for t in msg["ur"]:
                    if prev is None or t - prev > 0.05:
                        bursts.append([round(t, 2), 1])
                    else:
                        bursts[-1][1] += 1
                    prev = t
            res["audio_summary"]["audible_bursts_t_len"] = bursts[:60]
            res["audio_summary"]["audible_bursts"] = len(bursts)
            res["audio_summary"]["audible_bursts_per_min"] = round(len(bursts) / (m[-1]["t"] / 60.0), 2) if m[-1]["t"] else 0
            res["audio_summary"]["audible_ms"] = round(m[-1]["aud"] * 128 * 1000.0 / ((au["ctx"] or {}).get("rate", 48000)), 0)
        else:
            res["audio_summary"] = None
        if a.glfirst:
            res["progs"] = pg.evaluate("window.__progs")
        json.dump(res, open(os.path.join(a.out, "%s.json" % a.tag), "w"), indent=1)
        # table
        print("\nphase stats (frame gaps):")
        for k, s in ph.items():
            print("  %-22s n %5d p50 %6.1f p95 %7.1f worst %7.1f >33ms %4.1f%%" % (k, s["n"], s["p50"], s["p95"], s["worst"], s["over33_pct"]))
        print("audio:", json.dumps(res["audio_summary"]))
        ctx.close()
        if not a.keep_profile:
            shutil.rmtree(prof, ignore_errors=True)
        if a.pass_bar:
            bar = bar_for(a.cpu)
            miss = []
            for c in clicks:
                if c.get("first_ms") is None or c["first_ms"] > bar["first_ms"]:
                    miss.append("%s first %s > %s" % (c["name"], c.get("first_ms"), bar["first_ms"]))
                if c.get("worst_ms", 0) > bar["worst_ms"]:
                    miss.append("%s worst %s > %s" % (c["name"], c.get("worst_ms"), bar["worst_ms"]))
            s = res["audio_summary"]
            if s is None:
                miss.append("no audio worklet telemetry")
            elif s["audible_bursts_per_min"] > bar["underruns_per_min"]:
                miss.append("audible audio underrun bursts/min %s > %s" % (s["audible_bursts_per_min"], bar["underruns_per_min"]))
            print("BAR:", "FAIL " + "; ".join(miss) if miss else "ok")
            return 1 if miss else 0
    return 0


if __name__ == "__main__":
    sys.exit(main())
