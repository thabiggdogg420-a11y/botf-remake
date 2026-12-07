#!/usr/bin/env python3
"""Settings > Graphics (browser) toggle, driven for real (7 Dec 2026, weblag lane; the 1 Dec report: the toggle did nothing).

  python web_toggle_test.py <loader-layout folder: index.html + webgl/ [+ webgpu/] + packs/> [--expect switch|stay]

Opens the title, Settings, clicks "Full (WebGPU)" and the confirm's Reload (real pointer clicks, muted Chrome, off-screen window),
waits, and reads where the page ended up and localStorage 'botf-renderer'.
  --expect switch : the folder carries webgpu/; the page must end on /webgpu/ with botf-renderer = webgpu, and Standard there must
                    switch back to /webgl/ with botf-renderer = webgl.
  --expect stay   : the folder has no webgpu/ (a host that carries one build); the page must stay on /webgl/ and nothing is stored,
                    i.e. the toggle never reloads the player into the same game as if it had done something.
Exit 1 on a miss. (The toast that says why is drawn by the game on the canvas; the screenshot toggle-<expect>.png shows it.)
"""
import argparse
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("dir")
    ap.add_argument("--expect", choices=["switch", "stay"], required=True)
    ap.add_argument("--out", default=".")
    a = ap.parse_args()
    here = os.path.dirname(os.path.abspath(__file__))
    srv = subprocess.Popen([sys.executable, "-u", os.path.join(here, "serve_web.py"), "--dir", a.dir, "--port", "0"], stdout=subprocess.PIPE,
                           stderr=subprocess.STDOUT, text=True)
    m = re.search(r"(http://127\.0\.0\.1:\d+/)", srv.stdout.readline())
    if not m:
        srv.kill(); print("no server"); return 2
    url = m.group(1)
    from playwright.sync_api import sync_playwright
    prof = tempfile.mkdtemp(prefix="botf-tog-")
    ok = False
    try:
        with sync_playwright() as p:
            ctx = p.chromium.launch_persistent_context(prof, channel="chrome", headless=False, service_workers="block",
                                                       args=["--mute-audio", "--window-position=-10000,-10000", "--use-angle=d3d11", "--enable-unsafe-webgpu", "--ignore-gpu-blocklist"],
                                                       viewport={"width": 1280, "height": 720})
            pg = ctx.pages[0]
            con = []
            pg.on("console", lambda x: con.append(x.text))
            pg.goto(url, wait_until="load")
            t0 = time.time()
            while time.time() - t0 < 120 and not any("BOTF title up" in c for c in con):
                pg.wait_for_timeout(250)
            pg.wait_for_timeout(3000)

            def click(x, y):
                pg.mouse.move(x, y); pg.wait_for_timeout(120); pg.mouse.down(); pg.wait_for_timeout(50); pg.mouse.up(); pg.wait_for_timeout(1500)
            click(426, 663)       # Settings
            click(822, 380)       # Full (WebGPU)
            pg.screenshot(path=os.path.join(a.out, "toggle-%s-confirm.png" % a.expect))
            click(771, 399)       # Reload
            pg.wait_for_timeout(9000 if a.expect == "switch" else 5000)
            end = pg.evaluate("({url: location.href, ls: (function(){try{return localStorage.getItem('botf-renderer')}catch(e){return 'x'}})()})")
            pg.screenshot(path=os.path.join(a.out, "toggle-%s.png" % a.expect))
            print("end:", end)
            if a.expect == "switch":
                ok = "/webgpu/" in end["url"] and end["ls"] == "webgpu"
                if ok:   # and back: on the WebGPU page the Standard button must switch to WebGL (the old build read the page as WebGL, so it never did)
                    con.clear()
                    t0 = time.time()
                    while time.time() - t0 < 120 and not any("BOTF title up" in c for c in con):
                        pg.wait_for_timeout(250)
                    pg.wait_for_timeout(3000)
                    click(426, 663)
                    click(755, 380)   # Standard
                    pg.screenshot(path=os.path.join(a.out, "toggle-back-confirm.png"))
                    click(771, 399)
                    pg.wait_for_timeout(9000)
                    end2 = pg.evaluate("({url: location.href, ls: (function(){try{return localStorage.getItem('botf-renderer')}catch(e){return 'x'}})()})")
                    print("back:", end2)
                    ok = "/webgl/" in end2["url"] and end2["ls"] == "webgl"
            else:
                ok = "/webgl/" in end["url"] and end["ls"] is None
            ctx.close()
    finally:
        srv.kill()
        shutil.rmtree(prof, ignore_errors=True)
    print("TOGGLE %s: %s" % (a.expect, "ok" if ok else "FAIL"))
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
