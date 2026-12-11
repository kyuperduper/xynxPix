/**
 * Right panel / mobile sheet controls: tab bar, collapsible slider groups,
 * colour-swatch choices and the preset grid.
 * One instance per mount point (desktop panel + mobile sheet) kept in sync.
 */
import {
  SLIDER_GROUPS, PARAM_META, DEFAULT_PARAMS, ALL_SLIDERS, PANEL_TABS,
} from '../core/adjustments.js';
import { PRESETS, presetsFor } from '../core/presets.js';
import { faceChangedCount } from '../core/face_state.js';
import { LIP_COLORS, BLUSH_TONES } from '../core/palette.js';

function fmt(key, value) {
  const meta = PARAM_META[key];
  if (meta.kind === 'choice') {
    return meta.choices.find((c) => c.value === Math.round(value))?.label || String(value);
  }
  const sign = meta.min < 0 && value > 0 ? '+' : '';
  return `${sign}${Math.round(value)}`;
}

/** Swatch colour for a choice key (makeup rows show actual colours). */
function choiceColor(key, value) {
  if (key === 'lipColor') return LIP_COLORS[value]?.hex || '#888';
  if (key === 'blushTone') return BLUSH_TONES[value]?.hex || '#888';
  return null;
}

const NEED_NOTE = {
  face: '얼굴을 찾지 못해 이 보정은 꺼져 있습니다.',
  pose: '포즈를 찾지 못해 이 보정은 꺼져 있습니다.',
  matte: '배경 분리를 찾지 못해 이 보정은 꺼져 있습니다.',
};

export class Controls {
  constructor({ tabsEl, bodyEl, actions, compact = false }) {
    this.tabsEl = tabsEl;
    this.bodyEl = bodyEl;
    this.actions = actions;
    this.compact = compact;
    this.tab = 'face';
    this.photo = null;
    this.warpEnabled = false;
    this.caps = { face: false, pose: false, matte: false };
    this.collapsed = new Set();
    this.selectedHslBand = 0;
    this.presetCategory = '전체';
    this._tabButtons = new Map();
    this._rows = new Map();
    this._buildTabs();
    this.bodyEl.addEventListener('click', (e) => {
      const toggle = e.target.closest('[data-group-toggle]');
      if (toggle) {
        const id = toggle.dataset.groupToggle;
        if (this.collapsed.has(id)) this.collapsed.delete(id); else this.collapsed.add(id);
        const section = toggle.closest('.group');
        section?.classList.toggle('collapsed', this.collapsed.has(id));
        toggle.setAttribute('aria-expanded', String(!this.collapsed.has(id)));
        return;
      }
      const reset = e.target.closest('[data-reset-group]');
      if (reset) {
        this.actions.onResetGroup?.(reset.dataset.resetGroup);
        return;
      }
      const spotToggle = e.target.closest('[data-spot-toggle]');
      if (spotToggle) {
        this.actions.onSpotToggle?.();
        return;
      }
      const spotClear = e.target.closest('[data-spot-clear]');
      if (spotClear) {
        this.actions.onSpotClear?.();
        return;
      }
      const faceBtn = e.target.closest('[data-face-select]');
      if (faceBtn) {
        this.actions.onSelectFace?.(Number(faceBtn.dataset.faceSelect));
        return;
      }
      const choiceBtn = e.target.closest('[data-choice-key]');
      if (choiceBtn) {
        this.actions.onChoice?.(choiceBtn.dataset.choiceKey, Number(choiceBtn.dataset.choiceValue));
        return;
      }
      const preset = e.target.closest('[data-preset]');
      if (preset) { this.actions.onPreset?.(preset.dataset.preset); return; }
      const hslBtn = e.target.closest('[data-hsl-band]');
      if (hslBtn) {
        this.selectedHslBand = Number(hslBtn.dataset.hslBand);
        if (this.photo) this.render(this.photo, this.caps);
        return;
      }
      const pcat = e.target.closest('[data-preset-cat]');
      if (pcat) {
        this.presetCategory = pcat.dataset.presetCat;
        if (this.photo) this.render(this.photo, this.caps);
      }
    });
    this.bodyEl.addEventListener('input', (e) => {
      const spotSize = e.target.closest('input[data-spot-size]');
      if (spotSize) {
        this.actions.onSpotSize?.(Number(spotSize.value));
        const out = this.bodyEl.querySelector('[data-spot-size-out]');
        if (out) out.textContent = String(Math.round(Number(spotSize.value)));
        return;
      }
      const input = e.target.closest('input[type="range"][data-key]');
      if (!input) return;
      const key = input.dataset.key;
      const value = Number(input.value);
      this.actions.onSliderInput?.(key, value);
      this._paintRow(key, value);
    });
    this.bodyEl.addEventListener('change', (e) => {
      const input = e.target.closest('input[type="range"][data-key]');
      if (!input) return;
      this.actions.onSliderCommit?.(input.dataset.key, Number(input.value));
    });
    this.bodyEl.addEventListener('dblclick', (e) => {
      const input = e.target.closest('input[type="range"][data-key]');
      if (input) this.actions.onSliderReset?.(input.dataset.key);
    });
  }

  _buildTabs() {
    this.tabsEl.innerHTML = '';
    for (const t of PANEL_TABS) {
      const b = document.createElement('button');
      b.type = 'button';
      b.className = 'tab' + (t.id === this.tab ? ' active' : '');
      b.dataset.tab = t.id;
      b.innerHTML = `<span>${t.label}</span><span class="count" hidden></span>`;
      b.addEventListener('click', () => this.setTab(t.id));
      this.tabsEl.appendChild(b);
      this._tabButtons.set(t.id, b);
    }
  }

  setTab(id) {
    this.tab = id;
    for (const [key, btn] of this._tabButtons) btn.classList.toggle('active', key === id);
    this.render(this.photo);
  }

  setPhoto(photo, { warpEnabled = false, caps = null } = {}) {
    this.photo = photo;
    this.warpEnabled = warpEnabled;
    if (caps) this.caps = caps;
    else this.caps = { face: !!photo?.hasFace, pose: !!photo?.hasPose, matte: !!photo?.hasMatte };
    this.render(photo);
  }

  /** Update tab change-count badges. */
  updateCounts(params) {
    const counts = {};
    for (const t of PANEL_TABS) counts[t.id] = 0;
    for (const s of ALL_SLIDERS) {
      const v = params?.[s.key] ?? DEFAULT_PARAMS[s.key];
      if (v === DEFAULT_PARAMS[s.key]) continue;
      counts[s.tab] = (counts[s.tab] || 0) + 1;
    }
    for (const [id, btn] of this._tabButtons) {
      const badge = btn.querySelector('.count');
      const n = counts[id] || 0;
      badge.hidden = n === 0;
      badge.textContent = id === 'presets' ? '' : String(n);
    }
  }

  render(photo) {
    this.bodyEl.innerHTML = '';
    this._rows.clear();
    this._spot = null;
    this._presetGrid = null;
    if (!photo) {
      const p = document.createElement('p');
      p.className = 'note-plain';
      p.textContent = '사진을 불러오면 보정 항목이 나타납니다.';
      this.bodyEl.appendChild(p);
      return;
    }
    const caps = this.caps;
    if (this.tab === 'presets') {
      this._renderPresets(photo, !!photo.hasFace);
      return;
    }

    if (this.tab === 'face' && !caps.face) {
      const note = document.createElement('p');
      note.className = 'noface-note';
      note.textContent = '얼굴을 찾지 못한 사진입니다. 인물·메이크업 보정은 꺼지고 색감·톤 보정만 적용됩니다.';
      this.bodyEl.appendChild(note);
    }
    if (this.tab === 'bg' && !caps.matte) {
      const note = document.createElement('p');
      note.className = 'noface-note';
      note.textContent = '인물/배경 분리를 찾지 못했습니다. 인물이 잘 보이는 사진에서 배경·조명 보정을 사용할 수 있습니다.';
      this.bodyEl.appendChild(note);
    }
    if (this.tab === 'body' && !caps.pose) {
      const note = document.createElement('p');
      note.className = 'noface-note';
      note.textContent = '포즈를 찾지 못했습니다. 어깨·허리·팔·다리 보정은 꺼지고, 머리 크기는 얼굴 기준으로 적용됩니다.';
      this.bodyEl.appendChild(note);
    }
    if (this.tab === 'face' && photo.faceCount > 1) this._renderPeople(photo);

    const groups = SLIDER_GROUPS.filter((g) => g.tab === this.tab);
    for (const group of groups) {
      this.bodyEl.appendChild(this._makeGroup(group, photo, caps));
    }
    if (this.tab === 'face') this._renderSpotHealing(photo);
  }

  _makeGroup(group, photo, caps) {
    const section = document.createElement('section');
    section.className = 'group' + (this.collapsed.has(group.id) ? ' collapsed' : '');
    const head = document.createElement('div');
    head.className = 'group-head';
    const toggle = document.createElement('button');
    toggle.type = 'button';
    toggle.className = 'group-toggle';
    toggle.dataset.groupToggle = group.id;
    toggle.setAttribute('aria-expanded', String(!this.collapsed.has(group.id)));
    toggle.innerHTML = `<span class="chev" aria-hidden="true">▾</span><h3>${group.title}</h3>`;
    head.appendChild(toggle);
    const reset = document.createElement('button');
    reset.type = 'button';
    reset.className = 'reset-group';
    reset.dataset.resetGroup = group.id;
    reset.textContent = '초기화';
    head.appendChild(reset);
    section.appendChild(head);

    const body = document.createElement('div');
    body.className = 'group-body';
    if (group.hint) {
      const hint = document.createElement('p');
      hint.className = 'hint';
      hint.textContent = group.hint;
      body.appendChild(hint);
    }
    const disabledNeeds = new Set(['face', 'pose', 'matte'].filter((k) => !caps[k]));
    if (group.kind === 'hsl') {
      const colors = ['#e74c3c', '#e67e22', '#f1c40f', '#2ecc71', '#1abc9c', '#3498db', '#9b59b6', '#e84393'];
      const names = ['레드', '오렌지', '옐로우', '그린', '아쿠아', '블루', '퍼플', '마젠타'];
      const dots = document.createElement('div');
      dots.className = 'hsl-dots';
      colors.forEach((hex, idx) => {
        const b = document.createElement('button');
        b.type = 'button';
        b.className = 'hsl-dot' + (idx === this.selectedHslBand ? ' active' : '');
        b.dataset.hslBand = String(idx);
        b.style.background = hex;
        b.title = names[idx];
        dots.appendChild(b);
      });
      body.appendChild(dots);
      for (const slider of group.sliders.filter((s) => s.hslBand === this.selectedHslBand)) {
        body.appendChild(this._makeSlider(slider, photo, false));
      }
    } else {
      for (const slider of group.sliders) {
        const row = slider.kind === 'choice'
          ? this._makeChoice(slider, photo, disabledNeeds.has(slider.needs))
          : this._makeSlider(slider, photo, disabledNeeds.has(slider.needs));
        body.appendChild(row);
      }
    }
    section.appendChild(body);
    return section;
  }

  /** Person selector for group photos (kept in sync with the canvas chips). */
  _renderPeople(photo) {
    const wrap = document.createElement('div');
    wrap.className = 'people-row';
    const label = document.createElement('span');
    label.className = 'people-label';
    label.textContent = '인물';
    wrap.appendChild(label);
    for (let i = 0; i < photo.faceCount; i++) {
      const b = document.createElement('button');
      b.type = 'button';
      b.className = 'face-chip sm' + (i === photo.activeFace ? ' active' : '');
      b.dataset.faceSelect = String(i);
      b.setAttribute('aria-pressed', String(i === photo.activeFace));
      b.textContent = `인물 ${i + 1}`;
      if (faceChangedCount(photo.faceParams?.[i]) > 0) b.classList.add('edited');
      wrap.appendChild(b);
    }
    this.bodyEl.appendChild(wrap);
  }

  /** Manual spot healing controls (mode toggle, brush size, reset). */
  _renderSpotHealing(photo) {
    const section = document.createElement('section');
    section.className = 'group spot-group';
    const head = document.createElement('div');
    head.className = 'group-head';
    head.innerHTML = '<h3>수동 스팟 힐링</h3><span class="spot-count" data-spot-count>0개</span>';
    section.appendChild(head);
    const hint = document.createElement('p');
    hint.className = 'hint';
    hint.textContent = '지울 잡티나 점을 사진에서 탭하면 주변 피부 패치로 자연스럽게 지웁니다.';
    section.appendChild(hint);

    const toggle = document.createElement('button');
    toggle.type = 'button';
    toggle.className = 'spot-toggle';
    toggle.dataset.spotToggle = '';
    toggle.setAttribute('aria-pressed', 'false');
    toggle.textContent = '스팟 지우기 모드';
    section.appendChild(toggle);

    const row = document.createElement('div');
    row.className = 'slider-row spot-size-row';
    const top = document.createElement('div');
    top.className = 'slider-top';
    const label = document.createElement('label');
    label.textContent = '브러시 크기';
    label.htmlFor = `spot-size-${this.compact ? 'm' : 'd'}`;
    const out = document.createElement('output');
    out.dataset.spotSizeOut = '';
    top.append(label, out);
    const input = document.createElement('input');
    input.type = 'range';
    input.id = label.htmlFor;
    input.min = '4';
    input.max = '60';
    input.step = '1';
    input.dataset.spotSize = '';
    input.setAttribute('aria-label', '스팟 브러시 크기');
    row.append(top, input);
    section.appendChild(row);

    const clear = document.createElement('button');
    clear.type = 'button';
    clear.className = 'btn btn-ghost btn-sm spot-clear';
    clear.dataset.spotClear = '';
    clear.textContent = '스팟 전체 지우기';
    section.appendChild(clear);

    this.bodyEl.appendChild(section);
    this._spot = { section, toggle, count: head.querySelector('[data-spot-count]'), input, out, clear };
    this._applySpotState({ count: photo.spots?.length || 0 });
  }

  /** Push the app's spot state into the rendered controls. */
  setSpotState({ active = false, size = 0.014, count = 0, enabled = true } = {}) {
    this._applySpotState({ active, size, count, enabled });
  }

  _applySpotState({ active, size, count, enabled } = {}) {
    const s = this._spot;
    if (!s) return;
    if (active !== undefined) {
      s.toggle.classList.toggle('active', !!active);
      s.toggle.setAttribute('aria-pressed', String(!!active));
      s.toggle.textContent = active ? '스팟 지우기 종료 (ESC)' : '스팟 지우기 모드';
    }
    if (size !== undefined && document.activeElement !== s.input) {
      s.input.value = String(Math.round(size * 1000));
      s.out.textContent = String(Math.round(size * 1000));
    }
    if (count !== undefined) s.count.textContent = `${count}개`;
    if (count !== undefined) s.clear.disabled = count === 0;
    if (enabled !== undefined) s.toggle.disabled = !enabled;
  }

  _makeSlider(slider, photo, needsMissing) {
    const row = document.createElement('div');
    row.className = 'slider-row';
    row.dataset.row = slider.key;
    const top = document.createElement('div');
    top.className = 'slider-top';
    const label = document.createElement('label');
    label.textContent = slider.label;
    label.htmlFor = `s-${this.compact ? 'm' : 'd'}-${slider.key}`;
    const out = document.createElement('output');
    top.append(label, out);

    const input = document.createElement('input');
    input.type = 'range';
    input.id = label.htmlFor;
    input.min = String(slider.min);
    input.max = String(slider.max);
    input.step = '1';
    input.dataset.key = slider.key;
    input.setAttribute('aria-label', slider.label);
    input.disabled = needsMissing;

    row.append(top, input);
    this._rows.set(slider.key, { row, input, out, kind: 'range' });
    this._paintRow(slider.key, photo.params[slider.key] ?? DEFAULT_PARAMS[slider.key]);
    return row;
  }

  /** Colour / segmented choice row (lip colour, blush tone, light direction). */
  _makeChoice(slider, photo, needsMissing) {
    const row = document.createElement('div');
    row.className = 'slider-row choice-row';
    row.dataset.row = slider.key;
    const top = document.createElement('div');
    top.className = 'slider-top';
    const label = document.createElement('label');
    label.textContent = slider.label;
    const out = document.createElement('output');
    top.append(label, out);

    const wrap = document.createElement('div');
    wrap.className = 'choice-row-buttons';
    const buttons = new Map();
    for (const c of slider.choices || []) {
      const b = document.createElement('button');
      b.type = 'button';
      b.className = 'choice' + (choiceColor(slider.key, c.value) ? ' swatch' : '');
      b.dataset.choiceKey = slider.key;
      b.dataset.choiceValue = String(c.value);
      b.title = c.label;
      b.setAttribute('aria-label', `${slider.label} ${c.label}`);
      b.setAttribute('aria-pressed', 'false');
      b.disabled = needsMissing;
      if (choiceColor(slider.key, c.value)) b.style.setProperty('--sw', choiceColor(slider.key, c.value));
      else b.textContent = c.label;
      wrap.appendChild(b);
      buttons.set(c.value, b);
    }
    row.append(top, wrap);
    this._rows.set(slider.key, { row, out, buttons, kind: 'choice', meta: slider });
    this._paintRow(slider.key, photo.params[slider.key] ?? DEFAULT_PARAMS[slider.key]);
    return row;
  }

  _paintRow(key, value) {
    const entry = this._rows.get(key);
    if (!entry) return;
    const meta = PARAM_META[key];
    if (entry.kind === 'choice') {
      entry.out.textContent = fmt(key, value);
      const current = Math.round(value);
      for (const [v, b] of entry.buttons) {
        b.classList.toggle('active', v === current);
        b.setAttribute('aria-pressed', String(v === current));
      }
      entry.row.classList.toggle('changed', current !== DEFAULT_PARAMS[key]);
      return;
    }
    entry.input.value = String(value);
    entry.out.textContent = fmt(key, value);
    entry.row.classList.toggle('changed', value !== DEFAULT_PARAMS[key]);
    const zero = ((0 - meta.min) / (meta.max - meta.min)) * 100;
    const pct = ((value - meta.min) / (meta.max - meta.min)) * 100;
    const a = Math.min(zero, pct);
    const b = Math.max(zero, pct);
    const color = value < 0 ? '#6ea8fe' : 'var(--accent)';
    entry.input.style.setProperty('--grad',
      `linear-gradient(90deg, #2a3141 0 ${a}%, ${color} ${a}% ${b}%, #2a3141 ${b}% 100%)`);
  }

  /** Push external param changes (preset, undo, paste) into the controls. */
  syncValues(params) {
    if (!params) return;
    for (const [key, entry] of this._rows) {
      const value = params[key] ?? DEFAULT_PARAMS[key];
      if (entry.kind === 'choice') {
        this._paintRow(key, value);
      } else if (Number(entry.input.value) !== value) {
        this._paintRow(key, value);
      } else {
        entry.row.classList.toggle('changed', value !== DEFAULT_PARAMS[key]);
      }
    }
    this.updateCounts(params);
  }

  syncDisabled(caps) {
    const missing = new Set(['face', 'pose', 'matte'].filter((k) => !caps?.[k]));
    for (const [key, entry] of this._rows) {
      const needs = PARAM_META[key]?.needs;
      const disabled = needs ? missing.has(needs) : false;
      if (entry.kind === 'choice') {
        for (const b of entry.buttons.values()) b.disabled = disabled;
      } else {
        entry.input.disabled = disabled;
      }
      entry.row.classList.toggle('disabled-need', disabled && !!needs);
      entry.row.title = disabled && needs ? NEED_NOTE[needs] : '';
    }
  }

  _renderPresets(photo, hasFace) {
    const wrap = document.createElement('div');
    wrap.style.padding = '12px 14px 18px';
    const rawList = presetsFor(hasFace);
    if (hasFace) {
      const cats = ['전체', '스튜디오', '웨딩', '증명·프로필', '뷰티·화보', '패션·룩북', '야외·필름'];
      const catRow = document.createElement('div');
      catRow.className = 'preset-cats';
      for (const c of cats) {
        const b = document.createElement('button');
        b.type = 'button';
        b.className = 'preset-cat' + (this.presetCategory === c ? ' active' : '');
        b.dataset.presetCat = c;
        b.textContent = c;
        catRow.appendChild(b);
      }
      wrap.appendChild(catRow);
    }
    const list = (hasFace && this.presetCategory !== '전체')
      ? rawList.filter((p) => p.category === this.presetCategory || p.auto)
      : rawList;
    const grid = document.createElement('div');
    grid.className = 'preset-grid';
    for (const preset of list) {
      const card = document.createElement('button');
      card.type = 'button';
      card.className = 'preset';
      card.dataset.preset = preset.id;
      card.style.setProperty('--s1', preset.swatch[0]);
      card.style.setProperty('--s2', preset.swatch[1]);
      card.innerHTML = `
        <div class="preset-swatch"></div>
        ${preset.auto ? '<span class="tag-auto">AUTO</span>' : ''}
        <div class="preset-body">
          <strong>${preset.name}</strong>
          <span>${preset.desc}</span>
        </div>`;
      grid.appendChild(card);
    }
    wrap.appendChild(grid);

    const hint = document.createElement('p');
    hint.className = 'hint';
    hint.style.margin = '14px 2px 0';
    hint.style.fontSize = '10.5px';
    hint.style.color = 'var(--muted)';
    hint.textContent = hasFace
      ? '프리셋은 인물 보정 + 색감을 한 번에 적용합니다. 이후 슬라이더로 미세 조정하세요.'
      : '얼굴이 없는 사진에는 색감 프리셋만 표시됩니다.';
    wrap.appendChild(hint);
    this.bodyEl.appendChild(wrap);

    if (this.photo && this.photo.activePreset) {
      const card = grid.querySelector(`[data-preset="${this.photo.activePreset}"]`);
      if (card) card.classList.add('active');
    }
    this._presetGrid = grid;
  }

  markPreset(id) {
    if (!this._presetGrid) return;
    this._presetGrid.querySelectorAll('.preset').forEach((el) => {
      el.classList.toggle('active', el.dataset.preset === id);
    });
  }
}

export { PRESETS };
