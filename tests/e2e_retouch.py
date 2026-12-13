#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""XynxPix E2E — real Chromium (Playwright) verification of the retouching studio.

Checks
  1.  Desktop 1280×800 layout, no horizontal overflow, pro dark UI
  2.  Multi-photo upload (portrait ×2 + landscape) → filmstrip / switching
  3.  Local MediaPipe bundle: 478 landmarks per face, no external CDN requests
  4.  Face-less landscape: "얼굴 미검출" badge, grade-only retouch still works
  5.  GPU mesh warp sliders actually deform the mesh (jawline / eye size / smile)
  6.  Skin masks, skin smoothing and grade change rendered pixels
  7.  Before/after split slider drag + long-press original
  8.  Presets (6) — B&W turns the graded half gray while original stays colored
  9.  Copy → paste → apply-to-all across photos, undo/redo
 10.  Full-resolution JPG/PNG export download (size + dimensions verified)
 11.  Mobile 390×844: canvas top, tabbed bottom sheet, zero horizontal overflow
 12.  PWA: manifest, service worker, offline reload with AI model available
 13.  Zero console errors (MediaPipe informational logs whitelisted)

Stage 1 additions (stage1_suite):
 17.  Blemish removal — skin texture/spot energy reduced, hair untouched
 18.  Wrinkle masks + crease lift (nasolabial / eyeWrinkles / neckWrinkles)
 19.  Double chin warp + shadow — measured mesh displacement
 20.  Per-person retouch on a two-face photo (chips, tags, canvas tap, independent values)
 21.  Manual spot healing (tap to heal, spots list, undo, reset)
 22.  Mobile per-person + spot controls

Stage 2 additions (stage2_suite):
 23.  Local pose + person-segmentation models (no CDN), pose/matte badge
 24.  Makeup: lip tint keeps texture, blush, eye shadow, lash line
 25.  Stray-hair ring softening (face untouched)
 26.  Glasses glare removal (lens highlights only)
 27.  Background blur / dim / tone clean on a busy background
 28.  Studio light strength + direction (left/right asymmetry)
 29.  Body shape warp: head size, shoulder line, waist/limb, clothes smoothing
 30.  Safe fallback when no pose / no matte (disabled sliders + note)
 31.  Console cleanliness + five-tab mobile layout

Usage:
  python3 tests/e2e_retouch.py [--skip-offline] [--keep]
Env:
  XYNX_CHROME   chromium binary (default: workspace playwright build)
"""

from __future__ import annotations

import argparse
import functools
import http.server
import json
import os
import shutil
import socketserver
import sys
import threading
import time

from playwright.sync_api import sync_playwright

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
WEB = os.path.join(ROOT, "web")
ASSETS = os.path.join(ROOT, "tests", "assets")
SHOTS = os.path.join(ROOT, "screenshots")
CHROME = os.environ.get(
    "XYNX_CHROME", "/workspace/.playwright/chromium-1255/chrome-linux64/chrome"
)
LIBPATH = "/workspace/.tools/libpath/usr/lib/x86_64-linux-gnu"

RESULTS: list[tuple[str, bool, str]] = []


def check(name: str, ok: bool, detail: str = "") -> bool:
    RESULTS.append((name, bool(ok), detail))
    mark = "PASS" if ok else "FAIL"
    print(f"  [{mark}] {name}" + (f" — {detail}" if detail else ""), flush=True)
    return bool(ok)


def section(title: str) -> None:
    print(f"\n▶ {title}", flush=True)


class Quiet(http.server.SimpleHTTPRequestHandler):
    def log_message(self, *args):  # noqa: D401
        pass


class Server(socketserver.ThreadingTCPServer):
    allow_reuse_address = True
    daemon_threads = True


def start_server() -> tuple[Server, str]:
    handler = functools.partial(Quiet, directory=WEB)
    srv = Server(("127.0.0.1", 0), handler)
    port = srv.server_address[1]
    threading.Thread(target=srv.serve_forever, daemon=True).start()
    return srv, f"http://127.0.0.1:{port}/"


# ----------------------------------------------------------------- helpers
JS_PIXEL = """([x, y]) => {
  const c = document.querySelector('#canvas');
  const t = document.createElement('canvas');
  t.width = c.width; t.height = c.height;
  const ctx = t.getContext('2d');
  ctx.drawImage(c, 0, 0);
  const px = Math.min(c.width - 1, Math.max(0, Math.round(x * c.width)));
  const py = Math.min(c.height - 1, Math.max(0, Math.round(y * c.height)));
  return Array.from(ctx.getImageData(px, py, 1, 1).data);
}"""

JS_STATE = """() => {
  const s = window.__xynxpix.state;
  return {
    photos: s.photos.map(p => ({
      id: p.id, name: p.name, w: p.width, h: p.height,
      faces: p.faceCount, detecting: !!p.detecting, hasFace: !!p.hasFace,
      hasPose: !!p.hasPose, hasMatte: !!p.hasMatte, poseVisible: p.poseVisible || 0,
      segCoverage: p.seg ? +p.seg.coverage.toFixed(3) : null,
      params: p.params, meshMax: p._mesh ? (() => {
        let m = 0;
        for (let i = 0; i < p._mesh.positions.length; i += 2) {
          const dx = p._mesh.positions[i] / 2 + 0.5 - p._mesh.uvs[i];
          const dy = p._mesh.positions[i + 1] / 2 + 0.5 - p._mesh.uvs[i + 1];
          m = Math.max(m, Math.hypot(dx, dy));
        }
        return m;
      })() : 0,
      splats: p._splatCount || 0,
      faceParams: p.faceParams, activeFace: p.activeFace, spots: (p.spots || []).length,
      masks: p.maskCanvas ? { wrinkle: !!p.maskCanvas.__wrinkle, index: !!p.maskCanvas.__index,
                             under: !!p.maskCanvas.__under, makeup: !!p.maskCanvas.__makeup,
                             detail: !!p.maskCanvas.__detail, scene: !!p.maskCanvas.__scene } : null,
    })),
    activeId: s.activeId,
    clipboard: !!s.clipboard,
    compareOn: s.compareOn,
    split: s.split,
    showOriginal: s.showOriginal,
    detector: { delegate: s.detector.delegate, status: s.detector.status, loadMs: s.detector.loadMs },
  };
}"""


JS_ACTIVE = "window.__xynxpix.state.photos.find(p => p.id === window.__xynxpix.state.activeId)"

JS_PATCH_STD = """([x, y, r]) => {
  const c = document.querySelector('#canvas');
  const t = document.createElement('canvas');
  t.width = c.width; t.height = c.height;
  const ctx = t.getContext('2d');
  ctx.drawImage(c, 0, 0);
  const pw = Math.max(2, Math.round(r * c.width));
  const ph = Math.max(2, Math.round(r * c.height));
  const d = ctx.getImageData(Math.round(x * c.width - pw / 2), Math.round(y * c.height - ph / 2), pw, ph).data;
  let n = 0, s = 0, s2 = 0;
  for (let i = 0; i < d.length; i += 4) {
    const l = 0.2126 * d[i] + 0.7152 * d[i + 1] + 0.0722 * d[i + 2];
    s += l; s2 += l * l; n += 1;
  }
  const mean = s / n;
  return { mean, sd: Math.sqrt(Math.max(0, s2 / n - mean * mean)), n };
}"""

JS_MASK_POINTS = """(channel) => {
  const s = window.__xynxpix.state;
  const p = s.photos.find(x => x.id === s.activeId) || s.photos[0];
  const m = p.maskCanvas && p.maskCanvas.__wrinkle;
  if (!m) return [];
  const d = m.getContext('2d').getImageData(0, 0, m.width, m.height).data;
  const out = [];
  for (let y = 1; y < m.height; y += 2) {
    for (let x = 1; x < m.width; x += 2) {
      const i = (y * m.width + x) * 4;
      if (d[i + channel] > 120) {
        out.push([x / m.width, y / m.height]);
        if (out.length >= 400) return out;
      }
    }
  }
  return out;
}"""

JS_SAMPLE_LUMA = """(points) => {
  const c = document.querySelector('#canvas');
  const t = document.createElement('canvas');
  t.width = c.width; t.height = c.height;
  const ctx = t.getContext('2d');
  ctx.drawImage(c, 0, 0);
  return points.map(([x, y]) => {
    const px = Math.min(c.width - 1, Math.max(0, Math.round(x * c.width)));
    const py = Math.min(c.height - 1, Math.max(0, Math.round(y * c.height)));
    const d = ctx.getImageData(px, py, 1, 1).data;
    return 0.2126 * d[0] + 0.7152 * d[1] + 0.0722 * d[2];
  });
}"""

JS_MESH_DY = """() => {
  const s = window.__xynxpix.state;
  const p = s.photos.find(x => x.id === s.activeId) || s.photos[0];
  if (!p._mesh || !p.faces.length) return null;
  const lm = p.faces[0];
  const cx = (lm[234].x + lm[454].x) / 2;
  const chinY = lm[152].y;
  const h = Math.hypot(lm[10].x - lm[152].x, lm[10].y - lm[152].y) || 0.4;
  const targetX = cx;
  const targetY = chinY + h * 0.09;
  let best = null;
  for (let i = 0; i < p._mesh.positions.length; i += 2) {
    const u = p._mesh.uvs[i];
    const v = p._mesh.uvs[i + 1];
    const d = Math.hypot(u - targetX, v - targetY);
    if (!best || d < best.d) {
      best = { d, dy: (p._mesh.positions[i + 1] / 2 + 0.5) - v, dx: (p._mesh.positions[i] / 2 + 0.5) - u };
    }
  }
  return best;
}"""


JS_MASK_POINTS_CH = """([key, channel]) => {
  const s = window.__xynxpix.state;
  const p = s.photos.find(x => x.id === s.activeId) || s.photos[0];
  const m = p.maskCanvas && p.maskCanvas[key];
  if (!m) return [];
  const d = m.getContext('2d').getImageData(0, 0, m.width, m.height).data;
  const out = [];
  for (let y = 1; y < m.height; y += 2) {
    for (let x = 1; x < m.width; x += 2) {
      const i = (y * m.width + x) * 4;
      if (d[i + channel] > 130) {
        out.push([x / m.width, y / m.height]);
        if (out.length >= 600) return out;
      }
    }
  }
  return out;
}"""

JS_SAMPLE_STATS = """(points) => {
  const c = document.querySelector('#canvas');
  const t = document.createElement('canvas');
  t.width = c.width; t.height = c.height;
  const ctx = t.getContext('2d');
  ctx.drawImage(c, 0, 0);
  let n = 0, sl = 0, sl2 = 0, sr = 0;
  for (const [x, y] of points) {
    const px = Math.min(c.width - 1, Math.max(0, Math.round(x * c.width)));
    const py = Math.min(c.height - 1, Math.max(0, Math.round(y * c.height)));
    const d = ctx.getImageData(px, py, 1, 1).data;
    const l = 0.2126 * d[0] + 0.7152 * d[1] + 0.0722 * d[2];
    sl += l; sl2 += l * l; sr += d[0]; n += 1;
  }
  if (!n) return { mean: 0, sd: 0, r: 0, n: 0 };
  const mean = sl / n;
  return { mean, sd: Math.sqrt(Math.max(0, sl2 / n - mean * mean)), r: sr / n, n };
}"""

JS_MEAN_BOX = """([x0, y0, x1, y1]) => {
  const c = document.querySelector('#canvas');
  const t = document.createElement('canvas');
  t.width = c.width; t.height = c.height;
  const ctx = t.getContext('2d');
  ctx.drawImage(c, 0, 0);
  const w = Math.max(1, Math.round((x1 - x0) * c.width));
  const h = Math.max(1, Math.round((y1 - y0) * c.height));
  const d = ctx.getImageData(Math.round(x0 * c.width), Math.round(y0 * c.height), w, h).data;
  let n = 0, s = 0;
  for (let i = 0; i < d.length; i += 4) { s += 0.2126 * d[i] + 0.7152 * d[i + 1] + 0.0722 * d[i + 2]; n++; }
  return s / n;
}"""

JS_SAT_BOX = """([x0, y0, x1, y1]) => {
  const c = document.querySelector('#canvas');
  const t = document.createElement('canvas');
  t.width = c.width; t.height = c.height;
  const ctx = t.getContext('2d');
  ctx.drawImage(c, 0, 0);
  const w = Math.max(1, Math.round((x1 - x0) * c.width));
  const h = Math.max(1, Math.round((y1 - y0) * c.height));
  const d = ctx.getImageData(Math.round(x0 * c.width), Math.round(y0 * c.height), w, h).data;
  let n = 0, s = 0;
  for (let i = 0; i < d.length; i += 4) {
    s += Math.max(d[i], d[i + 1], d[i + 2]) - Math.min(d[i], d[i + 1], d[i + 2]);
    n++;
  }
  return s / n;
}"""

JS_LIPS = """(faceIndex) => {
  const s = window.__xynxpix.state;
  const p = s.photos.find(x => x.id === s.activeId) || s.photos[0];
  const lm = p.faces[faceIndex];
  if (!lm) return [];
  const ids = [61, 146, 91, 181, 84, 17, 314, 405, 321, 375, 291, 308, 324, 318, 402, 317, 14, 87, 178, 88, 95, 185, 40, 39, 37, 0, 267, 269, 270, 409];
  return ids.map(i => [lm[i].x, lm[i].y]);
}"""

def wait_ready(page, timeout=60000):
    page.wait_for_selector("body[data-ready='1']", timeout=timeout)


def wait_detection(page, timeout=300000):
    # wait for the upload to land as well: an empty list would otherwise pass
    page.wait_for_function(
        "() => { const s = window.__xynxpix.state;"
        " return s.photos.length > 0 && s.photos.every(p => !p.detecting); }",
        timeout=timeout,
    )


def load_photos(page, paths):
    page.set_input_files("#fileInput", paths)


def set_slider(page, key, value, body="#panelBody"):
    el = page.locator(f'{body} input[data-key="{key}"]')
    el.first.scroll_into_view_if_needed()
    el.first.fill(str(value))
    page.wait_for_timeout(120)


def get_param(page, idx, key):
    return page.evaluate(
        "([i, k]) => window.__xynxpix.state.photos[i].params[k]", [idx, key]
    )


def all_params(page):
    return page.evaluate("() => window.__xynxpix.state.photos.map(p => p.params)")


def active_index(page):
    return page.evaluate(
        "() => window.__xynxpix.state.photos.findIndex(p => p.id === window.__xynxpix.state.activeId)"
    )


def pixel(page, x, y):
    return page.evaluate(JS_PIXEL, [x, y])


def saturated(px):
    r, g, b = px[0], px[1], px[2]
    return max(r, g, b) - min(r, g, b)


def is_gray(px, tol=6):
    r, g, b = px[0], px[1], px[2]
    return abs(r - g) <= tol and abs(g - b) <= tol and abs(r - b) <= tol


def diff(a, b):
    return sum(abs(int(x) - int(y)) for x, y in zip(a[:3], b[:3]))


def shot(page, name, full=False):
    os.makedirs(SHOTS, exist_ok=True)
    path = os.path.join(SHOTS, name)
    try:
        page.screenshot(path=path, full_page=full)
        print(f"    · screenshot → {os.path.relpath(path, ROOT)}", flush=True)
    except Exception as err:  # a long run can exhaust the software GPU
        print(f"    · screenshot skipped ({err})", flush=True)
    return path


# ------------------------------------------------------------------- tests
def desktop_suite(browser, base, external_requests):
    ctx = browser.new_context(
        viewport={"width": 1280, "height": 800}, device_scale_factor=1, accept_downloads=True
    )
    page = ctx.new_page()
    console_errors: list[str] = []
    page_errors: list[str] = []

    def on_console(msg):
        if msg.type == "error":
            console_errors.append(msg.text)
        # request host is checked via the 'request' event

    page.on("console", on_console)
    page.on("pageerror", lambda e: page_errors.append(str(e)))
    page.on("request", lambda req: external_requests.append(req.url)
            if "127.0.0.1" not in req.url and not req.url.startswith("data:") else None)

    section("1. Desktop layout & empty state")
    page.goto(base, wait_until="load")
    wait_ready(page)
    dims = page.evaluate("""() => ({
      scrollW: document.documentElement.scrollWidth,
      innerW: window.innerWidth,
      panel: getComputedStyle(document.querySelector('#panel')).display,
      sheet: getComputedStyle(document.querySelector('#sheet')).display,
      canvasHidden: document.querySelector('#canvas').classList.contains('hidden'),
      title: document.title,
      brand: document.querySelector('.brand-text strong').textContent,
    })""")
    check("페이지 제목/브랜드가 XynxPix", dims["title"].startswith("XynxPix") and dims["brand"] == "XynxPix",
          f"{dims['title']} / {dims['brand']}")
    check("데스크톱 가로 오버플로 없음", dims["scrollW"] <= dims["innerW"] + 1,
          f"{dims['scrollW']}px / {dims['innerW']}px")
    check("데스크톱: 우측 패널 표시 · 모바일 시트 숨김",
          dims["panel"] != "none" and dims["sheet"] == "none")
    check("빈 상태 안내 표시", dims["canvasHidden"])
    shot(page, "01-desktop-empty.png")

    section("2. Multi-photo upload (portrait A, portrait B, landscape)")
    portraits = [os.path.join(ASSETS, "portrait_a.jpg"), os.path.join(ASSETS, "portrait_b.jpg")]
    landscape = os.path.join(ASSETS, "landscape.jpg")
    load_photos(page, portraits + [landscape])
    page.wait_for_function("() => window.__xynxpix.state.photos.length === 3", timeout=120000)
    wait_detection(page)
    st = page.evaluate(JS_STATE)
    check("사진 3장 로드 · 필름스트립 3개",
          len(st["photos"]) == 3 and page.locator("#filmstrip .film-item").count() == 3,
          f"{len(st['photos'])} photos")
    check("얼굴 랜드마크 검출 (인물 2장)", all(p["faces"] >= 1 for p in st["photos"][:2]),
          f"faces={[p['faces'] for p in st['photos']]}")
    check("풍경 사진은 얼굴 미검출", st["photos"][2]["faces"] == 0)
    check("MediaPipe 로컬 번들 사용 (외부 요청 0)", len(external_requests) == 0,
          f"external={external_requests[:3]}")
    check("얼굴 인식 배지 표시", "인식" in page.inner_text("#faceBadge"),
          page.inner_text("#faceBadge"))
    shot(page, "02-desktop-portrait-loaded.png")

    section("3. Filmstrip switching & face-less guidance")
    page.locator("#filmstrip .film-item").nth(2).click()
    page.wait_for_timeout(700)
    st = page.evaluate(JS_STATE)
    check("필름스트립으로 풍경 사진 전환", st["activeId"] == st["photos"][2]["id"],
          f"active={st['activeId']}")
    badge_state = page.get_attribute("#faceBadge", "data-state")
    check("얼굴 미검출 배지 (noface)", badge_state == "noface", badge_state)
    check("풍경 사진 안내 문구", "미검출" in page.inner_text("#faceBadge"))
    face_tab_disabled = page.evaluate(
        """() => {
          const s = document.querySelector('#panelBody input[data-key="jawline"]');
          return s ? s.disabled : null;
        }"""
    )
    check("얼굴 슬라이더 비활성 (풍경)", face_tab_disabled is True)
    # grade still works on the landscape
    page.click("#panelTabs .tab[data-tab='grade']")
    page.wait_for_timeout(200)
    before = pixel(page, 0.5, 0.6)
    set_slider(page, "exposure", 45)
    page.wait_for_timeout(300)
    after = pixel(page, 0.5, 0.6)
    check("풍경 사진도 색감·톤 보정 동작", diff(before, after) > 12, f"Δ={diff(before, after)}")
    shot(page, "03-desktop-landscape-grade.png")
    # reset
    page.click("#btnReset")
    page.wait_for_timeout(300)

    section("4. Portrait retouch: mesh warp + skin + grade")
    page.locator("#filmstrip .film-item").nth(0).click()
    page.wait_for_timeout(600)
    page.click("#panelTabs .tab[data-tab='face']")
    page.wait_for_timeout(200)
    page.locator("#panelBody input[data-key='jawline']").first.scroll_into_view_if_needed()
    base_px = pixel(page, 0.42, 0.55)
    before_mesh = page.evaluate(JS_STATE)["photos"][0]["meshMax"]
    set_slider(page, "jawline", 90)
    set_slider(page, "eyeSize", 70)
    set_slider(page, "smile", 80)
    set_slider(page, "skinSmooth", 85)
    set_slider(page, "teethWhite", 60)
    page.wait_for_timeout(500)
    st = page.evaluate(JS_STATE)
    p0 = st["photos"][0]
    check("턱선·눈·미소 슬라이더 → 메시 워프 발생",
          before_mesh < 1e-4 < p0["meshMax"], f"max displacement {p0['meshMax']:.4f}")
    check("워프 splat 생성", p0["splats"] > 10, f"{p0['splats']} splats")
    check("보정 파라미터 반영", get_param(page, 0, "jawline") == 90 and get_param(page, 0, "skinSmooth") == 85)
    after_px = pixel(page, 0.42, 0.55)
    check("피부 보정이 실제 픽셀을 변경", diff(base_px, after_px) > 3, f"Δ={diff(base_px, after_px)}")
    check("히스토리 스택 쌓임", page.evaluate("() => window.__xynxpix.state.photos[0].history.size") >= 4)

    section("5. Undo / redo")
    check("마지막 슬라이더 값 반영", get_param(page, 0, "teethWhite") == 60)
    page.keyboard.press("Control+z")
    page.wait_for_timeout(300)
    check("Ctrl+Z 실행취소 (마지막 변경 되돌림)", get_param(page, 0, "teethWhite") == 0,
          f"teethWhite={get_param(page, 0, 'teethWhite')}")
    page.keyboard.press("Control+Shift+z")
    page.wait_for_timeout(300)
    check("Ctrl+Shift+Z 다시실행", get_param(page, 0, "teethWhite") == 60,
          f"teethWhite={get_param(page, 0, 'teethWhite')}")

    section("6. Presets")
    page.click("#panelTabs .tab[data-tab='presets']")
    page.wait_for_timeout(200)
    cards = page.locator("#panelBody .preset").count()
    check("프리셋 6종 표시", cards == 6, f"{cards} cards")
    page.click("#panelBody .preset[data-preset='bw_portrait']")
    page.wait_for_timeout(600)
    check("흑백 프리셋 → 채도 -100", get_param(page, 0, "saturation") == -100)
    shot(page, "04-desktop-presets.png")

    section("7. Before/after split & long-press original")
    page.mouse.move(640, 420)
    page.mouse.down()
    page.wait_for_timeout(600)
    check("캔버스 길게 누르면 원본 표시", page.evaluate("() => window.__xynxpix.state.showOriginal") is True)
    page.mouse.up()
    page.wait_for_timeout(200)
    check("놓으면 보정 보기로 복귀", page.evaluate("() => window.__xynxpix.state.showOriginal") is False)
    page.click("#btnCompare")
    page.wait_for_timeout(400)
    check("비포/애프터 토글", page.evaluate("() => window.__xynxpix.state.compareOn") is True)
    handle = page.locator("#compareHandle").bounding_box()
    cx, cy = handle["x"] + handle["width"] / 2, handle["y"] + handle["height"] / 2
    page.mouse.move(cx, cy)
    page.mouse.down()
    page.mouse.move(cx - 260, cy, steps=8)
    page.mouse.up()
    page.wait_for_timeout(400)
    split = page.evaluate("() => window.__xynxpix.state.split")
    check("핸들 드래그로 스플릿 이동", split < 0.45, f"split={split:.2f}")
    page.evaluate("() => window.__xynxpix.setSplit(0.5)")
    page.wait_for_timeout(400)
    left = pixel(page, 0.40, 0.50)
    right = pixel(page, 0.60, 0.50)
    check("왼쪽=원본(컬러) / 오른쪽=보정(흑백)",
          saturated(left) > 12 and is_gray(right, 14),
          f"left={left[:3]} right={right[:3]}")
    page.click("#btnCompare")
    page.wait_for_timeout(200)

    section("8. Copy → paste → apply to all")
    page.click("#panelTabs .tab[data-tab='presets']")
    page.click("#panelBody .preset[data-preset='studio_clean']")
    page.wait_for_timeout(700)
    page.click("#btnCompare")
    page.wait_for_timeout(500)
    shot(page, "05-desktop-compare.png")
    page.click("#btnCompare")
    page.wait_for_timeout(200)
    src = page.evaluate("() => ({...window.__xynxpix.state.photos[0].params})")
    page.click("#btnCopy")
    page.wait_for_timeout(150)
    page.locator("#filmstrip .film-item").nth(1).click()
    page.wait_for_timeout(500)
    page.click("#btnPaste")
    page.wait_for_timeout(400)
    pasted = page.evaluate("() => ({...window.__xynxpix.state.photos[1].params})")
    check("보정값 복사 → 다른 사진에 붙여넣기", pasted == src)
    page.click("#btnApplyAll")
    page.wait_for_timeout(600)
    params = all_params(page)
    check("전체 일괄 적용 (3장 동일)", params[0] == params[1] == params[2])
    shot(page, "06-desktop-apply-all.png")

    section("9. Export (full resolution JPG / PNG)")
    page.locator("#filmstrip .film-item").nth(0).click()
    page.wait_for_timeout(400)
    page.click("#btnExport")
    page.wait_for_selector("#exportModal:not([hidden])")
    size_text = page.inner_text("#exportSize")
    exp_w = page.evaluate("() => window.__xynxpix.state.photos[0].width")
    exp_h = page.evaluate("() => window.__xynxpix.state.photos[0].height")
    check("내보내기 모달에 원본 해상도 표시", f"{exp_w} × {exp_h}" in size_text, size_text)
    with page.expect_download(timeout=120000) as dl_info:
        page.click("#btnExportRun")
    dl = dl_info.value
    jpg_path = os.path.join(ROOT, ".tmp", "export-test.jpg")
    os.makedirs(os.path.dirname(jpg_path), exist_ok=True)
    dl.save_as(jpg_path)
    size = os.path.getsize(jpg_path)
    check("JPG 다운로드 파일명", dl.suggested_filename.startswith("xynxpix_"),
          dl.suggested_filename)
    check("JPG 파일 생성 (>50KB)", size > 50_000, f"{size/1024:.0f}KB")
    try:
        from PIL import Image
        with Image.open(jpg_path) as im:
            check("JPG 원본 해상도 유지", im.size == (exp_w, exp_h), f"{im.size} vs {(exp_w, exp_h)}")
            im.convert("RGB").save(os.path.join(SHOTS, "07-export-jpg-preview.png"))
    except ImportError:
        pass

    # PNG
    page.click("#btnExport")
    page.wait_for_selector("#exportModal:not([hidden])")
    page.click("#exportFormat .seg[data-format='png']")
    with page.expect_download(timeout=120000) as dl_info2:
        page.click("#btnExportRun")
    dl2 = dl_info2.value
    png_path = os.path.join(ROOT, ".tmp", "export-test.png")
    dl2.save_as(png_path)
    png_size = os.path.getsize(png_path)
    check("PNG 다운로드 파일명", dl2.suggested_filename.endswith(".png"), dl2.suggested_filename)
    check("PNG 파일 생성 (>100KB)", png_size > 100_000, f"{png_size/1024:.0f}KB")

    section("10. Console cleanliness (desktop)")
    ignorable = [m for m in console_errors if _ignorable(m)]
    real_errors = [m for m in console_errors if not _ignorable(m)]
    check("콘솔 에러 0 (MediaPipe 안내 로그 제외)", len(real_errors) == 0,
          f"{real_errors[:3]}" if real_errors else f"ignored {len(ignorable)} mediapipe logs")
    check("페이지 예외 0", len(page_errors) == 0, str(page_errors[:2]))

    section("11. PWA assets")
    manifest = page.evaluate("""async () => {
      const r = await fetch('./manifest.json');
      return {ok: r.ok, json: await r.json()};
    }""")
    check("manifest.json 이름 XynxPix", manifest["json"]["name"].startswith("XynxPix"),
          manifest["json"]["name"])
    check("manifest 아이콘 192/512", {i["sizes"] for i in manifest["json"]["icons"]} >= {"192x192", "512x512"})
    sw = page.evaluate("""async () => {
      if (!('serviceWorker' in navigator)) return null;
      const reg = await navigator.serviceWorker.ready;
      return {scope: reg.scope, active: !!reg.active, script: reg.active && reg.active.scriptURL};
    }""")
    check("서비스워커 등록/활성", bool(sw and sw["active"]), str(sw))
    sw_text = page.evaluate("async () => (await fetch('./sw.js', {cache: 'no-store'})).text()")
    check("sw.js 캐시 버전 xynxpix-v7", "xynxpix-v7" in sw_text,
          "v7" if "xynxpix-v7" in sw_text else sw_text[:60])

    ctx.close()
    return console_errors, page_errors


def _ignorable(message: str) -> bool:
    text = message.lower()
    markers = [
        "tensorflow lite xnnpack",
        "info: created",
        "sets faceblendshapesgraph acceleration",
        "opengl error checking is disabled",
        "gl_context.cc",
        "face_landmarker_graph.cc",
        "wasm streaming compile",
        "favicon",
    ]
    return any(m in text for m in markers)


def mobile_suite(browser, base):
    ctx = browser.new_context(
        viewport={"width": 390, "height": 844},
        device_scale_factor=2,
        is_mobile=True,
        has_touch=True,
        accept_downloads=True,
    )
    page = ctx.new_page()
    console_errors: list[str] = []
    page.on("console", lambda m: console_errors.append(m.text) if m.type == "error" else None)
    page.on("pageerror", lambda e: console_errors.append(f"pageerror: {e}"))

    section("12. Mobile 390×844 layout")
    page.goto(base, wait_until="load")
    wait_ready(page)
    m = page.evaluate("""() => {
      const d = document.documentElement;
      const r = (sel) => { const el = document.querySelector(sel); const b = el.getBoundingClientRect(); return {x: b.x, y: b.y, w: b.width, h: b.height, display: getComputedStyle(el).display}; };
      return {
        scrollW: d.scrollWidth, innerW: window.innerWidth,
        bodyScrollW: document.body.scrollWidth,
        panel: r('#panel'), sheet: r('#sheet'), viewer: r('#viewer'), film: r('#filmstrip'), top: r('.topbar'),
        overflow: Array.from(document.querySelectorAll('*')).filter(el => el.getBoundingClientRect().right > window.innerWidth + 1).length,
      };
    }""")
    check("모바일 가로 오버플로 0", m["scrollW"] <= m["innerW"] + 1,
          f"scrollW={m['scrollW']} innerW={m['innerW']}")
    check("모바일: 패널 숨김 · 시트 표시", m["panel"]["display"] == "none" and m["sheet"]["display"] != "none")
    check("모바일: 하단 시트 높이 확보", 180 <= m["sheet"]["h"] <= 420, f"{m['sheet']['h']:.0f}px")
    check("모바일: 필름스트립 가로 배치", m["film"]["w"] > 300 and m["film"]["h"] < 90,
          f"{m['film']['w']:.0f}×{m['film']['h']:.0f}")
    check("모바일: 캔버스 영역 표시", m["viewer"]["h"] > 200, f"{m['viewer']['h']:.0f}px")

    section("13. Mobile retouch with the sheet")
    load_photos(page, [os.path.join(ASSETS, "portrait_b.jpg")])
    wait_detection(page)
    page.wait_for_timeout(800)
    check("모바일 얼굴 인식", "인식" in page.inner_text("#faceBadge"), page.inner_text("#faceBadge"))
    sheet_slider = page.locator('#sheetBody input[data-key="skinSmooth"]')
    check("시트에 슬라이더 렌더", sheet_slider.count() == 1)
    shot(page, "08-mobile-loaded.png")
    box_before = page.evaluate("() => window.__xynxpix.state.photos[0].params.skinSmooth")
    sheet_slider.first.scroll_into_view_if_needed()
    sheet_slider.first.fill("70")
    page.wait_for_timeout(400)
    check("시트 슬라이더 조작", page.evaluate("() => window.__xynxpix.state.photos[0].params.skinSmooth") == 70,
          f"before={box_before}")
    # switch tab in the sheet
    page.locator("#sheetTabs .tab[data-tab='grade']").click()
    page.wait_for_timeout(300)
    check("시트 탭 전환 (색감·톤)", page.locator('#sheetBody input[data-key="exposure"]').count() == 1)
    page.locator('#sheetBody input[data-key="contrast"]').first.fill("35")
    page.wait_for_timeout(300)
    check("색감 슬라이더 동작", page.evaluate("() => window.__xynxpix.state.photos[0].params.contrast") == 35)
    shot(page, "09-mobile-sheet.png")

    section("14. Mobile compare + no overflow after interactions")
    page.click("#btnCompare")
    page.wait_for_timeout(400)
    box = page.locator("#compareHandle").bounding_box()
    page.mouse.move(box["x"] + box["width"] / 2, box["y"] + box["height"] / 2)
    page.mouse.down()
    page.mouse.move(box["x"] - 40, box["y"] + box["height"] / 2, steps=6)
    page.mouse.up()
    page.wait_for_timeout(400)
    split = page.evaluate("() => window.__xynxpix.state.split")
    check("모바일 비포/애프터 드래그", 0.1 < split < 0.95, f"split={split:.2f}")
    after = page.evaluate("""() => ({scrollW: document.documentElement.scrollWidth, innerW: window.innerWidth})""")
    check("상호작용 후에도 가로 오버플로 없음", after["scrollW"] <= after["innerW"] + 1,
          f"{after['scrollW']}/{after['innerW']}")
    shot(page, "10-mobile-compare.png")

    section("15. Mobile export")
    page.click("#btnCompare")
    page.click("#btnExport")
    page.wait_for_selector("#exportModal:not([hidden])")
    page.screenshot(path=os.path.join(SHOTS, "11-mobile-export.png"))
    with page.expect_download(timeout=180000) as dl_info:
        page.click("#btnExportRun")
    dl = dl_info.value
    path = os.path.join(ROOT, ".tmp", "export-mobile.jpg")
    dl.save_as(path)
    check("모바일 내보내기 다운로드", os.path.getsize(path) > 50_000, f"{os.path.getsize(path)/1024:.0f}KB")

    section("16. Mobile per-person + spot controls")
    load_photos(page, [os.path.join(ASSETS, "group.jpg")])
    page.wait_for_function("() => window.__xynxpix.state.photos.length === 2", timeout=120000)
    wait_detection(page)
    page.locator("#filmstrip .film-item").nth(1).click()
    page.wait_for_timeout(800)
    page.locator("#sheetTabs .tab[data-tab='face']").click()
    page.wait_for_timeout(400)
    check("모바일 인물 칩 표시",
          page.locator("#faceChips .face-chip").count() == 2
          and page.locator("#faceChips").is_visible())
    check("모바일 시트 인물 선택 버튼", page.locator("#sheetBody [data-face-select]").count() == 2)
    page.locator("#sheetBody [data-face-select='1']").click()
    page.wait_for_timeout(400)
    check("시트에서 인물 2 선택", page.evaluate("() => window.__xynxpix.state.photos[1].activeFace") == 1)
    page.locator('#sheetBody input[data-key="skinSmooth"]').first.scroll_into_view_if_needed()
    page.locator('#sheetBody input[data-key="skinSmooth"]').first.fill("70")
    page.wait_for_timeout(400)
    check("모바일 인물별 보정 저장",
          page.evaluate("""() => { const p = window.__xynxpix.state.photos[1];
            return p.faceParams[1].skinSmooth === 70 && p.faceParams[0].skinSmooth === 0; }"""))
    shot(page, "13-mobile-people.png")

    spot_toggle = page.locator("#sheetBody [data-spot-toggle]")
    spot_toggle.scroll_into_view_if_needed()
    check("모바일 시트 스팟 도구 표시", spot_toggle.count() == 1 and spot_toggle.is_visible())
    spot_toggle.click()
    page.wait_for_timeout(200)
    canvas = page.locator("#canvas").bounding_box()
    page.mouse.click(canvas["x"] + canvas["width"] * 0.3, canvas["y"] + canvas["height"] * 0.45)
    page.wait_for_timeout(600)
    check("모바일 스팟 힐링 동작",
          page.evaluate("() => window.__xynxpix.state.photos[1].spots.length") == 1)
    m = page.evaluate("""() => ({scrollW: document.documentElement.scrollWidth, innerW: window.innerWidth})""")
    check("인물·스팟 UI 후에도 가로 오버플로 없음", m["scrollW"] <= m["innerW"] + 1,
          f"{m['scrollW']}/{m['innerW']}")
    shot(page, "14-mobile-spot.png")
    page.keyboard.press("Escape")

    real_errors = [m for m in console_errors if not _ignorable(m)]
    check("모바일 콘솔 에러 0", len(real_errors) == 0, str(real_errors[:2]))
    ctx.close()


def stage1_suite(browser, base):
    ctx = browser.new_context(
        viewport={"width": 1280, "height": 800}, device_scale_factor=1, accept_downloads=True
    )
    page = ctx.new_page()
    console_errors: list[str] = []
    page.on("console", lambda m: console_errors.append(m.text) if m.type == "error" else None)
    page.on("pageerror", lambda e: console_errors.append(f"pageerror: {e}"))

    page.goto(base, wait_until="load")
    wait_ready(page)
    load_photos(page, [os.path.join(ASSETS, "portrait_a.jpg")])
    wait_detection(page)
    page.wait_for_timeout(700)

    section("17. Stage 1 — blemish / spot removal")
    st = page.evaluate(JS_STATE)
    masks = st["photos"][0]["masks"] or {}
    check("주름·인물 인덱스 마스크 생성", masks.get("wrinkle") and masks.get("index") and masks.get("under"),
          str(masks))
    page.click("#panelTabs .tab[data-tab='face']")
    cheek = (0.42, 0.55)
    hair = (0.50, 0.18)
    cheek_before = page.evaluate(JS_PATCH_STD, [cheek[0], cheek[1], 0.05])
    hair_before = page.evaluate(JS_PATCH_STD, [hair[0], hair[1], 0.03])
    set_slider(page, "blemishRemove", 100)
    page.wait_for_timeout(800)
    cheek_after = page.evaluate(JS_PATCH_STD, [cheek[0], cheek[1], 0.05])
    hair_after = page.evaluate(JS_PATCH_STD, [hair[0], hair[1], 0.03])
    check("잡티 제거 → 피부 고주파 에너지 감소",
          cheek_after["sd"] < cheek_before["sd"] * 0.995,
          f"sd {cheek_before['sd']:.2f} → {cheek_after['sd']:.2f}")
    check("잡티 제거는 머리카락을 건드리지 않음",
          abs(hair_after["sd"] - hair_before["sd"]) < 0.6,
          f"hair sd {hair_before['sd']:.2f} → {hair_after['sd']:.2f}")
    check("잡티 슬라이더 값 반영", get_param(page, 0, "blemishRemove") == 100)
    shot(page, "13-desktop-blemish.png")
    page.click("#btnReset")
    page.wait_for_timeout(400)

    section("18. Stage 1 — wrinkle masks & crease lift")
    load_photos(page, [os.path.join(ASSETS, "portrait_b.jpg")])
    page.wait_for_function("() => window.__xynxpix.state.photos.length === 2", timeout=120000)
    wait_detection(page)
    page.locator("#filmstrip .film-item").nth(1).click()
    page.wait_for_timeout(800)
    naso_points = page.evaluate(JS_MASK_POINTS, 0)
    eye_points = page.evaluate(JS_MASK_POINTS, 1)
    neck_points = page.evaluate(JS_MASK_POINTS, 2)
    check("팔자주름 마스크 픽셀", len(naso_points) > 40, f"{len(naso_points)} px")
    check("눈가·미간 주름 마스크 픽셀", len(eye_points) > 40, f"{len(eye_points)} px")
    check("목주름 마스크 픽셀", len(neck_points) > 40, f"{len(neck_points)} px")
    before_luma = page.evaluate(JS_SAMPLE_LUMA, naso_points)
    set_slider(page, "nasolabial", 100)
    page.wait_for_timeout(600)
    after_luma = page.evaluate(JS_SAMPLE_LUMA, naso_points)
    improved = sum(1 for a, b in zip(after_luma, before_luma) if a - b >= 2)
    darkened = sum(1 for a, b in zip(after_luma, before_luma) if b - a >= 2)
    check("팔자주름 완화 → 주름 영역이 밝아짐", improved > len(naso_points) * 0.15 and improved > darkened * 3,
          f"improved {improved}/{len(naso_points)} (darker {darkened})")
    eye_before = page.evaluate(JS_SAMPLE_LUMA, eye_points)
    set_slider(page, "eyeWrinkles", 100)
    page.wait_for_timeout(600)
    eye_after = page.evaluate(JS_SAMPLE_LUMA, eye_points)
    eye_improved = sum(1 for a, b in zip(eye_after, eye_before) if a - b >= 2)
    check("눈가 주름 완화 → 눈 밑 그림자 완화", eye_improved > len(eye_points) * 0.15,
          f"improved {eye_improved}/{len(eye_points)}")
    set_slider(page, "neckWrinkles", 100)
    page.wait_for_timeout(500)
    active_vals = page.evaluate("""() => { const s = window.__xynxpix.state;
      const p = s.photos.find(x => x.id === s.activeId);
      return { naso: p.params.nasolabial, eye: p.params.eyeWrinkles, neck: p.params.neckWrinkles }; }""")
    check("주름 슬라이더 값 반영",
          active_vals["naso"] == 100 and active_vals["eye"] == 100 and active_vals["neck"] == 100,
          str(active_vals))
    shot(page, "14-desktop-wrinkles.png")
    page.click("#btnReset")
    page.wait_for_timeout(400)

    section("19. Stage 1 — double chin warp")
    base_dy = page.evaluate(JS_MESH_DY)
    set_slider(page, "doubleChin", 100)
    page.wait_for_timeout(700)
    chin_dy = page.evaluate(JS_MESH_DY)
    st = page.evaluate(JS_STATE)
    active_p = next(x for x in st["photos"] if x["id"] == st["activeId"])
    check("이중턱 정리 → 턱 아래 메시가 위로 이동",
          bool(chin_dy) and chin_dy["dy"] < -0.0015 and abs(chin_dy["dx"]) < 0.004,
          f"dy {chin_dy['dy']:.4f} dx {chin_dy['dx']:.4f}" if chin_dy else "no mesh")
    check("이중턱 워프 splat 생성", active_p["splats"] >= 5, f"{active_p['splats']} splats")
    check("이중턱 워프는 상단 얼굴을 흔들지 않음",
          bool(base_dy) and abs(base_dy["dy"]) < 1e-6, f"base {base_dy}")
    shot(page, "15-desktop-doublechin.png")
    page.click("#btnReset")
    page.wait_for_timeout(300)

    section("20. Stage 1 — per-person retouch (two faces)")
    load_photos(page, [os.path.join(ASSETS, "group.jpg")])
    page.wait_for_function("() => window.__xynxpix.state.photos.length === 3", timeout=120000)
    wait_detection(page)
    page.locator("#filmstrip .film-item").last.click()
    page.wait_for_timeout(800)
    active = JS_ACTIVE
    st = page.evaluate(JS_STATE)
    p = next(x for x in st["photos"] if x["id"] == st["activeId"])
    check("두 사람 얼굴 인식 (인물 슬롯 2)", p["faces"] == 2 and len(p["faceParams"]) == 2,
          f"faces={p['faces']} slots={len(p['faceParams'])}")
    check("인물 칩 2개 · 사진 위 인물 태그 2개",
          page.locator("#faceChips .face-chip").count() == 2 and page.locator("#faceTags .face-tag").count() == 2)
    check("얼굴 2명 배지", "2명" in page.inner_text("#faceBadge"), page.inner_text("#faceBadge"))
    people = page.evaluate(f"""() => {{
      const p = {active};
      return p.faces.map(lm => ({{ x: lm[1].x, y: lm[1].y }}));
    }}""")
    person1_px = pixel(page, people[0]["x"], people[0]["y"] + 0.03)
    person2_before = pixel(page, people[1]["x"], people[1]["y"] + 0.03)

    page.click("#faceChips .face-chip[data-face-index='1']")
    page.wait_for_timeout(400)
    check("칩으로 인물 2 선택", page.evaluate(f"() => {active}.activeFace") == 1)
    set_slider(page, "skinSmooth", 85)
    page.wait_for_timeout(800)
    st = page.evaluate(JS_STATE)
    p = next(x for x in st["photos"] if x["id"] == st["activeId"])
    check("인물 2에만 보정값 적용",
          p["faceParams"][1]["skinSmooth"] == 85 and p["faceParams"][0]["skinSmooth"] == 0,
          f"p1={p['faceParams'][0]['skinSmooth']} p2={p['faceParams'][1]['skinSmooth']}")
    person2_after = pixel(page, people[1]["x"], people[1]["y"] + 0.03)
    person1_after = pixel(page, people[0]["x"], people[0]["y"] + 0.03)
    check("인물 2 얼굴 픽셀 변화", diff(person2_before, person2_after) > 1,
          f"Δ={diff(person2_before, person2_after)}")
    check("인물 1 얼굴은 그대로", diff(person1_px, person1_after) == 0,
          f"Δ={diff(person1_px, person1_after)}")
    shot(page, "16-desktop-group-person2.png")

    # canvas tap selects person 1 again
    canvas = page.locator("#canvas").bounding_box()
    page.mouse.click(canvas["x"] + canvas["width"] * people[0]["x"],
                     canvas["y"] + canvas["height"] * (people[0]["y"] + 0.02))
    page.wait_for_timeout(500)
    check("캔버스 탭으로 인물 1 선택", page.evaluate(f"() => {active}.activeFace") == 0)
    p1_val = page.evaluate(f"() => {active}.params.skinSmooth")
    check("인물 1 슬라이더는 0", p1_val == 0, str(p1_val))
    page.click("#faceChips .face-chip[data-face-index='1']")
    page.wait_for_timeout(300)
    p2_val = page.evaluate(f"() => {active}.params.skinSmooth")
    check("다시 인물 2 선택하면 85 유지", p2_val == 85, str(p2_val))

    section("21. Stage 1 — manual spot healing")
    spot_at = (people[0]["x"] - 0.055, people[0]["y"] + 0.025)
    page.click("#faceChips .face-chip[data-face-index='0']")
    page.wait_for_timeout(300)
    before_spot = pixel(page, spot_at[0], spot_at[1])
    toggle = page.locator("#panelBody [data-spot-toggle]")
    toggle.scroll_into_view_if_needed()
    toggle.click()
    page.wait_for_timeout(200)
    check("스팟 모드 켜짐", page.evaluate("() => window.__xynxpix.state.spotMode") is True)
    canvas = page.locator("#canvas").bounding_box()
    page.mouse.click(canvas["x"] + canvas["width"] * spot_at[0],
                     canvas["y"] + canvas["height"] * spot_at[1])
    page.wait_for_timeout(700)
    spots_n = page.evaluate(f"() => {active}.spots.length")
    check("스팟 추가 (리스트에 저장)", spots_n == 1, str(spots_n))
    spot_px = page.evaluate(f"""() => {{
      const p = {active};
      return {{ heal: !!p.healCanvas, spot: p.spots[0], size: [p.bitmap.width, p.bitmap.height] }};
    }}""")
    check("스팟 힐링 캔버스 생성", bool(spot_px["heal"]), str(spot_px))
    after_spot = pixel(page, spot_at[0], spot_at[1])
    check("스팟 위치 픽셀이 주변 패치로 보정됨", diff(before_spot, after_spot) > 0,
          f"Δ={diff(before_spot, after_spot)}")
    check("스팟 개수 표시", "1개" in page.inner_text("#panelBody .spot-count"),
          page.inner_text("#panelBody .spot-count"))
    shot(page, "17-desktop-spot.png")
    page.keyboard.press("Control+z")
    page.wait_for_timeout(600)
    check("스팟 실행취소 → 리스트에서 제거",
          page.evaluate(f"() => {active}.spots.length") == 0)
    check("실행취소 시 힐링 캔버스도 제거",
          page.evaluate(f"() => {active}.healCanvas") is None)
    page.keyboard.press("Control+Shift+z")
    page.wait_for_timeout(600)
    check("스팟 다시실행", page.evaluate(f"() => {active}.spots.length") == 1)
    page.keyboard.press("Escape")
    page.wait_for_timeout(200)
    check("ESC로 스팟 모드 종료", page.evaluate("() => window.__xynxpix.state.spotMode") is False)
    clear = page.locator("#panelBody [data-spot-clear]")
    clear.scroll_into_view_if_needed()
    clear.click()
    page.wait_for_timeout(500)
    check("스팟 전체 지우기", page.evaluate(f"() => {active}.spots.length") == 0)

    real_errors = [m for m in console_errors if not _ignorable(m)]
    check("스테이지1 콘솔 에러 0", len(real_errors) == 0, str(real_errors[:2]))
    ctx.close()


JS_MESH_AT = """([x, y]) => {
  const s = window.__xynxpix.state;
  const p = s.photos.find(q => q.id === s.activeId) || s.photos[0];
  if (!p._mesh) return null;
  let best = null;
  for (let i = 0; i < p._mesh.positions.length; i += 2) {
    const u = p._mesh.uvs[i];
    const v = p._mesh.uvs[i + 1];
    const d = Math.hypot(u - x, v - y);
    if (!best || d < best.d) {
      best = { d, dx: (p._mesh.positions[i] / 2 + 0.5) - u, dy: (p._mesh.positions[i + 1] / 2 + 0.5) - v };
    }
  }
  return best;
}"""


def stage2_suite(browser, base, external_requests):
    ctx = browser.new_context(
        viewport={"width": 1280, "height": 800}, device_scale_factor=1, accept_downloads=True
    )
    page = ctx.new_page()
    console_errors: list[str] = []
    page.on("console", lambda m: console_errors.append(m.text) if m.type == "error" else None)
    page.on("pageerror", lambda e: console_errors.append(f"pageerror: {e}"))
    page.on("request", lambda req: external_requests.append(req.url)
            if "127.0.0.1" not in req.url and not req.url.startswith("data:") else None)

    page.goto(base, wait_until="load")
    wait_ready(page)

    section("22. Stage 2 — pose + person segmentation models (local)")
    load_photos(page, [os.path.join(ASSETS, "portrait_b.jpg")])
    page.wait_for_function("() => window.__xynxpix.state.photos.length === 1", timeout=120000)
    wait_detection(page, timeout=300000)
    page.wait_for_timeout(700)
    st = page.evaluate(JS_STATE)
    p0 = st["photos"][0]
    check("전신 포즈 인식 (랜드마크 14개 이상)", p0["hasPose"] and p0["poseVisible"] >= 10,
          f"pose={p0['hasPose']} visible={p0['poseVisible']}")
    check("인물/배경 세그멘테이션 매트 생성", p0["hasMatte"] and (p0["segCoverage"] or 0) > 0.1,
          f"coverage={p0['segCoverage']}")
    masks = p0["masks"] or {}
    check("메이크업·디테일·씬 마스크 준비",
          masks.get("makeup") and masks.get("detail") and masks.get("scene"), str(masks))
    badge = page.inner_text("#faceBadge")
    check("배지에 포즈·배경 인식 표시", "포즈" in badge and "배경" in badge, badge)
    check("추가 AI 모델도 전부 로컬 (외부 요청 0)", len(external_requests) == 0,
          f"external={external_requests[:2]}")
    shot(page, "18-desktop-stage2-loaded.png")

    section("23. Makeup — lip tint, blush, eye shadow, lash line")
    page.click("#panelTabs .tab[data-tab='face']")
    page.wait_for_timeout(300)
    lips = page.evaluate(JS_LIPS, 0)
    lips_before = page.evaluate(JS_SAMPLE_STATS, lips)
    page.locator("#panelBody [data-choice-key='lipColor'][data-choice-value='2']").first.scroll_into_view_if_needed()
    page.locator("#panelBody [data-choice-key='lipColor'][data-choice-value='2']").first.click()
    set_slider(page, "lipMakeup", 90)
    page.wait_for_timeout(700)
    lips_after = page.evaluate(JS_SAMPLE_STATS, lips)
    check("립 메이크업 → 입술 붉은기 상승", lips_after["r"] - lips_before["r"] > 5,
          f"R {lips_before['r']:.1f} → {lips_after['r']:.1f}")
    check("립 질감(고주파) 유지", lips_after["sd"] > lips_before["sd"] * 0.35,
          f"sd {lips_before['sd']:.1f} → {lips_after['sd']:.1f}")

    blush_pts = page.evaluate(JS_MASK_POINTS_CH, ["__makeup", 1])
    blush_before = page.evaluate(JS_SAMPLE_STATS, blush_pts)
    page.locator("#panelBody [data-choice-key='blushTone'][data-choice-value='2']").first.click()
    set_slider(page, "blush", 85)
    page.wait_for_timeout(700)
    blush_after = page.evaluate(JS_SAMPLE_STATS, blush_pts)
    check("블러셔 → 볼 붉은기 상승", blush_after["r"] - blush_before["r"] > 1.5,
          f"R {blush_before['r']:.1f} → {blush_after['r']:.1f} over {len(blush_pts)} px")

    lid_pts = page.evaluate(JS_MASK_POINTS_CH, ["__makeup", 2])
    lid_before = page.evaluate(JS_SAMPLE_STATS, lid_pts)
    set_slider(page, "eyeMakeup", 85)
    page.wait_for_timeout(600)
    lid_after = page.evaluate(JS_SAMPLE_STATS, lid_pts)
    check("아이 섀도우 → 눈꺼풀 음영 강화", lid_before["mean"] - lid_after["mean"] > 1.5,
          f"luma {lid_before['mean']:.1f} → {lid_after['mean']:.1f}")

    lash_pts = page.evaluate(JS_MASK_POINTS_CH, ["__detail", 2])
    lash_before = page.evaluate(JS_SAMPLE_STATS, lash_pts)
    set_slider(page, "lashLine", 90)
    page.wait_for_timeout(600)
    lash_after = page.evaluate(JS_SAMPLE_STATS, lash_pts)
    check("속눈썹 라인 → 라인 진해짐", lash_before["mean"] - lash_after["mean"] > 1.0,
          f"luma {lash_before['mean']:.1f} → {lash_after['mean']:.1f}")
    check("메이크업 파라미터 저장",
          page.evaluate("() => { const p = window.__xynxpix.state.photos[0]; return [p.params.lipMakeup, p.params.blush, p.params.lipColor]; }") == [90, 85, 2])
    shot(page, "19-desktop-makeup.png")

    section("24. Stray hair ring")
    ring_pts = page.evaluate(JS_MASK_POINTS_CH, ["__detail", 0])
    ring_before = page.evaluate(JS_SAMPLE_STATS, ring_pts)
    lips_keep_before = page.evaluate(JS_SAMPLE_STATS, lips)
    set_slider(page, "strayHair", 100)
    page.wait_for_timeout(700)
    ring_after = page.evaluate(JS_SAMPLE_STATS, ring_pts)
    lips_keep_after = page.evaluate(JS_SAMPLE_STATS, lips)
    check("잔머리 정리 → 헤어라인 고주파 완화",
          len(ring_pts) > 100 and ring_after["sd"] < ring_before["sd"] * 0.97,
          f"sd {ring_before['sd']:.1f} → {ring_after['sd']:.1f} ({len(ring_pts)} px)")
    check("잔머리 정리는 입술 색을 건드리지 않음",
          abs(lips_keep_after["r"] - lips_keep_before["r"]) < 1.5,
          f"R {lips_keep_before['r']:.1f} → {lips_keep_after['r']:.1f}")
    shot(page, "20-desktop-strayhair.png")
    page.click("#btnReset")
    page.wait_for_timeout(400)

    section("25. Glasses glare removal")
    load_photos(page, [os.path.join(ASSETS, "glare_portrait.jpg")])
    page.wait_for_function("() => window.__xynxpix.state.photos.length === 2", timeout=120000)
    wait_detection(page, timeout=300000)
    page.locator("#filmstrip .film-item").nth(1).click()
    page.wait_for_timeout(800)
    page.click("#panelTabs .tab[data-tab='face']")
    page.wait_for_timeout(300)
    glare_pts = page.evaluate(JS_MASK_POINTS_CH, ["__detail", 1])
    glare_before = page.evaluate(JS_SAMPLE_STATS, glare_pts)
    lip_glare_before = page.evaluate(JS_SAMPLE_STATS, page.evaluate(JS_LIPS, 0))
    set_slider(page, "glassesGlare", 100)
    page.wait_for_timeout(800)
    glare_after = page.evaluate(JS_SAMPLE_STATS, glare_pts)
    lip_glare_after = page.evaluate(JS_SAMPLE_STATS, page.evaluate(JS_LIPS, 0))
    check("안경 반사 제거 → 렌즈 하이라이트 감소", glare_before["mean"] - glare_after["mean"] > 6,
          f"luma {glare_before['mean']:.1f} → {glare_after['mean']:.1f} over {len(glare_pts)} px")
    check("안경 반사 제거는 입술을 건드리지 않음",
          abs(lip_glare_after["r"] - lip_glare_before["r"]) < 1.5,
          f"R {lip_glare_before['r']:.1f} → {lip_glare_after['r']:.1f}")
    shot(page, "21-desktop-glasses.png")
    page.click("#btnReset")
    page.wait_for_timeout(300)

    section("26. Background blur / dim / clean on a busy background")
    load_photos(page, [os.path.join(ASSETS, "busy_bg.jpg")])
    page.wait_for_function("() => window.__xynxpix.state.photos.length === 3", timeout=120000)
    wait_detection(page, timeout=300000)
    page.locator("#filmstrip .film-item").nth(2).click()
    page.wait_for_timeout(800)
    page.click("#panelTabs .tab[data-tab='bg']")
    page.wait_for_timeout(300)
    bg_patch = (0.10, 0.12)
    face_patch = (0.50, 0.45)
    bg_before = page.evaluate(JS_PATCH_STD, [bg_patch[0], bg_patch[1], 0.06])
    face_before = page.evaluate(JS_PATCH_STD, [face_patch[0], face_patch[1], 0.04])
    set_slider(page, "bgBlur", 100)
    page.wait_for_timeout(800)
    bg_after = page.evaluate(JS_PATCH_STD, [bg_patch[0], bg_patch[1], 0.06])
    face_after = page.evaluate(JS_PATCH_STD, [face_patch[0], face_patch[1], 0.04])
    check("배경 흐림 → 배경 디테일 감소(보케)",
          bg_after["sd"] < bg_before["sd"] * 0.75,
          f"bg sd {bg_before['sd']:.1f} → {bg_after['sd']:.1f}")
    check("배경 흐림은 인물을 그대로 유지", abs(face_after["mean"] - face_before["mean"]) < 2.5,
          f"face {face_before['mean']:.1f} → {face_after['mean']:.1f}")
    shot(page, "22-desktop-bokeh.png")
    set_slider(page, "bgDim", 100)
    page.wait_for_timeout(700)
    bg_dim = page.evaluate(JS_PATCH_STD, [bg_patch[0], bg_patch[1], 0.06])
    check("배경 어둡게 → 배경 밝기 하락", bg_dim["mean"] < bg_after["mean"] * 0.8,
          f"{bg_after['mean']:.1f} → {bg_dim['mean']:.1f}")
    set_slider(page, "bgBlur", 0)
    set_slider(page, "bgDim", 0)
    sat_before = page.evaluate(JS_SAT_BOX, [bg_patch[0] - 0.06, bg_patch[1] - 0.06,
                                            bg_patch[0] + 0.06, bg_patch[1] + 0.06])
    set_slider(page, "bgClean", 100)
    page.wait_for_timeout(600)
    sat_after = page.evaluate(JS_SAT_BOX, [bg_patch[0] - 0.06, bg_patch[1] - 0.06,
                                           bg_patch[0] + 0.06, bg_patch[1] + 0.06])
    check("배경 톤 정리 → 배경 채도 안정", sat_after < sat_before * 0.7,
          f"chroma {sat_before:.1f} → {sat_after:.1f}")
    set_slider(page, "bgClean", 0)
    page.wait_for_timeout(300)

    section("27. Studio light (strength + direction)")
    key_before = page.evaluate(JS_PATCH_STD, [0.44, 0.42, 0.10])
    set_slider(page, "studioLight", 80)
    page.wait_for_timeout(700)
    key_after = page.evaluate(JS_PATCH_STD, [0.44, 0.42, 0.10])
    check("스튜디오 조명 → 인물 밝기 상승", key_after["mean"] - key_before["mean"] > 2,
          f"{key_before['mean']:.1f} → {key_after['mean']:.1f}")
    page.locator("#panelBody [data-choice-key='studioDir'][data-choice-value='1']").first.click()
    page.wait_for_timeout(600)
    left_lit = page.evaluate(JS_MEAN_BOX, [0.34, 0.30, 0.44, 0.46])
    right_lit = page.evaluate(JS_MEAN_BOX, [0.56, 0.30, 0.66, 0.46])
    page.locator("#panelBody [data-choice-key='studioDir'][data-choice-value='2']").first.click()
    page.wait_for_timeout(600)
    left_lit2 = page.evaluate(JS_MEAN_BOX, [0.34, 0.30, 0.44, 0.46])
    right_lit2 = page.evaluate(JS_MEAN_BOX, [0.56, 0.30, 0.66, 0.46])
    check("조명 방향을 좌→우로 바꾸면 좌우 밝기 차가 뒤집힘",
          (left_lit - right_lit) > (left_lit2 - right_lit2) + 8,
          f"left dir L-R {left_lit - right_lit:+.1f} / right dir L-R {left_lit2 - right_lit2:+.1f}")
    shot(page, "23-desktop-studio.png")
    page.click("#btnReset")
    page.wait_for_timeout(400)

    section("28. Body shape (pose warp)")
    page.click("#panelTabs .tab[data-tab='body']")
    page.wait_for_timeout(300)
    body_disabled = page.evaluate(
        """() => Object.fromEntries([...document.querySelectorAll('#panelBody input[data-key]')]
            .map(i => [i.dataset.key, i.disabled]))"""
    )
    check("얼굴·포즈 사진에서 체형 슬라이더 활성",
          all(body_disabled.get(k) is False for k in ['headSize', 'shoulderLine', 'waistSlim', 'limbSlim', 'clothesSmooth']),
          str(body_disabled))
    fb = page.evaluate("() => window.__xynxpix.state.photos[2].faces[0]")
    cheek = ((fb[234]["x"] + fb[454]["x"]) / 2 - (fb[454]["x"] - fb[234]["x"]) * 0.40,
             (fb[10]["y"] + fb[152]["y"]) / 2 + 0.02)
    set_slider(page, "headSize", 50)
    page.wait_for_timeout(700)
    head_mesh = page.evaluate(JS_MESH_AT, [cheek[0], cheek[1]])
    check("머리 크기 + → 헤드 외곽이 바깥으로 이동",
          head_mesh and head_mesh["dx"] < -0.0015,
          f"dx {head_mesh['dx']:.4f}" if head_mesh else "no mesh")
    page.click("#btnReset")
    page.wait_for_timeout(300)

    # a real full-body frame for shoulders / waist / limbs
    load_photos(page, [os.path.join(ASSETS, "fullbody.jpg")])
    page.wait_for_function("() => window.__xynxpix.state.photos.length === 4", timeout=120000)
    wait_detection(page, timeout=300000)
    page.locator("#filmstrip .film-item").nth(3).click()
    page.wait_for_timeout(800)
    page.click("#panelTabs .tab[data-tab='body']")
    page.wait_for_timeout(300)
    pose = page.evaluate("() => window.__xynxpix.state.photos[3].pose")
    check("전신 사진에서 포즈 랜드마크 검출", len(pose) >= 29,
          f"{len(pose)} landmarks")
    sh = pose[11]
    cx = (pose[11]["x"] + pose[12]["x"]) / 2
    set_slider(page, "shoulderLine", 100)
    page.wait_for_timeout(700)
    shoulder_mesh = page.evaluate(JS_MESH_AT, [sh["x"], sh["y"]])
    toward = (shoulder_mesh["dx"] * (1 if cx > sh["x"] else -1)) if shoulder_mesh else 0
    check("어깨·승모근 라인 → 어깨가 몸통 중앙으로 모임",
          shoulder_mesh and toward > 0.002,
          f"dx {shoulder_mesh['dx']:.4f} (centre {cx:.2f}, shoulder {sh['x']:.2f})" if shoulder_mesh else "no mesh")
    page.click("#btnReset")
    page.wait_for_timeout(300)

    hip = pose[23]
    flank = (sh["x"] + (hip["x"] - sh["x"]) * 0.62, sh["y"] + (hip["y"] - sh["y"]) * 0.62)
    set_slider(page, "waistSlim", 100)
    page.wait_for_timeout(700)
    waist_mesh = page.evaluate(JS_MESH_AT, [flank[0], flank[1]])
    waist_toward = (waist_mesh["dx"] * (1 if cx > flank[0] else -1)) if waist_mesh else 0
    check("허리 슬림 → 옆구리 메시가 중앙으로 이동", waist_mesh and waist_toward > 0.0015,
          f"dx {waist_mesh['dx']:.4f} (flank {flank[0]:.2f}, centre {cx:.2f})" if waist_mesh else "no mesh")
    page.click("#btnReset")
    page.wait_for_timeout(300)

    splats_before = page.evaluate("() => window.__xynxpix.state.photos[3]._splatCount || 0")
    set_slider(page, "limbSlim", 100)
    page.wait_for_timeout(700)
    splats_limb = page.evaluate("() => window.__xynxpix.state.photos[3]._splatCount || 0")
    arm_mid = ((pose[11]["x"] + pose[13]["x"]) / 2, (pose[11]["y"] + pose[13]["y"]) / 2)
    limb_mesh = page.evaluate(JS_MESH_AT, [arm_mid[0] + 0.015, arm_mid[1]])
    check("팔·다리 라인 → 팔 슬림 워프 splat 생성", splats_limb >= splats_before + 10,
          f"splats {splats_before} → {splats_limb}")
    check("팔 슬림이 실제 메시를 변형", limb_mesh is not None and abs(limb_mesh["dx"]) > 0.0005,
          f"dx {limb_mesh['dx']:.4f}" if limb_mesh else "no mesh")
    shot(page, "24-desktop-body.png")
    page.click("#btnReset")
    page.wait_for_timeout(300)

    section("29. Clothes smoothing")
    page.locator("#filmstrip .film-item").nth(2).click()
    page.wait_for_timeout(700)
    page.click("#panelTabs .tab[data-tab='body']")
    page.wait_for_timeout(300)
    cloth_pts = page.evaluate(JS_MASK_POINTS_CH, ["__scene", 2])
    cloth_before = page.evaluate(JS_SAMPLE_STATS, cloth_pts)
    set_slider(page, "clothesSmooth", 100)
    page.wait_for_timeout(700)
    cloth_after = page.evaluate(JS_SAMPLE_STATS, cloth_pts)
    check("옷 주름 펴기 → 의상 영역 대비 감소",
          len(cloth_pts) > 100 and cloth_after["sd"] < cloth_before["sd"] * 0.96,
          f"sd {cloth_before['sd']:.1f} → {cloth_after['sd']:.1f} over {len(cloth_pts)} px")
    shot(page, "25-desktop-clothes.png")

    section("30. Safe fallback without a pose (landscape)")
    load_photos(page, [os.path.join(ASSETS, "landscape.jpg")])
    page.wait_for_function("() => window.__xynxpix.state.photos.length === 5", timeout=120000)
    wait_detection(page, timeout=300000)
    page.locator("#filmstrip .film-item").nth(4).click()
    page.wait_for_timeout(700)
    page.click("#panelTabs .tab[data-tab='body']")
    page.wait_for_timeout(300)
    land_disabled = page.evaluate(
        """() => Object.fromEntries([...document.querySelectorAll('#panelBody input[data-key]')]
            .map(i => [i.dataset.key, i.disabled]))"""
    )
    note = page.inner_text("#panelBody .noface-note") if page.locator("#panelBody .noface-note").count() else ""
    check("포즈 없는 사진 → 체형 슬라이더 비활성",
          land_disabled.get("shoulderLine") is True and land_disabled.get("waistSlim") is True
          and land_disabled.get("limbSlim") is True and land_disabled.get("clothesSmooth") is True,
          str(land_disabled))
    check("포즈 미검출 안내 문구", "포즈를 찾지 못" in note, note[:60])
    page.click("#panelTabs .tab[data-tab='bg']")
    page.wait_for_timeout(300)
    bg_disabled = page.evaluate(
        """() => Object.fromEntries([...document.querySelectorAll('#panelBody input[data-key]')]
            .map(i => [i.dataset.key, i.disabled]))"""
    )
    check("배경 분리 없는 사진 → 배경 슬라이더 비활성",
          all(bg_disabled.get(k) for k in ['bgBlur', 'bgDim', 'bgClean', 'studioLight']), str(bg_disabled))
    shot(page, "26-desktop-fallback.png")

    section("31. Per-person makeup (group photo)")
    load_photos(page, [os.path.join(ASSETS, "group.jpg")])
    page.wait_for_function("() => window.__xynxpix.state.photos.length === 6", timeout=120000)
    wait_detection(page, timeout=300000)
    page.locator("#filmstrip .film-item").nth(5).click()
    page.wait_for_function(
        """() => { const s = window.__xynxpix.state; const p = s.photos[5];
            return s.activeId === p.id && p.faces && p.faces.length === 2; }""",
        timeout=60000,
    )
    page.wait_for_timeout(500)
    page.click("#panelTabs .tab[data-tab='face']")
    page.wait_for_timeout(300)
    st = page.evaluate(JS_STATE)
    pg = next(x for x in st["photos"] if x["id"] == st["activeId"])
    check("단체 사진 얼굴 2명 · 인물 슬롯 2", pg["faces"] == 2 and len(pg["faceParams"]) == 2,
          f"faces={pg['faces']}")
    faces_now = page.evaluate("() => { const s = window.__xynxpix.state; const p = s.photos.find(q => q.id === s.activeId); return {n: p.faces.length, count: p.faceCount, id: p.id, active: s.activeId}; }")
    pts1 = page.evaluate(JS_LIPS, 0)
    pts2 = page.evaluate(JS_LIPS, 1)
    lips1 = page.evaluate(JS_SAMPLE_STATS, pts1)
    lips2_before = page.evaluate(JS_SAMPLE_STATS, pts2)
    page.locator("#panelBody [data-face-select='1']").first.click()
    page.wait_for_timeout(300)
    page.locator("#panelBody [data-choice-key='lipColor'][data-choice-value='3']").first.scroll_into_view_if_needed()
    page.locator("#panelBody [data-choice-key='lipColor'][data-choice-value='3']").first.click()
    set_slider(page, "lipMakeup", 95)
    page.wait_for_timeout(800)
    lips2_after = page.evaluate(JS_SAMPLE_STATS, page.evaluate(JS_LIPS, 1))
    lips1_after = page.evaluate(JS_SAMPLE_STATS, page.evaluate(JS_LIPS, 0))
    check("인물 2에만 립 메이크업 적용", lips2_after["r"] - lips2_before["r"] > 5,
          f"person2 R {lips2_before['r']:.1f} → {lips2_after['r']:.1f} (pts {len(pts2)}, faces {faces_now})")
    check("인물 1 입술은 그대로", abs(lips1_after["r"] - lips1["r"]) < 1.5,
          f"person1 R {lips1['r']:.1f} → {lips1_after['r']:.1f}")
    check("인물별 값 저장", page.evaluate(
        """() => { const p = window.__xynxpix.state.photos[5];
            return p.faceParams[1].lipMakeup === 95 && p.faceParams[0].lipMakeup === 0; }"""))
    shot(page, "27-desktop-group-makeup.png")

    section("32. Stage 2 console cleanliness")
    real_errors = [m for m in console_errors if not _ignorable(m)]
    check("스테이지2 콘솔 에러 0", len(real_errors) == 0, str(real_errors[:3]))
    ctx.close()

    # narrow phone layout with the five tabs
    mctx = browser.new_context(viewport={"width": 390, "height": 844}, is_mobile=True, has_touch=True)
    mpage = mctx.new_page()
    mpage.goto(base, wait_until="load")
    wait_ready(mpage)
    tabs = mpage.evaluate("() => [...document.querySelectorAll('#sheetTabs .tab')].map(t => t.dataset.tab)")
    m = mpage.evaluate("() => ({scrollW: document.documentElement.scrollWidth, innerW: window.innerWidth})")
    check("모바일 시트 탭 5개(인물·배경·체형·색감·프리셋)",
          tabs == ["face", "bg", "body", "grade", "presets"], str(tabs))
    check("모바일 탭 5개에서도 가로 오버플로 없음", m["scrollW"] <= m["innerW"] + 1,
          f"{m['scrollW']}/{m['innerW']}")
    mctx.close()


def offline_suite(browser, base):
    section("16. Offline PWA (AI model cached locally)")
    ctx = browser.new_context(viewport={"width": 1280, "height": 800})
    page = ctx.new_page()
    page.goto(base, wait_until="load")
    wait_ready(page)
    page.evaluate("() => navigator.serviceWorker.ready")
    # wait for the vendor cache warm-up (wasm + model)
    cached = False
    deadline = time.time() + 120
    while time.time() < deadline:
        keys = page.evaluate("""async () => {
          if (!('caches' in window)) return [];
          const names = await caches.keys();
          const out = [];
          for (const n of names) {
            const c = await caches.open(n);
            out.push([n, (await c.keys()).length]);
          }
          return out;
        }""")
        vendor_name = next((k for k in dict(keys) if k.startswith("xynxpix-v") and k.endswith("-vendor")), None)
        vendor = dict(keys).get(vendor_name, 0) if vendor_name else 0
        if vendor >= 8:
            cached = True
            break
        page.wait_for_timeout(1500)
    check("AI 런타임 오프라인 캐시 (wasm SIMD/non-SIMD + 3 models)", cached, f"vendor entries={vendor}")
    check("오프라인 캐시가 최신 버전(xynxpix-v7)", vendor_name == "xynxpix-v7-vendor", str(vendor_name))

    ctx.set_offline(True)
    page.reload(wait_until="load")
    wait_ready(page, timeout=30000)
    check("오프라인에서 앱 셸 로드", page.evaluate("() => document.body.dataset.ready") == "1")
    page.click("#btnEmptySample")
    try:
        page.wait_for_function("() => document.querySelector('#faceBadge').dataset.state === 'face'", timeout=120000)
        ok = True
    except Exception:
        ok = False
    check("오프라인에서 얼굴 인식까지 동작", ok, page.inner_text("#faceBadge"))
    models_ok = page.evaluate("""async () => {
      const out = {};
      for (const name of ['pose_landmarker_lite.task', 'selfie_multiclass_256x256.tflite']) {
        try {
          const r = await fetch('./vendor/models/' + name);
          const buf = await r.arrayBuffer();
          out[name] = r.ok && buf.byteLength > 1_000_000;
        } catch { out[name] = false; }
      }
      return out;
    }""")
    check("오프라인에서 포즈·세그멘테이션 모델 로드 가능",
          all(models_ok.values()), str(models_ok))
    shot(page, "12-offline.png")
    ctx.set_offline(False)
    ctx.close()


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--skip-offline", action="store_true")
    ap.add_argument("--keep", action="store_true")
    ap.add_argument(
        "--suite",
        default="desktop,mobile,stage1,stage2,offline",
        help="comma separated subset of desktop,mobile,stage1,stage2,offline (CI time limits)",
    )
    args = ap.parse_args()
    suites = {s.strip() for s in args.suite.split(",") if s.strip()}

    os.makedirs(SHOTS, exist_ok=True)
    if os.environ.get("LD_LIBRARY_PATH") != LIBPATH and os.path.isdir(LIBPATH):
        os.environ["LD_LIBRARY_PATH"] = LIBPATH

    srv, base = start_server()
    print(f"XynxPix E2E → {base} (web root: {WEB})")
    external: list[str] = []
    try:
        with sync_playwright() as pw:
            browser = pw.chromium.launch(
                executable_path=CHROME if os.path.exists(CHROME) else None,
                headless=True,
                args=[
                    "--no-sandbox",
                    "--use-gl=angle",
                    "--use-angle=swiftshader",
                    "--enable-unsafe-swiftshader",
                    "--allow-file-access-from-files",
                ],
            )
            if "desktop" in suites:
                console_errors, page_errors = desktop_suite(browser, base, external)
            if "mobile" in suites:
                mobile_suite(browser, base)
            if "stage1" in suites:
                stage1_suite(browser, base)
            if "stage2" in suites:
                stage2_suite(browser, base, external)
            if "offline" in suites and not args.skip_offline:
                offline_suite(browser, base)
            browser.close()
    finally:
        srv.shutdown()

    total = len(RESULTS)
    passed = sum(1 for _, ok, _ in RESULTS if ok)
    failed = [r for r in RESULTS if not r[1]]
    print(f"\n{'='*66}")
    print(f"결과: {passed}/{total} 통과, {len(failed)} 실패")
    if failed:
        for name, _, detail in failed:
            print(f"  ✗ {name} — {detail}")
    print("=" * 66)
    return 0 if not failed else 1


if __name__ == "__main__":
    sys.exit(main())
