/**
 * Dedicated Full-Screen AI Lab Workspace (`AI 배경 혼합`) for web & hybrid.
 * 1:1 mirror of Sources/XynxPixPro/AILabView.swift — zero credits, zero promos.
 */
import {
  AILAB_CATEGORIES, AILAB_SCENES, defaultSubjectTransform,
  EditableCutoutMask, renderSceneBackdrop, compositeAILab,
} from '../core/ailab_compositor.js';

const PRESET_STORE_KEY = 'xynxpix_ailab_presets_v1';

/** Scene and preset names come from file names and localStorage: never trust them as HTML. */
function escapeHtml(value) {
  return String(value ?? '').replace(/[&<>"']/g, (ch) => ({
    '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;',
  })[ch]);
}

/** The app stores the segmentation result as photo.seg (older code read photo.segmentation). */
function segOf(photo) {
  return photo?.seg || photo?.segmentation || null;
}

function sourceOf(photo) {
  return photo?.sourceCanvas || photo?.bitmap || null;
}

export class AILabWorkspace {
  constructor({ onApply, onToast }) {
    this.onApply = onApply;
    this.onToast = onToast || (() => {});
    this.photo = null;
    this.mask = null;
    this.transform = defaultSubjectTransform();
    this.cutoutMode = '피사체만';
    this.selectedSceneId = null;
    this.rightTab = 0; // 0 = AI 배경 혼합, 1 = 프리셋
    this.bgSourceTab = 0; // 0 = 추천, 1 = 커스텀
    this.category = '전체';
    this.harmonize = 45;
    this.edgeFeather = 35;
    this.shadow = 28;
    this.brushOn = false;
    this.brushErase = false;
    this.brushRadius = 0.045;
    this.customScenes = [];
    this.presets = this._loadPresets();
    this._thumbCache = new Map();
    this._el = null;
    this._canvas = null;
    this._buildDOM();
  }

  _loadPresets() {
    try {
      const raw = localStorage.getItem(PRESET_STORE_KEY);
      const arr = raw ? JSON.parse(raw) : [];
      return Array.isArray(arr) ? arr : [];
    } catch { return []; }
  }

  _savePresets() {
    try { localStorage.setItem(PRESET_STORE_KEY, JSON.stringify(this.presets)); } catch { /* ignore */ }
  }

  _allScenes() {
    return [...AILAB_SCENES, ...this.customScenes];
  }

  _selectedScene() {
    return this._allScenes().find((s) => s.id === this.selectedSceneId) || null;
  }

  _sceneThumbURL(scene) {
    if (this._thumbCache.has(scene.id)) return this._thumbCache.get(scene.id);
    const c = renderSceneBackdrop(scene, 140, 170);
    const url = c.toDataURL('image/jpeg', 0.82);
    this._thumbCache.set(scene.id, url);
    return url;
  }

  open(photo) {
    if (!photo || !sourceOf(photo)) {
      this.onToast('먼저 사진을 열어 주세요.');
      return;
    }
    if (photo.detecting) {
      this.onToast('인물·배경 분석이 끝난 뒤에 다시 열어 주세요.');
      return;
    }
    this.photo = photo;
    this.transform = defaultSubjectTransform();
    this.cutoutMode = '피사체만';
    this.selectedSceneId = null;
    this.brushOn = false;
    this.mask = new EditableCutoutMask(segOf(photo), this.cutoutMode, 256);
    this._el.hidden = false;
    this._syncToolbar();
    this._renderRightPanel();
    this._renderCanvas();
  }

  close() {
    this._el.hidden = true;
    this.brushOn = false;
  }

  _buildDOM() {
    const el = document.createElement('div');
    el.className = 'ailab-overlay';
    el.id = 'aiLabOverlay';
    el.hidden = true;
    el.innerHTML = `
      <header class="ailab-header">
        <div class="ailab-header-spacer"></div>
        <strong>AI Lab</strong>
        <button class="btn btn-ghost btn-sm" id="ailabReset" type="button">초기화</button>
      </header>
      <div class="ailab-body">
        <section class="ailab-stage">
          <div class="ailab-canvas-wrap" id="ailabCanvasWrap">
            <canvas id="ailabCanvas" class="ailab-canvas"></canvas>
            <div class="ailab-box" id="ailabBox">
              <span class="ailab-h tl" data-handle="tl"></span>
              <span class="ailab-h tr" data-handle="tr"></span>
              <span class="ailab-h bl" data-handle="bl"></span>
              <span class="ailab-h br" data-handle="br"></span>
            </div>
          </div>
          <div class="ailab-brush-bar" id="ailabBrushBar" hidden>
            <button type="button" class="chip active" id="ailabBrushAdd">피사체 복원 (+)</button>
            <button type="button" class="chip" id="ailabBrushErase">영역 지우기 (-)</button>
            <label class="ailab-brush-size">크기 <input type="range" id="ailabBrushSize" min="15" max="120" value="45" /></label>
            <button type="button" class="btn btn-ghost btn-sm" id="ailabMaskReset">마스크 초기화</button>
            <button type="button" class="btn btn-primary btn-sm" id="ailabBrushDone">완료</button>
          </div>
          <div class="ailab-floatbar">
            <select id="ailabCutoutMode" class="ailab-select" aria-label="컷아웃 모드">
              <option value="피사체만">피사체만</option>
              <option value="피사체 + 전경">피사체 + 전경</option>
              <option value="원본 유지">원본 유지</option>
            </select>
            <button type="button" class="icon-btn" id="ailabFlipH" title="수평 뒤집기">⇄</button>
            <button type="button" class="icon-btn" id="ailabFlipV" title="수직 뒤집기">⇅</button>
            <button type="button" class="chip" id="ailabMaskBtn">마스크 편집하기</button>
            <button type="button" class="chip" id="ailabQuickBtn">빠른 선택</button>
          </div>
        </section>

        <aside class="ailab-panel">
          <div class="ailab-panel-inner" id="ailabPanelInner"></div>
          <div class="ailab-sliders" id="ailabSliders" hidden>
            <div class="ailab-sl-head">
              <span>로컬 조명 · 경계 혼합</span>
              <button type="button" class="link-btn" id="ailabClearBg">배경 해제</button>
            </div>
            <label>조명·색감 조화 <input type="range" id="ailabHarm" min="0" max="100" value="45" /><b id="ailabHarmVal">45</b></label>
            <label>경계 부드럽게 <input type="range" id="ailabFeather" min="0" max="100" value="35" /><b id="ailabFeatherVal">35</b></label>
            <label>배경 그림자 <input type="range" id="ailabShadow" min="0" max="100" value="28" /><b id="ailabShadowVal">28</b></label>
          </div>
          <div class="ailab-actions">
            <button type="button" class="btn btn-ghost ailab-btn-exit" id="ailabExit">종료</button>
            <button type="button" class="btn ailab-btn-apply" id="ailabApply">✦ 적용</button>
          </div>
        </aside>

        <nav class="ailab-rail">
          <button type="button" class="ailab-rail-btn active" id="ailabTabBg" title="AI 배경 혼합">▦</button>
          <button type="button" class="ailab-rail-btn" id="ailabTabPreset" title="프리셋">▣</button>
        </nav>
      </div>
      <input type="file" id="ailabBgFile" accept="image/*" hidden />
    `;
    document.body.appendChild(el);
    this._el = el;
    this._canvas = el.querySelector('#ailabCanvas');
    this._bindEvents();
  }

  _bindEvents() {
    const q = (id) => this._el.querySelector(`#${id}`);
    q('ailabExit').addEventListener('click', () => this.close());
    q('ailabReset').addEventListener('click', () => {
      this.transform = defaultSubjectTransform();
      this.mask?.reset();
      this._renderCanvas();
    });
    q('ailabCutoutMode').addEventListener('change', (e) => {
      this.cutoutMode = e.target.value;
      this.mask = new EditableCutoutMask(segOf(this.photo), this.cutoutMode, 256);
      this._renderCanvas();
    });
    q('ailabFlipH').addEventListener('click', () => { this.transform.flipH = !this.transform.flipH; this._renderCanvas(); });
    q('ailabFlipV').addEventListener('click', () => { this.transform.flipV = !this.transform.flipV; this._renderCanvas(); });
    q('ailabMaskBtn').addEventListener('click', () => { this.brushOn = !this.brushOn; this._syncToolbar(); });
    q('ailabBrushDone').addEventListener('click', () => { this.brushOn = false; this._syncToolbar(); });
    q('ailabBrushAdd').addEventListener('click', () => { this.brushErase = false; this._syncToolbar(); });
    q('ailabBrushErase').addEventListener('click', () => { this.brushErase = true; this._syncToolbar(); });
    q('ailabBrushSize').addEventListener('input', (e) => { this.brushRadius = Number(e.target.value) / 1000; });
    q('ailabMaskReset').addEventListener('click', () => { this.mask?.reset(); this._renderCanvas(); });
    q('ailabQuickBtn').addEventListener('click', () => {
      this.mask?.quickRefine();
      this._renderCanvas();
      this.onToast('AI Lab 빠른 선택으로 경계를 정밀 정리했습니다.');
    });
    q('ailabClearBg').addEventListener('click', () => {
      this.selectedSceneId = null;
      this._renderRightPanel();
      this._renderCanvas();
    });

    const bindSl = (id, valId, prop) => {
      q(id).addEventListener('input', (e) => {
        this[prop] = Number(e.target.value);
        q(valId).textContent = String(this[prop]);
        this._renderCanvas();
      });
    };
    bindSl('ailabHarm', 'ailabHarmVal', 'harmonize');
    bindSl('ailabFeather', 'ailabFeatherVal', 'edgeFeather');
    bindSl('ailabShadow', 'ailabShadowVal', 'shadow');

    q('ailabTabBg').addEventListener('click', () => { this.rightTab = 0; this._renderRightPanel(); });
    q('ailabTabPreset').addEventListener('click', () => { this.rightTab = 1; this._renderRightPanel(); });

    q('ailabBgFile').addEventListener('change', async (e) => {
      const file = e.target.files?.[0];
      e.target.value = '';
      if (!file) return;
      const img = await createImageBitmap(file);
      const id = `custom_${Date.now().toString(36)}`;
      const scene = {
        id,
        name: file.name.replace(/\.[^.]+$/, ''),
        categories: ['전체'],
        customImg: img,
        ambient: [0.55, 0.55, 0.58],
        lightDir: 0,
        warmth: 0,
      };
      this.customScenes.unshift(scene);
      this.rightTab = 0;
      this.bgSourceTab = 1;
      this.selectedSceneId = id;
      this._renderRightPanel();
      this._renderCanvas();
    });

    q('ailabApply').addEventListener('click', () => {
      if (!this.photo || !this.mask) return;
      const src = sourceOf(this.photo);
      const baked = compositeAILab(src, this.mask, this.transform, this._selectedScene(), {
        harmonizeStrength: this.harmonize,
        edgeFeather: this.edgeFeather,
        shadowStrength: this.shadow,
        outputMaxDim: Math.max(src.width, src.height),
      });
      const label = this._selectedScene()?.name || '컷아웃';
      this.close();
      this.onApply?.(baked, label);
    });

    // Interactive canvas drag (move subject / scale corners / paint mask brush)
    let mode = null;
    let startPt = null;
    let startTransform = null;
    const wrap = q('ailabCanvasWrap');
    const paintAt = (clientX, clientY) => {
      const rect = this._canvas.getBoundingClientRect();
      const u = (clientX - rect.left) / Math.max(1, rect.width);
      const v = (clientY - rect.top) / Math.max(1, rect.height);
      const invScale = 1 / Math.max(0.25, this.transform.scale);
      let su = (u - 0.5 - this.transform.offsetX) * invScale + 0.5;
      let sv = (v - 0.5 - this.transform.offsetY) * invScale + 0.5;
      if (this.transform.flipH) su = 1 - su;
      if (this.transform.flipV) sv = 1 - sv;
      if (su >= 0 && su <= 1 && sv >= 0 && sv <= 1) {
        this.mask.paint(su, sv, this.brushRadius * invScale, 0.5, this.brushErase);
        this._renderCanvas();
      }
    };

    wrap.addEventListener('pointerdown', (e) => {
      if (!this.photo) return;
      const handle = e.target.closest?.('[data-handle]')?.dataset?.handle;
      if (this.brushOn) {
        mode = 'brush';
        paintAt(e.clientX, e.clientY);
      } else if (handle) {
        mode = handle;
        startPt = { x: e.clientX, y: e.clientY };
        startTransform = { ...this.transform };
      } else {
        mode = 'move';
        startPt = { x: e.clientX, y: e.clientY };
        startTransform = { ...this.transform };
      }
      wrap.setPointerCapture?.(e.pointerId);
    });

    wrap.addEventListener('pointermove', (e) => {
      if (!mode) return;
      const rect = this._canvas.getBoundingClientRect();
      if (mode === 'brush') {
        paintAt(e.clientX, e.clientY);
      } else if (mode === 'move') {
        const dx = (e.clientX - startPt.x) / Math.max(1, rect.width);
        const dy = (e.clientY - startPt.y) / Math.max(1, rect.height);
        this.transform.offsetX = Math.max(-0.6, Math.min(0.6, startTransform.offsetX + dx));
        this.transform.offsetY = Math.max(-0.6, Math.min(0.6, startTransform.offsetY + dy));
        this._renderCanvas();
      } else {
        const sx = (mode === 'tl' || mode === 'bl') ? -1 : 1;
        const sy = (mode === 'tl' || mode === 'tr') ? -1 : 1;
        const d = ((e.clientX - startPt.x) * sx + (e.clientY - startPt.y) * sy) / Math.max(120, Math.min(rect.width, rect.height));
        this.transform.scale = Math.max(0.35, Math.min(1.85, startTransform.scale + d * 1.15));
        this._renderCanvas();
      }
    });

    const endDrag = () => { mode = null; };
    wrap.addEventListener('pointerup', endDrag);
    wrap.addEventListener('pointercancel', endDrag);
  }

  _syncToolbar() {
    const q = (id) => this._el.querySelector(`#${id}`);
    q('ailabCutoutMode').value = this.cutoutMode;
    q('ailabMaskBtn').classList.toggle('active', this.brushOn);
    q('ailabBrushBar').hidden = !this.brushOn;
    q('ailabBox').hidden = this.brushOn;
    q('ailabBrushAdd').classList.toggle('active', !this.brushErase);
    q('ailabBrushErase').classList.toggle('active', this.brushErase);
  }

  _renderCanvas() {
    if (!this.photo || !this.mask) return;
    const out = compositeAILab(sourceOf(this.photo), this.mask, this.transform, this._selectedScene(), {
      harmonizeStrength: this.harmonize,
      edgeFeather: this.edgeFeather,
      shadowStrength: this.shadow,
      outputMaxDim: 720,
    });
    this._canvas.width = out.width;
    this._canvas.height = out.height;
    this._canvas.getContext('2d').drawImage(out, 0, 0);
    this._el.querySelector('#ailabSliders').hidden = !this._selectedScene();
    this._syncBoxOverlay();
  }

  _syncBoxOverlay() {
    const boxEl = this._el.querySelector('#ailabBox');
    if (this.brushOn || !this.mask) { boxEl.hidden = true; return; }
    boxEl.hidden = false;
    const rect = this._canvas.getBoundingClientRect();
    const wrapRect = this._el.querySelector('#ailabCanvasWrap').getBoundingClientRect();
    if (rect.width < 10) return;
    const b = this.mask.subjectBounds();
    const t = this.transform;
    const mapX = (u) => ((t.flipH ? 1 - u : u) - 0.5) * t.scale + 0.5 + t.offsetX;
    const mapY = (v) => ((t.flipV ? 1 - v : v) - 0.5) * t.scale + 0.5 + t.offsetY;
    const x0 = Math.min(mapX(b.x), mapX(b.x + b.w));
    const x1 = Math.max(mapX(b.x), mapX(b.x + b.w));
    const y0 = Math.min(mapY(b.y), mapY(b.y + b.h));
    const y1 = Math.max(mapY(b.y), mapY(b.y + b.h));
    boxEl.style.left = `${(rect.left - wrapRect.left) + x0 * rect.width}px`;
    boxEl.style.top = `${(rect.top - wrapRect.top) + y0 * rect.height}px`;
    boxEl.style.width = `${Math.max(30, (x1 - x0) * rect.width)}px`;
    boxEl.style.height = `${Math.max(30, (y1 - y0) * rect.height)}px`;
  }

  _renderRightPanel() {
    const inner = this._el.querySelector('#ailabPanelInner');
    this._el.querySelector('#ailabTabBg').classList.toggle('active', this.rightTab === 0);
    this._el.querySelector('#ailabTabPreset').classList.toggle('active', this.rightTab === 1);
    inner.innerHTML = '';

    if (this.rightTab === 0) {
      const scenes = this.bgSourceTab === 1
        ? this.customScenes
        : (this.category === '전체' ? AILAB_SCENES : AILAB_SCENES.filter((s) => s.categories.includes(this.category)));

      inner.innerHTML = `
        <div class="ailab-panel-head">
          <strong>AI 배경 혼합</strong>
          <button type="button" class="icon-btn sm" id="ailabAddBg" title="내 배경 이미지 추가">+</button>
        </div>
        <div class="ailab-seg">
          <button type="button" class="${this.bgSourceTab === 0 ? 'active' : ''}" data-src="0">추천</button>
          <button type="button" class="${this.bgSourceTab === 1 ? 'active' : ''}" data-src="1">커스텀 (${this.customScenes.length})</button>
        </div>
        ${this.bgSourceTab === 0 ? `<div class="ailab-cats">${AILAB_CATEGORIES.map((c) => `<button type="button" class="${this.category === c ? 'active' : ''}" data-cat="${c}">${c}</button>`).join('')}</div>` : ''}
        <div class="ailab-grid" id="ailabSceneGrid"></div>
      `;
      inner.querySelector('#ailabAddBg').addEventListener('click', () => this._el.querySelector('#ailabBgFile').click());
      inner.querySelectorAll('[data-src]').forEach((b) => b.addEventListener('click', () => {
        this.bgSourceTab = Number(b.dataset.src);
        this._renderRightPanel();
      }));
      inner.querySelectorAll('[data-cat]').forEach((b) => b.addEventListener('click', () => {
        this.category = b.dataset.cat;
        this._renderRightPanel();
      }));

      const grid = inner.querySelector('#ailabSceneGrid');
      if (this.bgSourceTab === 1 && !scenes.length) {
        grid.innerHTML = '<p class="ailab-empty-note">상단 + 버튼을 눌러 내 배경 이미지를 추가하세요.</p>';
      } else {
        for (const s of scenes) {
          const card = document.createElement('button');
          card.type = 'button';
          card.className = `ailab-scene-card${this.selectedSceneId === s.id ? ' active' : ''}`;
          card.innerHTML = `<img src="${this._sceneThumbURL(s)}" alt="${escapeHtml(s.name)}" /><span>${escapeHtml(s.name)}</span>`;
          card.addEventListener('click', () => {
            this.selectedSceneId = (this.selectedSceneId === s.id) ? null : s.id;
            this._renderRightPanel();
            this._renderCanvas();
          });
          grid.appendChild(card);
        }
      }
    } else {
      inner.innerHTML = `
        <div class="ailab-panel-head"><strong>프리셋</strong></div>
        <button type="button" class="ailab-save-preset" id="ailabSavePreset" ${this.selectedSceneId ? '' : 'disabled'}>
          <strong>+ 프리셋으로 저장</strong>
          <span>현재 장면을 프리셋으로 저장</span>
        </button>
        <div class="ailab-grid" id="ailabPresetGrid"></div>
      `;
      inner.querySelector('#ailabSavePreset').addEventListener('click', () => {
        const sc = this._selectedScene();
        if (!sc) return;
        this.presets.unshift({
          id: `p_${Date.now().toString(36)}`,
          name: `${sc.name} 프리셋`,
          sceneId: sc.id,
          cutoutMode: this.cutoutMode,
          transform: { ...this.transform },
          harmonize: this.harmonize,
          edgeFeather: this.edgeFeather,
          shadow: this.shadow,
        });
        this._savePresets();
        this._renderRightPanel();
        this.onToast('AI Lab 장면 프리셋을 저장했습니다.');
      });
      const grid = inner.querySelector('#ailabPresetGrid');
      if (!this.presets.length) {
        grid.innerHTML = '<p class="ailab-empty-note">아직 프리셋이 없습니다. 배경을 적용한 후 상단 버튼으로 저장하세요.</p>';
      } else {
        for (const p of this.presets) {
          const sc = this._allScenes().find((s) => s.id === p.sceneId);
          const card = document.createElement('button');
          card.type = 'button';
          card.className = 'ailab-scene-card';
          card.innerHTML = `${sc ? `<img src="${this._sceneThumbURL(sc)}" alt="${escapeHtml(p.name)}" />` : ''}<span>${escapeHtml(p.name)}</span>`;
          card.addEventListener('click', () => {
            this.selectedSceneId = p.sceneId;
            this.cutoutMode = p.cutoutMode || '피사체만';
            this.transform = { ...defaultSubjectTransform(), ...(p.transform || {}) };
            this.harmonize = p.harmonize ?? 45;
            this.edgeFeather = p.edgeFeather ?? 35;
            this.shadow = p.shadow ?? 28;
            this._syncToolbar();
            this._renderCanvas();
          });
          grid.appendChild(card);
        }
      }
    }
  }
}
