// Pure rules: which session each key shows, what color it is, and where a press goes.
export const SLOTS = 6;
const URGENCY = ['blocked', 'error', 'working', 'done', 'idle'];
const rank = (state) => (URGENCY.includes(state) ? URGENCY.indexOf(state) : URGENCY.length);
const time = (at) => Date.parse(at ?? '') || 0;

// A program may report for itself (no id) and for tasks it runs (with an id). Its own report
// counts, unless any of them is waiting for the user.
export function paneStatus(records) {
  const list = Array.isArray(records) ? records : [];
  const report = list.find((r) => r.state === 'blocked') ?? list.find((r) => !r.id)
    ?? [...list].sort((a, b) => rank(a.state) - rank(b.state))[0];
  return report ? { state: report.state, at: time(report.updated_at) } : { state: null, at: 0 };
}

const array = (value) => (Array.isArray(value) ? value : []);

export function readSnapshot(host, snapshot) {
  return array(snapshot.sessions).map((s) => {
    const windows = array(s.windows);
    const order = new Map(windows.map((w, i) => [w.id, i]));
    const panes = array(s.blocks).map((b) => ({ id: b.id, window: b.window, ...paneStatus(b.records) }))
      .sort((a, b) => (order.get(a.window) ?? 99) - (order.get(b.window) ?? 99));
    return {
      key: `${host}|${s.id}`, host, id: s.id, label: s.label, panes,
      tabs: windows.map((w) => ({ id: w.id, focused: w.focused ?? null })),
      focused: windows.find((w) => w.id === s.active)?.focused ?? null,
    };
  });
}

// `seen` maps a pane to the time of the finished report the user has already opened.
export function urgentPane(session, seen = new Map()) {
  const shown = session.panes.filter((p) => p.state)
    .map((p) => (p.state === 'done' && seen.get(p.id) === p.at ? { ...p, state: 'idle' } : p));
  return shown.sort((a, b) => rank(a.state) - rank(b.state) || (a.state === 'blocked' ? a.at - b.at : 0))[0] ?? null;
}

const isBlocked = (s) => s.panes.some((p) => p.state === 'blocked');
const blockedSince = (s) => Math.min(...s.panes.filter((p) => p.state === 'blocked').map((p) => p.at));
const lastActive = (s) => Math.max(0, ...s.panes.map((p) => p.at));

// Pins hold their key until the session closes. The other keys keep what they have, fill up with
// waiting then recent sessions, and give way only to a waiting session that has no key.
export function assignSlots({ previous, pins, sessions, online }) {
  const byKey = new Map(sessions.map((s) => [s.key, s]));
  const keptPins = pins.map((p) => (p && (byKey.has(p.key) || !online.has(p.host)) ? p : null));
  const pinned = new Set(keptPins.filter(Boolean).map((p) => p.key));
  const slots = keptPins.map((p, i) => {
    if (p) return p.key;
    const old = previous[i];
    return old && byKey.has(old) && !pinned.has(old) ? old : null;
  });
  const waiting = sessions.filter((s) => !slots.includes(s.key));
  const blocked = waiting.filter(isBlocked).sort((a, b) => blockedSince(a) - blockedSince(b));
  const rest = waiting.filter((s) => !isBlocked(s)).sort((a, b) => lastActive(b) - lastActive(a));
  const queue = [...blocked, ...rest];
  for (let i = 0; i < SLOTS; i++) if (!slots[i] && queue.length) slots[i] = queue.shift().key;
  for (const s of queue.filter(isBlocked)) {
    const free = slots.map((key, i) => ({ i, session: byKey.get(key) }))
      .filter(({ i, session }) => !keptPins[i] && session && !isBlocked(session))
      .sort((a, b) => lastActive(a.session) - lastActive(b.session))[0];
    if (!free) break;
    slots[free.i] = s.key;
  }
  return { slots, pins: keptPins };
}

const LOOKS = {
  blocked: [0xff6d00, 0.8], error: [0xff0033, 0.8], working: [0x304ffe, 0.8],
  done: [0x00ff4c, 0.8], idle: [0xffffff, 0.6],
};
const STEADY = 1;
const PULSE = 6;

export function lookFor(session, seen, onScreen) {
  if (!session) return { color: 0, brightness: 0, effect: STEADY };
  const [color, brightness] = LOOKS[urgentPane(session, seen)?.state] ?? [0xffffff, 0.15];
  return { color, brightness, effect: onScreen ? PULSE : STEADY };
}

export const sameLook = (a, b) => Boolean(a && b)
  && a.color === b.color && a.brightness === b.brightness && a.effect === b.effect;

// Where a press goes. `shown` is what the key showed when it was pressed. The first press opens the
// pane that set the color; pressing again on the same session steps through its tabs, opening
// each at a waiting pane or the pane last used there.
// Returns null for "do nothing" and { pane: null } for "just show the session".
export function pressTarget({ session, shown, onScreen, repeat }) {
  if (!session) return null;
  if (!onScreen) {
    if (shown.pane && !session.panes.some((p) => p.id === shown.pane)) return null;
    return { pane: shown.pane };
  }
  if (!repeat) {
    const waiting = session.panes.find((p) => p.state === 'blocked' && p.id !== session.focused);
    if (waiting) return { pane: waiting.id };
  }
  const stops = session.tabs.map((tab) => ({
    tab: tab.id,
    pane: session.panes.find((p) => p.window === tab.id && p.state === 'blocked')?.id ?? tab.focused,
  })).filter((s) => s.pane);
  if (!stops.length) return { pane: null };
  const current = session.panes.find((p) => p.id === session.focused)?.window;
  return { pane: stops[(stops.findIndex((s) => s.tab === current) + 1) % stops.length].pane };
}

// Where star goes: the pane that has waited longest for an answer, or else the oldest finished one
// the user has not opened. The pane on screen counts only if it is the last one waiting.
export function nextPane(sessions, currentPane, seen = new Map()) {
  const all = (state) => sessions.flatMap((s) => s.panes.filter((p) => p.state === state).map((p) => ({ session: s, pane: p.id, at: p.at })))
    .sort((a, b) => a.at - b.at);
  const other = (t) => t.pane !== currentPane;
  const blocked = all('blocked');
  return blocked.find(other) ?? all('done').find((t) => other(t) && seen.get(t.pane) !== t.at) ?? blocked[0] ?? null;
}

// Pin to `slot`, moving the pin if it was on another key. Pinning the same session again unpins it.
export function togglePin(pins, slot, session) {
  if (pins[slot]?.key === session.key) return pins.map((p, i) => (i === slot ? null : p));
  return pins.map((p, i) => {
    if (i === slot) return { key: session.key, host: session.host };
    return p?.key === session.key ? null : p;
  });
}
