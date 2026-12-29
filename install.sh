#!/bin/bash
# Rift Atlas Deck Controls (unofficial): one-file installer for Steam Deck.
#   Install or update:  bash install.sh
#   Remove:             bash install.sh --uninstall
# Needs no password and changes nothing outside your home folder.
set -euo pipefail

APP=org.chromium.Chromium
DIR="$HOME/.local/share/riftatlas-deck"
DESKTOP="$HOME/.local/share/applications/riftatlas-deck.desktop"
STEAM="$HOME/.local/share/Steam"
TEMPLATE="$STEAM/controller_base/templates/riftatlas_deck_controls.vdf"

if [ "$(id -u)" = 0 ]; then echo "Run this without sudo."; exit 1; fi

if [ "${1:-}" = "--uninstall" ]; then
  rm -f "$DESKTOP" "$TEMPLATE"
  rm -rf "$DIR"
  echo "Removed, including its saved Rift Atlas login."
  echo "Chromium was left installed. Delete the Rift Atlas entry from your Steam library by hand."
  exit 0
fi

command -v flatpak >/dev/null || { echo "flatpak was not found. This installer is for SteamOS."; exit 1; }

if ! flatpak info "$APP" >/dev/null 2>&1; then
  echo "Installing the Chromium browser (this is the slow part)..."
  flatpak remote-add --user --if-not-exists flathub https://dl.flathub.org/repo/flathub.flatpakrepo
  flatpak install --user -y flathub "$APP"
fi

echo "Installing the controls..."
mkdir -p "$DIR/extension" "$(dirname "$DESKTOP")"
cat > "$DIR/extension/manifest.json" <<'RIFTATLAS_EOF'
{
  "manifest_version": 3,
  "name": "Rift Atlas Deck Controls",
  "version": "0.4.0",
  "description": "D-pad card selection, play, move and Auto Pay for Rift Atlas on Steam Deck. Unofficial.",
  "content_scripts": [
    {
      "matches": ["https://play.riftatlas.com/*"],
      "js": ["content.js"],
      "css": ["overlay.css"],
      "run_at": "document_start"
    }
  ]
}
RIFTATLAS_EOF
cat > "$DIR/extension/content.js" <<'RIFTATLAS_EOF'
// Turns keys sent by Steam Input into card selection on the Rift Atlas board.
//   Arrow keys   move the highlight
//   Enter        tap: the game's own click (hand: unit to base, spell to chain; board: exhaust)
//                hold, on a hand / champion card: open the "play where?" menu
//   F + Enter    press that card's Auto Pay button
//   G            pick a destination for the card (battlefield or base): arrows choose,
//                Enter confirms, G or Escape cancels
//   A / W        only while that menu is open: send to the left / right battlefield directly
//   Escape       hide the highlight (also passed on to the game)
// One press never does more than one game action.
(() => {
  'use strict';
  const PAY_KEY = 'KeyF';
  const MOVE_KEY = 'KeyG';
  const MOVABLE = /^(hand|champion|base|battlefield\w+)$/;
  const HOLD_MS = 350;
  const PLAYABLE = /^(hand|champion)$/;
  const DESTINATION = /^(base|battlefield\w+)$/;
  const DIRS = { ArrowLeft: [-1, 0], ArrowRight: [1, 0], ArrowUp: [0, -1], ArrowDown: [0, 1] };
  const CARD = 'button[data-card-id][data-drop-zone]';
  const DIALOG = '[role="dialog"], [role="alertdialog"], dialog[open]';

  let selected = null; // { id, el, zone, owner, x, y, dialog }
  let payHeld = false;
  let moving = null;   // { zone } while choosing where the selected card goes
  let dropping = false;
  let pressing = null; // { id, timer } while A is down and may still become a hold
  let menu, menuTitle, menuTop, menuBase, menuHint, menuKey = '';
  let ring, preview, image, title, hint, message = '', messageTimer, raf = 0;
  const swallowed = new Set();

  const board = () => document.querySelector('[data-testid="game-ready"]');
  const typing = (e) => {
    const t = e.composedPath()[0];
    return t instanceof HTMLElement && (t.isContentEditable || t.matches('input, textarea, select'));
  };
  const visible = (el) => {
    const r = el.getBoundingClientRect();
    return r.width > 4 && r.height > 4 && r.right > 0 && r.bottom > 0 &&
      r.left < innerWidth && r.top < innerHeight &&
      el.checkVisibility({ visibilityProperty: true });
  };
  const ownerOf = (el) => el.dataset.visualOwner ||
    el.closest('[data-zone-owner]')?.dataset.zoneOwner || 'unknown';

  function describe(el, dialog) {
    const r = el.getBoundingClientRect();
    return {
      el, dialog,
      id: el.dataset.cardId || null,
      zone: dialog ? 'dialog' : el.dataset.dropZone,
      owner: dialog ? 'self' : ownerOf(el),
      x: r.left + r.width / 2, y: r.top + r.height / 2, h: r.height,
    };
  }

  function candidates() {
    // While a prompt is open, the D-pad moves between its buttons instead.
    const dialogs = [...document.querySelectorAll(DIALOG)].filter(visible).reverse();
    for (const d of dialogs) {
      const buttons = [...d.querySelectorAll('button:not(:disabled)')].filter(visible);
      if (buttons.length) return buttons.map((b) => describe(b, true));
    }
    const root = board();
    if (!root) return [];
    return [...root.querySelectorAll(CARD)].filter(visible).map((b) => describe(b, false));
  }

  // The game re-renders often, so find the card again by id rather than trusting the old element.
  // The zone must match too: a card just played to base must not stay selected, or a second
  // press of A would exhaust it.
  function current(list) {
    if (!selected) return null;
    return list.find((c) => c.el === selected.el && c.id === selected.id && c.zone === selected.zone) ||
      (selected.id && list.find((c) => c.id === selected.id && c.zone === selected.zone)) || null;
  }

  const nearest = (list, p) => list.reduce((best, c) => {
    const d = Math.hypot(c.x - p.x, c.y - p.y);
    return !best || d < best.d ? { c, d } : best;
  }, null)?.c || null;

  function firstChoice(list) {
    if (!list.length) return null;
    if (list[0].dialog) return list[0];
    const mine = list.filter((c) => c.owner === 'self');
    const hand = mine.filter((c) => c.zone === 'hand').sort((a, b) => a.x - b.x);
    return hand[Math.floor((hand.length - 1) / 2)] || mine[0] || list[0];
  }

  function step(list, from, [dx, dy]) {
    const others = list.filter((c) => c.el !== from.el);
    const ahead = (c) => (c.x - from.x) * dx + (c.y - from.y) * dy;
    const aside = (c) => Math.abs((c.x - from.x) * dy) + Math.abs((c.y - from.y) * dx);
    if (dx) {
      // Hands are fanned, so within a zone go strictly left to right.
      const same = others.filter((c) => c.zone === from.zone && c.owner === from.owner &&
        ahead(c) > 1 && aside(c) < from.h * 0.6).sort((a, b) => ahead(a) - ahead(b));
      if (same.length) return same[0];
    }
    const min = dy ? from.h * 0.4 : 4;
    const score = (c) => ahead(c) + aside(c) * (dy ? 0.6 : 2.5);
    return others.filter((c) => ahead(c) > min).sort((a, b) => score(a) - score(b))[0] || from;
  }

  function select(c) {
    selected = c;
    moving = null;
    cancelPress();
    message = '';
    if (c) c.el.focus({ preventScroll: true });
    draw();
  }

  function say(text) {
    message = text;
    clearTimeout(messageTimer);
    messageTimer = setTimeout(() => { message = ''; }, 1500);
  }

  function move(dir) {
    const list = candidates();
    const now = current(list);
    if (now) return select(step(list, now, dir));
    const sameKind = selected && list.length && list[0].dialog === selected.dialog;
    if (!sameKind) return select(firstChoice(list));
    const sameZone = list.filter((c) => c.zone === selected.zone && c.owner === selected.owner);
    select(nearest(sameZone.length ? sameZone : list, selected));
  }

  function activate(pay) {
    const list = candidates();
    const now = current(list);
    // Never act on something the player has not seen highlighted.
    if (!now) { moving = null; return move([0, 0]); }
    selected = now;
    if (now.dialog) return pay ? undefined : now.el.click();
    if (now.owner !== 'self') return say('Not your card');
    if (!pay) {
      if (now.el.disabled) return say('Not available right now');
      // Not draggable means a mulligan or similar, where a click has its own meaning.
      const ask = PLAYABLE.test(now.zone) && now.el.draggable && destinations().length;
      if (!ask) return now.el.click();
      // Tap or hold? Released early it plays; still down after HOLD_MS it asks where.
      pressing = { id: now.id, timer: setTimeout(() => {
        const same = pressing && current(candidates())?.id === pressing.id;
        pressing = null;
        if (same) openMenu('battlefield');
      }, HOLD_MS) };
      return;
    }
    const button = payButton(now.el);
    if (!button) return say('No Auto Pay on this card');
    if (button.disabled) return say('Auto Pay not available right now');
    button.click();
    say('Auto Pay pressed');
  }

  // Matched by icon as well as label, so it also works in the other site languages.
  function payButton(cardEl) {
    const box = cardEl.closest('[data-touch-card-surface]') || cardEl.parentElement;
    return box?.querySelector('button[aria-label^="Auto pay"]') ||
      box?.querySelector('button svg.lucide-coins')?.closest('button') || null;
  }

  const frame = () => new Promise((done) => requestAnimationFrame(done));

  function destinations() {
    return [...board().querySelectorAll('[data-drop-zone-root][data-zone-owner="self"]')]
      .filter((el) => DESTINATION.test(el.dataset.dropZoneRoot) &&
        el.dataset.dropZoneRoot !== selected.zone && visible(el))
      .map((el) => {
        const r = el.getBoundingClientRect();
        return { el, zone: el.dataset.dropZoneRoot, owner: 'self',
          x: r.left + r.width / 2, y: r.top + r.height / 2, h: r.height };
      });
  }

  function startMove() {
    const now = current(candidates());
    if (!now) return move([0, 0]);
    if (now.dialog) return;
    selected = now;
    if (moving) { moving = null; return; }
    if (now.owner !== 'self') return say('Not your card');
    if (!MOVABLE.test(now.zone)) return say('This card cannot be moved');
    if (now.el.disabled || !now.el.draggable) return say('Not available right now');
    // From a battlefield, base is the usual destination; from anywhere else, a battlefield is.
    openMenu(now.zone.startsWith('battlefield') ? 'base' : 'battlefield');
  }

  function cancelPress() {
    if (pressing) clearTimeout(pressing.timer);
    pressing = null;
  }

  function endPress() {
    if (!pressing) return;
    const { id } = pressing;
    cancelPress();
    const now = current(candidates());
    if (now?.id === id && !now.el.disabled) now.el.click();
  }

  function openMenu(prefer) {
    const list = destinations().sort((a, b) => a.x - b.x);
    const first = list.find((d) => d.zone.startsWith(prefer)) || list[0];
    if (!first) return say('Nowhere to move it');
    message = '';
    moving = { zone: first.zone };
  }

  // Sends the card straight to the leftmost (0) or rightmost (-1) battlefield.
  function sendTo(index) {
    const target = destinations().filter((d) => d.zone !== 'base').sort((a, b) => a.x - b.x).at(index);
    if (!target) return;
    moving = { zone: target.zone };
    drop();
  }

  function aim([dx, dy]) {
    const list = destinations();
    const from = list.find((d) => d.zone === moving.zone);
    if (!from) { moving = null; return; }
    const ahead = (d) => (d.x - from.x) * dx + (d.y - from.y) * dy;
    const next = list.filter((d) => d !== from && ahead(d) > 20).sort((a, b) => ahead(a) - ahead(b));
    // Base sits below both battlefields, so left and right only switch between battlefields.
    const pick = dx ? next.find((d) => d.zone !== 'base' && from.zone !== 'base') : next[0];
    if (pick) moving = { zone: pick.zone };
  }

  function drag(type, target, data, x, y) {
    const e = new DragEvent(type, { bubbles: true, cancelable: true, composed: true,
      clientX: x, clientY: y, dataTransfer: data });
    target.dispatchEvent(e);
    return e;
  }

  // Replays one normal drag from the card to the chosen zone; the game applies its own rules.
  async function drop() {
    const now = current(candidates());
    const zone = moving.zone;
    moving = null;
    if (!now || dropping) return;
    selected = now;
    // The game's own click does this: units and gear go to base, spells to the chain.
    if (zone === 'base' && PLAYABLE.test(now.zone)) {
      return now.el.disabled ? say('Not available right now') : now.el.click();
    }
    dropping = true;
    const data = new DataTransfer();
    let started = false;
    try {
      started = !drag('dragstart', now.el, data, now.x, now.y).defaultPrevented;
      if (!started) return say('Cannot move this card now');
      await frame(); await frame();
      const to = destinations().find((d) => d.zone === zone);
      if (!to) return say('Nowhere to move it');
      // Right-hand edge: joins the end of the row, clear of the cards already there.
      const x = to.el.getBoundingClientRect().right - 6;
      drag('dragover', to.el, data, x, to.y);
      await frame();
      drag('drop', to.el, data, x, to.y);
    } finally {
      if (started) drag('dragend', now.el.isConnected ? now.el : document.body, data, now.x, now.y);
      dropping = false;
    }
    setTimeout(() => {
      if (selected?.id === now.id && current(candidates())) say('The game did not move it');
    }, 700);
  }

  function build() {
    if (ring?.isConnected) return;
    ring = document.createElement('div'); ring.id = 'rad-ring';
    preview = document.createElement('div'); preview.id = 'rad-preview';
    image = document.createElement('img'); image.alt = '';
    title = document.createElement('div');
    hint = document.createElement('small');
    preview.append(image, title, hint);
    menu = document.createElement('div'); menu.id = 'rad-menu';
    menuTitle = document.createElement('div'); menuTitle.className = 'rad-title';
    menuTop = document.createElement('div'); menuTop.className = 'rad-row';
    menuBase = document.createElement('div'); menuBase.className = 'rad-row';
    menuHint = document.createElement('small');
    menu.append(menuTitle, menuTop, menuBase, menuHint);
    document.documentElement.append(ring, preview, menu);
    menuKey = '';
  }

  function battlefieldName(zone) {
    const art = board()?.querySelector(`[data-battlefield-marker="${zone}"] img[data-rift-image-kind="card"]`);
    return art?.alt || '';
  }

  function drawMenu(target) {
    menu.style.display = target ? 'block' : 'none';
    if (!target) return;
    const list = destinations().sort((a, b) => a.x - b.x);
    const fields = list.filter((d) => d.zone !== 'base');
    const playing = PLAYABLE.test(selected.zone);
    const options = list.map((d) => {
      if (d.zone === 'base') return { zone: d.zone, name: 'Base', note: playing ? 'Spells go to the chain' : '' };
      const i = fields.indexOf(d);
      const side = fields.length === 1 ? '' : i === 0 ? 'Left' : i === fields.length - 1 ? 'Right' : 'Middle';
      const key = i === 0 ? 'L1' : i === fields.length - 1 ? 'R1' : '';
      return { zone: d.zone, name: `${side} battlefield`.trim(), note: battlefieldName(d.zone), key };
    });
    const card = preview.style.display === 'none' ? '' : title.textContent;
    setText(menuTitle, `${playing ? 'Play' : 'Move'} ${card}`);
    setText(menuHint, message || ['A: Confirm', 'B: Cancel',
      ...(payButton(selected.el) ? ['L2 + A: Auto Pay'] : [])].join('  |  '));
    // Rebuild only when something changed, so a click never lands on a replaced button.
    const key = JSON.stringify([options, target.zone]);
    if (key === menuKey) return;
    menuKey = key;
    menuTop.replaceChildren(); menuBase.replaceChildren();
    for (const o of options) {
      const box = document.createElement('div');
      box.className = 'rad-option' + (o.zone === target.zone ? ' rad-on' : '');
      box.dataset.zone = o.zone;
      const name = document.createElement('b'); name.textContent = o.name;
      const note = document.createElement('small'); note.textContent = o.note;
      box.append(name, note);
      if (o.key) { const k = document.createElement('kbd'); k.textContent = o.key; box.append(k); }
      box.addEventListener('click', () => { if (moving && !dropping) { moving = { zone: o.zone }; drop(); } });
      (o.zone === 'base' ? menuBase : menuTop).append(box);
    }
  }

  function setText(el, text) { if (el.textContent !== text) el.textContent = text; }

  function showImage(card) {
    const src = card?.dataset.cardArtSource || '';
    if (image.dataset.for === src) return;
    image.dataset.for = src;
    image.style.display = src ? 'block' : 'none';
    image.onerror = () => { image.onerror = null; image.src = card.currentSrc || src; };
    if (src) image.src = src.replace('/small-v2/', '/original/').replace(/\?.*$/, '');
  }

  function draw() {
    cancelAnimationFrame(raf);
    build();
    if (selected && !selected.el.isConnected) {
      const again = current(candidates());
      if (again) selected = again;
    }
    if (!selected || !selected.el.isConnected || !visible(selected.el)) {
      ring.style.display = preview.style.display = 'none';
      moving = null;
      drawMenu(null);
      if (selected) raf = requestAnimationFrame(draw);
      return;
    }
    const r = selected.el.getBoundingClientRect();
    const target = moving && destinations().find((d) => d.zone === moving.zone);
    if (target) {
      const t = target.el.getBoundingClientRect();
      Object.assign(ring.style, { display: 'block', left: `${t.left}px`, top: `${t.top}px`,
        width: `${t.width}px`, height: `${t.height}px` });
    } else Object.assign(ring.style, {
      display: 'block', left: `${r.left - 4}px`, top: `${r.top - 4}px`,
      width: `${r.width + 8}px`, height: `${r.height + 8}px`,
    });
    ring.classList.toggle('rad-pay', payHeld && !selected.dialog && !target);
    ring.classList.toggle('rad-move', !!target);
    if (selected.dialog) {
      preview.style.display = 'none';
    } else {
      const card = selected.el.querySelector('img[data-rift-image-kind="card"]');
      const secret = selected.owner !== 'self' && selected.el.dataset.faceDown === 'true';
      const known = card && !secret;
      showImage(known ? card : null);
      setText(title, known ? card.alt : 'Hidden card');
      const verb = selected.zone === 'hand' || selected.zone === 'champion' ? 'A: Play' : 'A: Exhaust / ready';
      const tips = [verb];
      if (PLAYABLE.test(selected.zone)) tips.push('Hold A: Choose where');
      if (payButton(selected.el)) tips.push('L2 + A: Auto Pay');
      if (MOVABLE.test(selected.zone) && !PLAYABLE.test(selected.zone)) tips.push('Y: Move');
      setText(hint, message || (selected.owner !== 'self' ? 'Opponent' :
        tips.join('  |  ')));
      const onRight = r.left + r.width / 2 > innerWidth / 2;
      Object.assign(preview.style, {
        display: 'block', left: onRight ? '12px' : 'auto', right: onRight ? 'auto' : '12px',
      });
    }
    drawMenu(target);
    raf = requestAnimationFrame(draw);
  }

  function eat(e) {
    e.preventDefault();
    e.stopImmediatePropagation();
    if (e.type === 'keydown') swallowed.add(e.code);
  }

  addEventListener('keydown', (e) => {
    if (e.isComposing || e.ctrlKey || e.altKey || e.metaKey || !board() || typing(e)) return;
    // Any other key means the player changed their mind about the held card.
    if (pressing && e.code !== 'Enter' && e.code !== 'NumpadEnter') cancelPress();
    if (e.code === PAY_KEY) { eat(e); payHeld = true; return; }
    if (dropping && (DIRS[e.code] || e.code === 'Enter' || e.code === MOVE_KEY)) { eat(e); return; }
    if (e.code === MOVE_KEY) { eat(e); if (!e.repeat) startMove(); return; }
    if (DIRS[e.code]) { eat(e); (moving ? aim : move)(DIRS[e.code]); return; }
    if (e.code === 'Enter' || e.code === 'NumpadEnter') {
      eat(e);
      if (!e.repeat) moving && !payHeld ? drop() : activate(payHeld);
      return;
    }
    if (e.code === 'Escape') {
      // First press backs out of a move, without also cancelling something in the game.
      if (moving) { eat(e); moving = null; } else select(null);
      return;
    }
    // While the menu is open no other key may reach the game: Space would end the turn.
    if (moving && e.key.length === 1) {
      eat(e);
      if (!e.repeat && e.code === 'KeyA') sendTo(0);
      if (!e.repeat && e.code === 'KeyW') sendTo(-1);
    }
  }, true);

  addEventListener('keyup', (e) => {
    if (e.code === PAY_KEY) payHeld = false;
    if (e.code === 'Enter' || e.code === 'NumpadEnter') endPress();
    // Space ends the turn; stop the browser from also clicking the focused card.
    if (e.code === 'Space' && selected && document.activeElement === selected.el) e.preventDefault();
    if (swallowed.delete(e.code)) { e.preventDefault(); e.stopImmediatePropagation(); }
  }, true);

  addEventListener('blur', () => { payHeld = false; cancelPress(); swallowed.clear(); });
  addEventListener('pointerdown', (e) => { if (e.isTrusted && selected && !menu?.contains(e.target)) select(null); }, true);
})();
RIFTATLAS_EOF
cat > "$DIR/extension/overlay.css" <<'RIFTATLAS_EOF'
#rad-ring, #rad-preview { position: fixed; pointer-events: none; z-index: 2147483000; display: none; }
#rad-ring { border: 3px solid #ffd45e; border-radius: 8px; box-shadow: 0 0 0 2px #000a, 0 0 18px 4px #ffd45eaa; }
#rad-ring.rad-pay { border-color: #6ff0b0; box-shadow: 0 0 0 2px #000a, 0 0 18px 4px #6ff0b0aa; }
#rad-preview { top: 12px; width: min(300px, 26vw); padding: 8px; border-radius: 12px; background: #09111ef2; color: #e8f3ff; font: 600 15px/1.35 system-ui, sans-serif; text-align: center; }
#rad-preview img { display: block; width: 100%; max-height: 68vh; object-fit: contain; border-radius: 10px; margin-bottom: 6px; }
#rad-preview small { display: block; font-weight: 500; color: #a9bdd2; }
#rad-ring.rad-move { border-color: #63c7ff; background: #63c7ff22; box-shadow: 0 0 0 2px #000a, 0 0 18px 4px #63c7ffaa; }
#rad-menu { position: fixed; z-index: 2147483001; display: none; left: 50%; top: 42%; transform: translate(-50%, -50%); width: min(460px, 60vw); padding: 14px; border-radius: 14px; background: #09111ef5; border: 1px solid #63c7ff66; box-shadow: 0 12px 40px #000c; color: #e8f3ff; font: 500 14px/1.35 system-ui, sans-serif; text-align: center; }
#rad-menu .rad-title { font-size: 17px; font-weight: 700; margin-bottom: 10px; }
#rad-menu .rad-row { display: flex; gap: 10px; margin-bottom: 10px; }
#rad-menu .rad-option { position: relative; flex: 1; min-height: 44px; padding: 12px 8px; border: 2px solid #ffffff2e; border-radius: 10px; background: #16233a; cursor: pointer; }
#rad-menu .rad-option b { display: block; font-size: 16px; }
#rad-menu .rad-on { border-color: #ffd45e; background: #3a3420; box-shadow: 0 0 14px #ffd45e88; }
#rad-menu small { color: #a9bdd2; font-size: 13px; }
#rad-menu kbd { position: absolute; top: 5px; right: 7px; font: 700 11px system-ui, sans-serif; color: #a9bdd2; }
RIFTATLAS_EOF
cat > "$DIR/layout.vdf" <<'RIFTATLAS_EOF'
"controller_mappings"
{
	"version"		"3"
	"revision"		"1"
	"title"		"Rift Atlas Deck Controls"
	"description"		"D-pad picks a card, A plays it (hold A to choose where), L2+A Auto Pay, Y moves."
	"creator"		"0"
	"progenitor"		""
	"url"		"template://riftatlas_deck_controls.vdf"
	"export_type"		"template"
	"controller_type"		"controller_neptune"
	"controller_caps"		"23117823"
	"major_revision"		"0"
	"minor_revision"		"0"
	"Timestamp"		"0"
	"actions"
	{
		"Default"
		{
			"title"		"Default"
			"legacy_set"		"1"
		}
	}
	"action_layers"
	{
	}
	"group"
	{
		"id"		"0"
		"mode"		"four_buttons"
		"name"		""
		"description"		""
		"inputs"
		{
			"button_a"
			{
				"activators"
				{
					"Full_Press"
					{
						"bindings"
						{
							"binding"		"key_press RETURN, Play / confirm, "
						}
					}
				}
				"disabled_activators"
				{
				}
			}
			"button_b"
			{
				"activators"
				{
					"Full_Press"
					{
						"bindings"
						{
							"binding"		"key_press ESCAPE, Cancel, "
						}
					}
				}
				"disabled_activators"
				{
				}
			}
			"button_x"
			{
				"activators"
				{
					"Full_Press"
					{
						"bindings"
						{
							"binding"		"key_press S, Resolve chain, "
						}
					}
				}
				"disabled_activators"
				{
				}
			}
			"button_y"
			{
				"activators"
				{
					"Full_Press"
					{
						"bindings"
						{
							"binding"		"key_press G, Move card, "
						}
					}
				}
				"disabled_activators"
				{
				}
			}
		}
	}
	"group"
	{
		"id"		"1"
		"mode"		"dpad"
		"name"		""
		"description"		""
		"inputs"
		{
			"dpad_north"
			{
				"activators"
				{
					"Full_Press"
					{
						"bindings"
						{
							"binding"		"key_press UP_ARROW, , "
						}
					}
				}
				"disabled_activators"
				{
				}
			}
			"dpad_south"
			{
				"activators"
				{
					"Full_Press"
					{
						"bindings"
						{
							"binding"		"key_press DOWN_ARROW, , "
						}
					}
				}
				"disabled_activators"
				{
				}
			}
			"dpad_east"
			{
				"activators"
				{
					"Full_Press"
					{
						"bindings"
						{
							"binding"		"key_press RIGHT_ARROW, , "
						}
					}
				}
				"disabled_activators"
				{
				}
			}
			"dpad_west"
			{
				"activators"
				{
					"Full_Press"
					{
						"bindings"
						{
							"binding"		"key_press LEFT_ARROW, , "
						}
					}
				}
				"disabled_activators"
				{
				}
			}
		}
	}
	"group"
	{
		"id"		"2"
		"mode"		"absolute_mouse"
		"name"		""
		"description"		""
		"inputs"
		{
			"click"
			{
				"activators"
				{
					"Full_Press"
					{
						"bindings"
						{
							"binding"		"mouse_button LEFT, , "
						}
					}
				}
				"disabled_activators"
				{
				}
			}
		}
	}
	"group"
	{
		"id"		"3"
		"mode"		"trigger"
		"name"		""
		"description"		""
		"inputs"
		{
			"click"
			{
				"activators"
				{
					"Full_Press"
					{
						"bindings"
						{
							"binding"		"key_press F, Hold for Auto Pay, "
						}
					}
				}
				"disabled_activators"
				{
				}
			}
		}
	}
	"group"
	{
		"id"		"4"
		"mode"		"trigger"
		"name"		""
		"description"		""
		"inputs"
		{
			"click"
			{
				"activators"
				{
					"Full_Press"
					{
						"bindings"
						{
							"binding"		"mouse_button LEFT, Click / drag, "
						}
					}
				}
				"disabled_activators"
				{
				}
			}
		}
	}
	"group"
	{
		"id"		"5"
		"mode"		"joystick_move"
		"name"		""
		"description"		""
		"inputs"
		{
			"click"
			{
				"activators"
				{
					"Full_Press"
					{
						"bindings"
						{
							"binding"		"key_press D, Draw, "
						}
					}
				}
				"disabled_activators"
				{
				}
			}
		}
	}
	"group"
	{
		"id"		"6"
		"mode"		"joystick_mouse"
		"name"		""
		"description"		""
		"inputs"
		{
			"click"
			{
				"activators"
				{
					"Full_Press"
					{
						"bindings"
						{
							"binding"		"mouse_button RIGHT, Right click, "
						}
					}
				}
				"disabled_activators"
				{
				}
			}
		}
	}
	"group"
	{
		"id"		"7"
		"mode"		"switches"
		"name"		""
		"description"		""
		"inputs"
		{
			"left_bumper"
			{
				"activators"
				{
					"Full_Press"
					{
						"bindings"
						{
							"binding"		"key_press A, Approve chain / left battlefield, "
						}
					}
				}
				"disabled_activators"
				{
				}
			}
			"right_bumper"
			{
				"activators"
				{
					"Full_Press"
					{
						"bindings"
						{
							"binding"		"key_press W, Pass focus / right battlefield, "
						}
					}
				}
				"disabled_activators"
				{
				}
			}
			"button_back_left"
			{
				"activators"
				{
					"Full_Press"
					{
						"bindings"
						{
							"binding"		"key_press R, Rewind, "
						}
					}
				}
				"disabled_activators"
				{
				}
			}
			"button_back_right"
			{
				"activators"
				{
					"Full_Press"
					{
						"bindings"
						{
							"binding"		"key_press V, Switch seat, "
						}
					}
				}
				"disabled_activators"
				{
				}
			}
			"button_back_left_upper"
			{
				"activators"
				{
					"Full_Press"
					{
						"bindings"
						{
							"binding"		"key_press SPACE, End turn, "
						}
					}
				}
				"disabled_activators"
				{
				}
			}
			"button_back_right_upper"
			{
				"activators"
				{
					"Full_Press"
					{
						"bindings"
						{
							"binding"		"key_press Q, Confirm showdown, "
						}
					}
				}
				"disabled_activators"
				{
				}
			}
		}
	}
	"preset"
	{
		"id"		"0"
		"name"		"Default"
		"group_source_bindings"
		{
			"7"		"switch active"
			"0"		"button_diamond active"
			"1"		"dpad active"
			"2"		"right_trackpad active"
			"3"		"left_trigger active"
			"4"		"right_trigger active"
			"5"		"joystick active"
			"6"		"right_joystick active"
		}
	}
	"settings"
	{
	}
}
RIFTATLAS_EOF

cat > "$DIR/launch.sh" <<'RIFTATLAS_EOF'
#!/bin/bash
# Own profile, so it never clashes with a browser that is already open.
DIR="$HOME/.local/share/riftatlas-deck"
exec flatpak run org.chromium.Chromium \
  --user-data-dir="$DIR/profile" --load-extension="$DIR/extension" \
  --no-first-run --no-default-browser-check --password-store=basic \
  --kiosk --force-device-scale-factor="${RIFTATLAS_SCALE:-1.25}" \
  "https://play.riftatlas.com/"
RIFTATLAS_EOF
chmod +x "$DIR/launch.sh"

cat > "$DESKTOP" <<RIFTATLAS_EOF
[Desktop Entry]
Type=Application
Name=Rift Atlas
Exec="$DIR/launch.sh"
Icon=applications-games
Categories=Game;
RIFTATLAS_EOF
chmod +x "$DESKTOP"

if [ -d "$STEAM" ]; then
  mkdir -p "$(dirname "$TEMPLATE")"
  cp "$DIR/layout.vdf" "$TEMPLATE"
else
  echo "Steam folder not found, so the button layout was not installed."
fi

if [ -e "$DIR/added-to-steam" ]; then
  echo "Already added to Steam earlier, so not adding it again."
elif command -v steamos-add-to-steam >/dev/null && steamos-add-to-steam "$DESKTOP"; then
  touch "$DIR/added-to-steam"
else
  echo "Could not add it to Steam. In Steam: Games > Add a Non-Steam Game > Rift Atlas."
fi

cat <<'RIFTATLAS_EOF'

Done. Last step, once only:
  1. Restart Steam, then go back to Gaming Mode.
  2. Open Rift Atlas in your library > controller icon > current layout > Templates.
  3. Pick "Rift Atlas Deck Controls".
RIFTATLAS_EOF
