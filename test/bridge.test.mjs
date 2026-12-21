import assert from 'node:assert/strict';
import { EventEmitter } from 'node:events';
import { test } from 'node:test';
import { Bridge } from '../src/bridge.mjs';

const tick = (ms = 5) => new Promise((r) => setTimeout(r, ms));

// A fake Rex with real state. Like the real app, it keeps its own tab for each session: the server's
// focus picks the pane inside a tab, and only stepTabs changes which tab is on screen.
function setup({ sessions, screen, light = async () => {} } = {}) {
  const state = { screen: { front: true, session: 'home', ...screen }, focused: {}, tab: {}, moves: 0, sent: [], shown: [] };
  state.pane = (id) => { const s = bridge.sessions.find((q) => q.id === id); const tab = s?.tabs[state.tab[id] ?? 0]; return s?.panes.find((p) => p.id === state.focused[id] && p.window === tab.id)?.id ?? tab?.focused ?? null; };
  const rex = {
    screen: async () => ({ ...state.screen, pane: state.screen.front ? state.pane(state.screen.session) : null }),
    focusPane: async (host, id, pane) => { state.focused[id] = pane; },
    stepTabs: async (n) => { state.moves++; const id = state.screen.session; state.tab[id] = (state.tab[id] ?? 0) + n; },
    showSession: async (id) => { state.shown.push(id); if (!state.stuck) state.screen = { front: true, session: id }; },
    openApp: async () => { state.screen.front = true; },
    sendEnter: async (host, id, pane) => { state.sent.push([host, id, pane]); },
  };
  const pad = Object.assign(new EventEmitter(), { ready: true, light, writes: [] });
  const bridge = new Bridge({ pad, rex, config: { hosts: ['other'], holdMs: 30 }, pins: Array(6).fill(null), savePins() {}, log() {}, confirmFor: 60 });
  const put = (host, list) => Object.assign(bridge.hosts.get(host), { online: true, sessions: list.map(([id, panes]) => ({ key: `${host}|${id}`, host, id, label: id, focused: panes[0][0], tabs: panes.map(([p]) => ({ id: `tab-${p}`, focused: p })), panes: panes.map(([p, st, at = 1]) => ({ id: p, window: `tab-${p}`, state: st, at })) })) });
  put('', sessions ?? [['home', [['h1', 'working']]], ['a', [['a1', 'blocked']]]]);
  return { bridge, state, pad, put };
}
const slotOf = (bridge, key) => bridge.slots.indexOf(key);

test('a tap jumps to the waiting pane, then accept sends Enter there only', async () => {
  const { bridge, state } = setup();
  bridge.assign(); await bridge.drawing;
  assert.equal(await bridge.press(bridge.drawn[slotOf(bridge, '|a')]), true);
  assert.deepEqual([state.screen.session, state.pane('a')], ['a', 'a1']);
  assert.equal(await bridge.accept(), true);
  assert.deepEqual(state.sent, [['', 'a', 'a1']]);
});

test('accept is dropped while jumping, after a failed jump, and when Rex is not in front', async () => {
  const { bridge, state } = setup();
  bridge.assign(); await bridge.drawing;
  state.stuck = true;
  const jump = bridge.press(bridge.drawn[slotOf(bridge, '|a')]);
  assert.equal(await bridge.accept(), false);
  assert.equal(await jump, false);
  assert.equal(await bridge.accept(), false);
  bridge.failedAt = 0; state.screen.front = false;
  assert.equal(await bridge.accept(), false);
  assert.deepEqual(state.sent, []);
});

test('accept is dropped if the screen changes while it checks', async () => {
  const { bridge, state } = setup();
  const read = bridge.rex.screen;
  bridge.rex.screen = async () => { const at = await read(); state.screen.session = 'a'; return at; };
  assert.equal(await bridge.accept(), false);
  assert.deepEqual(state.sent, []);
});

test('accept on another machine names that machine', async () => {
  const { bridge, state, put } = setup({ screen: { session: 'r' } });
  put('other', [['r', [['r1', 'blocked']]]]);
  await bridge.accept();
  assert.deepEqual(state.sent, [['other', 'r', 'r1']]);
});

test('a press means what the key showed until the new color is on the pad', async () => {
  let release; let block = false;
  const { bridge, state, put } = setup({ light: async () => { if (block) await new Promise((r) => { release = r; }); } });
  bridge.assign(); await bridge.drawing;
  const slot = slotOf(bridge, '|a');
  block = true;
  put('', [['home', [['h1', 'working']]], ['a', [['a1', 'done'], ['a2', 'error']]]]);
  bridge.assign(); await tick();
  assert.equal(bridge.drawn[slot].pane, 'a1');
  assert.equal(await bridge.press(bridge.drawn[slot]), true);
  assert.equal(state.pane('a'), 'a1');
  block = false; release(); await bridge.drawing;
  assert.equal(bridge.drawn[slot].pane, 'a2');
});

test('one waiting pane replacing another changes the target without a write', async () => {
  let writes = 0;
  const { bridge, put } = setup({ light: async () => { writes++; } });
  bridge.assign(); await bridge.drawing;
  const before = writes; const slot = slotOf(bridge, '|a');
  put('', [['home', [['h1', 'working']]], ['a', [['a1', 'working'], ['a2', 'blocked']]]]);
  bridge.assign(); await bridge.drawing;
  assert.deepEqual([writes - before, bridge.drawn[slot].pane], [0, 'a2']);
});

test('a quick double tap opens the session, then steps to its next agent pane', async () => {
  const { bridge, state } = setup({ sessions: [['home', [['h1', 'working']]], ['a', [['a1', 'done', 2], ['a2', 'done', 1]]]] });
  bridge.assign(); await bridge.drawing;
  const shown = bridge.drawn[slotOf(bridge, '|a')];
  const taps = [bridge.press(shown), bridge.press(shown)];
  assert.deepEqual(await Promise.all(taps), [true, true]);
  assert.notEqual(state.pane('a'), shown.pane);
});

test('inside the session on screen, a double tap is one step and later taps step on', async () => {
  const { bridge, state } = setup({ sessions: [['home', [['h1', 'working'], ['h2', 'done']]]] });
  bridge.onScreen = 'home';
  const shown = { key: '|home', pane: 'h1' };
  await Promise.all([bridge.press(shown), bridge.press(shown)]);
  assert.equal(state.pane('home'), 'h2');
  await tick(470);
  await bridge.press(shown);
  assert.equal(state.pane('home'), 'h1');
});

test('a tap on another key cancels waiting taps', async () => {
  const { bridge, state } = setup();
  bridge.assign(); await bridge.drawing;
  const [a, home] = ['|a', '|home'].map((k) => bridge.drawn[slotOf(bridge, k)]);
  const taps = [bridge.press(a), bridge.press(a), bridge.press(home)];
  assert.deepEqual((await Promise.all(taps)).slice(1), [false, true]);
  assert.equal(state.screen.session, 'home');
});

test('a jump asks again when Rex puts its old focus back', async () => {
  const { bridge, state, put } = setup();
  put('', [['home', [['h1', 'working']]], ['a', [['a0', null], ['a1', 'blocked']]]]);
  for (const p of bridge.find('|a').panes) p.window = 'tab-a0';
  bridge.assign(); await bridge.drawing;
  let asked = 0;
  bridge.rex.focusPane = async (host, id, pane) => { state.focused[id] = ++asked > 1 ? pane : 'a0'; };
  assert.equal(await bridge.next(), true);
  assert.deepEqual([asked, state.moves], [2, 0]);
});

test('accept goes to the pane on screen, not to the pane the server has focused', async () => {
  const { bridge, state } = setup({ sessions: [['home', [['h1', 'blocked'], ['h2', 'blocked']]]] });
  state.focused.home = 'h2';
  assert.equal(await bridge.accept(), true);
  assert.deepEqual(state.sent, [['', 'home', 'h1']]);
});

test('a jump gives up instead of circling when the tab never changes', async () => {
  const { bridge, state } = setup({ sessions: [['home', [['h1', 'working']]], ['a', [['a1', null], ['a2', 'blocked']]]] });
  bridge.rex.stepTabs = async () => { state.moves++; };
  assert.equal(await bridge.next(), false);
  assert.equal(state.moves, 3);
});

test('holding star shows the key map without jumping, and a tap jumps', async () => {
  const { bridge, state } = setup();
  const seen = []; bridge.config.legend = 'top-left';
  bridge.saveLegend = (l) => seen.push(l.keys.length); bridge.openLegend = () => { seen.push('open'); return () => seen.push('closed'); };
  bridge.assign(); await bridge.drawing;
  bridge.key('rex.next', 'press'); await tick(330); bridge.key('rex.next', 'release');
  assert.deepEqual([seen, state.shown], [[6, 'open', 'closed'], []]);
  bridge.key('rex.next', 'press'); await bridge.key('rex.next', 'release');
  assert.deepEqual(state.shown, ['a']);
});

test('fast app switching ends on the last app, and unlisted apps change nothing', async () => {
  const { bridge, pad } = setup();
  const selected = [];
  pad.selectLayer = async (n) => { await tick(2); selected.push(n); };
  bridge.config.layers = { chat: 1, rex: 3 };
  for (const app of ['chat', 'rex', 'chat', 'rex']) { bridge.app = app; bridge.followApp(); }
  await bridge.switching;
  assert.deepEqual(selected, [1, 3]);
  bridge.app = 'other'; await bridge.followApp();
  assert.equal(selected.length, 2);
});

test('holding pins the session on screen and does not jump', async () => {
  const { bridge, state, pad } = setup();
  bridge.assign(); await bridge.drawing;
  bridge.key('rex.agent.5', 'press'); await tick(45); bridge.key('rex.agent.5', 'release');
  await tick(400);
  assert.equal(bridge.pins[4].key, '|home');
  assert.equal(bridge.slots[4], '|home');
  assert.equal(bridge.slots.filter((k) => k === '|home').length, 1);
  assert.deepEqual(state.shown, []);
});

test('the newest press wins, and star reaches a waiting session that has no key', async () => {
  const { bridge, state } = setup();
  bridge.slots = Array(6).fill(null);
  assert.equal(await bridge.next(), true);
  assert.equal(state.screen.session, 'a');
});

test('after a reconnect every key is written again', async () => {
  const written = [];
  const { bridge } = setup({ light: async (i) => { written.push(i); } });
  bridge.assign(); await bridge.drawing; written.length = 0;
  bridge.redraw(); await bridge.drawing;
  assert.deepEqual(written, [0, 1, 2, 3, 4, 5]);
});

test('star puts waiting panes first, opens each finished pane once, then does nothing', async () => {
  const { bridge, state } = setup({ sessions: [['home', [['h1', 'done', 1]]], ['a', [['a1', 'done', 5]]], ['b', [['b1', 'done', 3]]], ['c', [['c1', 'blocked', 9]]]] });
  const visited = [];
  for (let i = 0; i < 4; i++) { await bridge.next(); visited.push(state.screen.session); }
  assert.deepEqual(visited, ['c', 'b', 'c', 'a']);
  bridge.find('|c').panes[0].state = 'working';
  assert.equal(await bridge.next(), false);
  assert.equal(state.screen.session, 'a');
});

test('with nothing waiting, star opens Rex where it was, and does nothing inside Rex', async () => {
  const { bridge, state } = setup({ sessions: [['home', [['h1', 'working']]], ['a', [['a1', 'idle']]]], screen: { front: false, session: 'a' } });
  assert.equal(await bridge.next(), true);
  assert.deepEqual(state.screen, { front: true, session: 'a' });
  assert.equal(await bridge.next(), false);
  assert.deepEqual(state.shown, []);
});
