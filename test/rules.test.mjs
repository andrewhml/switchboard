import assert from 'node:assert/strict';
import { test } from 'node:test';
import { assignSlots, lookFor, nextPane, paneStatus, pressTarget, readSnapshot, togglePin, urgentPane } from '../src/rules.mjs';

const pane = (id, state = null, at = 0) => ({ id, state, at });
const session = (id, panes, extra = {}) => ({ key: `|${id}`, host: '', id, panes: panes.map((p) => ({ window: 'w', ...p })), focused: panes[0]?.id, tabs: [{ id: 'w', focused: panes[0]?.id }], ...extra });
const none = Array(6).fill(null);
const assign = (over) => assignSlots({ previous: none, pins: none, sessions: [], online: new Set(['']), ...over }).slots;

test('a task waiting for the user outranks the program\'s own report', () => {
  assert.equal(paneStatus([{ state: 'done' }, { id: 'x', state: 'working' }]).state, 'done');
  assert.equal(paneStatus([{ state: 'working' }, { id: 'x', state: 'blocked' }]).state, 'blocked');
  assert.equal(paneStatus(undefined).state, null);
});

test('snapshot panes follow tab order, and empty Lua tables are accepted', () => {
  const [s] = readSnapshot('h', { sessions: [{ id: 's', active: 'w2', windows: [{ id: 'w1', focused: 'a' }, { id: 'w2', focused: 'b' }], blocks: [{ id: 'b', window: 'w2', records: {} }, { id: 'a', window: 'w1' }] }] });
  assert.deepEqual([s.key, s.focused, s.panes.map((p) => p.id)], ['h|s', 'b', ['a', 'b']]);
  assert.deepEqual(readSnapshot('', { sessions: {} }), []);
});

test('a key shows its most urgent pane, and an opened finished pane turns white', () => {
  const s = session('s', [pane('a', 'working'), pane('b', 'blocked', 9), pane('c', 'blocked', 3)]);
  assert.equal(urgentPane(s).id, 'c');
  const done = session('d', [pane('a', 'done', 5)]);
  assert.equal(urgentPane(done, new Map([['a', 5]])).state, 'idle');
  assert.equal(urgentPane(done, new Map([['a', 4]])).state, 'done');
  assert.equal(lookFor(null).brightness, 0);
});

test('keys stay put when activity changes', () => {
  const a = session('a', [pane('1', 'idle', 1)]); const b = session('b', [pane('2', 'idle', 9)]);
  assert.deepEqual(assign({ previous: ['|a', '|b', null, null, null, null], sessions: [b, a] }).slice(0, 2), ['|a', '|b']);
});

test('a waiting session takes the least recently active free key, never a pinned or waiting one', () => {
  const sessions = ['a', 'b', 'c', 'd', 'e', 'f'].map((id, i) => session(id, [pane(id, i === 1 ? 'blocked' : 'idle', i + 1)]));
  const previous = sessions.map((s) => s.key);
  const pins = [{ key: '|a', host: '' }, null, null, null, null, null];
  const waiting = session('z', [pane('z', 'blocked', 50)]);
  assert.deepEqual(assign({ previous, pins, sessions: [...sessions, waiting] }), ['|a', '|b', '|z', '|d', '|e', '|f']);
});

test('a pin survives its machine going offline and ends when the session closes', () => {
  const pins = [{ key: 'h|s', host: 'h' }, null, null, null, null, null];
  assert.equal(assignSlots({ previous: none, pins, sessions: [], online: new Set(['']) }).pins[0].key, 'h|s');
  assert.equal(assignSlots({ previous: none, pins, sessions: [], online: new Set(['', 'h']) }).pins[0], null);
});

test('pinning moves a session, and pinning it again removes the pin', () => {
  const s = session('s', []);
  const moved = togglePin([{ key: '|s', host: '' }, null, null, null, null, null], 2, s);
  assert.deepEqual([moved[0], moved[2].key], [null, '|s']);
  assert.equal(togglePin(moved, 2, s)[2], null);
});

test('the first press opens the pane the key showed, or nothing if it is gone', () => {
  const s = session('s', [pane('a', 'blocked', 1), pane('b', 'blocked', 2)]);
  assert.deepEqual(pressTarget({ session: s, shown: { pane: 'b' }, onScreen: false }), { pane: 'b' });
  assert.equal(pressTarget({ session: s, shown: { pane: 'old' }, onScreen: false }), null);
  assert.deepEqual(pressTarget({ session: s, shown: { pane: null }, onScreen: false }), { pane: null });
});

test('pressing again steps through tabs, at the waiting or last used pane, and wraps', () => {
  const s = session('s', [{ ...pane('a', 'working'), window: 't1' }, { ...pane('split'), window: 't1' }, { ...pane('sh'), window: 't2' }, { ...pane('b', 'done'), window: 't3' }, { ...pane('c', 'blocked'), window: 't3' }],
    { tabs: [{ id: 't1', focused: 'split' }, { id: 't2', focused: 'sh' }, { id: 't3', focused: 'b' }] });
  const next = (focused, repeat = true) => pressTarget({ session: { ...s, focused }, shown: {}, onScreen: true, repeat }).pane;
  assert.deepEqual([next('a'), next('sh'), next('c')], ['sh', 'c', 'split']);
  assert.equal(next('a', false), 'c');
});

test('star opens the longest wait and moves past the pane on screen', () => {
  const a = session('a', [pane('1', 'blocked', 5)]); const b = session('b', [pane('2', 'blocked', 2)]);
  assert.equal(nextPane([a, b], null).pane, '2');
  assert.equal(nextPane([a, b], '2').pane, '1');
  assert.equal(nextPane([a], '1').pane, '1');
  const c = session('c', [pane('3', 'done', 7)]);
  assert.equal(nextPane([c, b], null).pane, '2');
  assert.equal(nextPane([c], null).pane, '3');
  assert.equal(nextPane([c], '3'), null);
  assert.equal(nextPane([c], null, new Map([['3', 7]])), null);
});
