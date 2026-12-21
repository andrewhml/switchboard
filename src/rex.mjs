import { execFile, spawn } from 'node:child_process';
import { readFile, rm } from 'node:fs/promises';
import { homedir } from 'node:os';
import { join } from 'node:path';
import { createInterface } from 'node:readline';
import { fileURLToPath } from 'node:url';

const lua = (name) => fileURLToPath(new URL(`../lua/${name}`, import.meta.url));
// The bridge may be started from inside a Rex pane. Without this, Rex would treat that pane as the default target.
const env = Object.fromEntries(Object.entries(process.env).filter(([k]) => !k.startsWith('REX_')));
const on = (host) => (host ? ['-S', host] : ['--autostart=false']);

function run(file, args, timeout = 10_000) {
  return new Promise((resolve, reject) => {
    const child = execFile(file, args, { env, timeout, maxBuffer: 16 << 20 }, (error, stdout, stderr) => {
      if (error) reject(new Error((stderr || error.message).trim().slice(0, 300)));
      else resolve(stdout.trim());
    });
    child.stdin.end();
  });
}

export async function snapshot(host) {
  const out = await run('rex', [...on(host), 'do', lua('snapshot.lua'), '--all']);
  const line = out.split('\n').find((l) => l.startsWith('SNAP '));
  if (!line) throw new Error('Rex returned no snapshot');
  return JSON.parse(line.slice(5));
}

export const focusPane = (host, session, pane) =>
  run('rex', [...on(host), 'api', 'call', '-s', session, 'session.focus_block', JSON.stringify({ block_id: pane })]);

export const sendEnter = (host, session, pane) =>
  run('rex', [...on(host), 'send-key', '-s', session, '-b', pane, 'enter']);

const script = (...lines) => run('/usr/bin/osascript', lines.flatMap((l) => ['-e', l]));

// Rex's AppleScript IDs look like HOST/session:ID. The CLI uses the part after the slash.
export const bareId = (full) => full.slice(full.indexOf('/') + 1);

// The app keeps its own choice of tab, which the server doesn't know. Only an action that runs in
// the app can tell which pane is on screen, so `micro_where` from rex/bindings.lua writes it here.
const WHERE = join(homedir(), '.local/state/codex-micro-rex/screen');
const READ_SCREEN = [
  'if application "Rex" is not running then return "false "',
  'tell application "Rex"',
  'set shown to id of current session',
  'if not frontmost then return "false " & shown',
  'perform "micro_where"',
  'return (frontmost as text) & " " & shown',
  'end tell',
];

export function parseScreen(text) {
  const [front, full = ''] = text.trim().split(' ');
  return { front: front === 'true', session: full ? bareId(full) : null };
}

async function readScreen() {
  await rm(WHERE, { force: true });
  const at = parseScreen(await script(...READ_SCREEN).catch((error) => {
    throw /micro_where/.test(error.message) ? new Error('Rex has no micro_where action. Add rex/bindings.lua to your init.lua') : error;
  }));
  if (!at.front) return { ...at, pane: null };
  const [session, pane] = (await readFile(WHERE, 'utf8').catch(() => '')).split(' ');
  return { ...at, pane: session === at.session && pane ? pane : null };
}

// One at a time, because every read uses the same file.
let reading = Promise.resolve();
export const screen = () => { const next = reading.then(readScreen, readScreen); reading = next.catch(() => {}); return next; };

export const openApp = () => script('tell application "Rex" to activate');

// Moves the app's own tab choice: positive for next tabs, negative for previous ones.
export const stepTabs = (count) => script('tell application "Rex"',
  ...Array(Math.abs(count)).fill(`perform "client.tab.${count > 0 ? 'next' : 'previous'}"`), 'end tell');

let known = [];

export async function showSession(session) {
  const find = () => known.find((id) => bareId(id) === session);
  if (!find()) known = (await script('tell application "Rex" to get id of every session')).split(', ');
  const full = find();
  if (!full || !/^[\w:/.-]+$/.test(full)) throw new Error('Rex does not list that session');
  await script('tell application "Rex"', 'activate', `show session id "${full}"`, 'end tell');
}

function keepRunning(start, onLine, onExit = () => {}) {
  let child; let timer; let delay = 2000; let stopped = false;
  const launch = () => {
    const began = Date.now();
    child = start();
    child.on('error', () => {});
    onLine(child);
    child.on('close', () => {
      if (stopped) return;
      onExit();
      delay = Date.now() - began > 60_000 ? 2000 : Math.min(delay * 2, 30_000);
      timer = setTimeout(launch, delay);
    });
  };
  launch();
  return () => { stopped = true; clearTimeout(timer); child.kill(); };
}

export function watchChanges(host, onChange) {
  return keepRunning(
    () => spawn('rex', [...on(host), 'do', lua('events.lua'), '--all'], { env, stdio: ['ignore', 'pipe', 'ignore'] }),
    (child) => createInterface({ input: child.stdout }).on('line', (l) => l === 'CHANGED' && onChange()),
    onChange,
  );
}

export function showLegend(path, corner) {
  const file = fileURLToPath(new URL('./legend.jxa.js', import.meta.url));
  const child = spawn('/usr/bin/osascript', ['-l', 'JavaScript', file, path, corner], { env, stdio: 'ignore' });
  child.on('error', () => {});
  return () => child.kill();
}

export function watchFrontApp(onApp) {
  const file = fileURLToPath(new URL('./front-app.jxa.js', import.meta.url));
  return keepRunning(
    () => spawn('/usr/bin/osascript', ['-l', 'JavaScript', file], { env, stdio: ['ignore', 'pipe', 'ignore'] }),
    (child) => createInterface({ input: child.stdout }).on('line', onApp),
  );
}

// One long-lived script that reports which session is on screen, checked once a second.
export function watchScreen(onScreen) {
  const lines = [
    'set seen to ""', 'repeat', 'set now to "false "', 'try',
    'if application "Rex" is running then tell application "Rex" to set now to (frontmost as text) & " " & (id of current session)',
    'end try', 'if now is not seen then', 'log now', 'set seen to now', 'end if', 'delay 1', 'end repeat',
  ];
  return keepRunning(
    () => spawn('/usr/bin/osascript', lines.flatMap((l) => ['-e', l]), { env, stdio: ['ignore', 'ignore', 'pipe'] }),
    (child) => createInterface({ input: child.stderr }).on('line', (l) => /^(true|false) /.test(l) && onScreen(parseScreen(l))),
  );
}
