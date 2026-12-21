import * as rexApi from './rex.mjs';
import { SLOTS, assignSlots, lookFor, nextPane, pressTarget, readSnapshot, sameLook, togglePin, urgentPane } from './rules.mjs';

const REFRESH_EVERY = 20_000;
const REPEAT_WINDOW = 5000;
const CONFIRM_FOR = 4000;
const PEEK_AFTER = 250;
const DOUBLE_TAP = 450;
const HOLD_BACK_AFTER_FAILURE = 5000;
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

export class Bridge {
  constructor({ pad, config, pins, savePins, saveLegend = () => {}, openLegend = () => () => {}, rex = rexApi, log = console.log, confirmFor = CONFIRM_FOR }) {
    Object.assign(this, { pad, config, pins, savePins, saveLegend, openLegend, rex, log, confirmFor });
    this.hosts = new Map(['', ...config.hosts].map((h) => [h, { online: false, sessions: [] }]));
    this.slots = Array(SLOTS).fill(null);
    this.drawn = Array.from({ length: SLOTS }, () => ({ look: null, key: null, pane: null }));
    this.stale = new Set();
    this.seen = new Map();
    this.held = new Map();
    this.onScreen = null;
    this.front = false;
    this.running = null;
    this.epoch = 0;
    this.lastPress = { key: null, at: 0 };
    this.jump = 0;
    this.jumping = false;
    this.failedAt = 0;
    this.stops = [];
  }

  start() {
    this.pad.on('ready', () => this.redraw());
    this.pad.on('connected', () => this.followApp());
    this.pad.on('problem', (text) => this.note(`Pad: ${text}`));
    this.pad.on('gone', () => this.log('Pad disconnected'));
    this.pad.on('key', (id, action) => this.key(id, action));
    this.pad.start();
    for (const host of this.hosts.keys()) {
      this.stops.push(this.rex.watchChanges(host, () => this.changed(host)));
      this.changed(host);
    }
    this.stops.push(this.rex.watchScreen((s) => { this.onScreen = s.session; this.front = s.front; this.draw(); }));
    this.rex.screen().then(() => this.log('Rex app: reachable'), (e) => this.log(`Rex app: ${e.message}. If macOS blocked it, allow it under Privacy & Security, Automation.`));
    if (Object.keys(this.config.layers ?? {}).length) {
      this.stops.push(this.rex.watchFrontApp((app) => { this.app = app; this.followApp(); }));
    }
    let last = Date.now();
    const timer = setInterval(() => {
      const slept = Date.now() - last > REFRESH_EVERY * 1.5;
      last = Date.now();
      for (const host of this.hosts.keys()) this.changed(host);
      if (slept) this.redraw();
    }, REFRESH_EVERY);
    this.stops.push(() => clearInterval(timer));
  }

  async stop() { this.#unpeek(); for (const s of this.stops) s(); await this.pad.stop(); }

  note(text) { if (text !== this.lastNote) this.log(text); this.lastNote = text; }

  get sessions() { return [...this.hosts.values()].flatMap((h) => h.sessions); }

  find(key) { return this.sessions.find((s) => s.key === key) ?? null; }

  // Selects the layer for the app in front. It runs only when the app changes, so a layer picked by
  // hand stays until then. If apps change faster than the pad does, only the last one counts.
  followApp() {
    const layer = this.config.layers?.[this.app] ?? this.config.layers?.default;
    if (!layer) { this.wantedLayer = null; return this.switching; }
    this.wantedLayer = layer;
    this.switching ??= (async () => {
      while (this.wantedLayer) {
        const next = this.wantedLayer;
        this.wantedLayer = null;
        try { await this.pad.selectLayer(next); } catch (error) { this.note(`Layer ${next}: ${error.message}`); }
      }
    })().finally(() => { this.switching = null; });
    return this.switching;
  }

  // Several changes close together cause one read, plus one more if something changed meanwhile.
  changed(host) {
    const h = this.hosts.get(host);
    h.pending = true;
    if (!h.reading) h.reading = this.#read(host, h).finally(() => { h.reading = null; });
  }

  async #read(host, h) {
    while (h.pending) {
      await sleep(80);
      h.pending = false;
      try {
        h.sessions = readSnapshot(host, await this.rex.snapshot(host));
        if (!h.online) this.log(`Rex ${host ? 'on another machine' : 'on this Mac'}: connected`);
        h.online = true;
      } catch (error) {
        if (h.online) this.log(`Rex ${host ? 'on another machine' : 'on this Mac'}: lost (${error.message})`);
        h.online = false;
        h.sessions = [];
      }
      this.assign();
    }
  }

  assign() {
    const online = new Set([...this.hosts].filter(([, h]) => h.online).map(([name]) => name));
    const next = assignSlots({ previous: this.slots, pins: this.pins, sessions: this.sessions, online });
    this.slots = next.slots;
    if (next.pins.some((p, i) => p !== this.pins[i])) { this.pins = next.pins; this.savePins(this.pins); }
    this.draw();
  }

  wanted(i) {
    const session = this.slots[i] ? this.find(this.slots[i]) : null;
    return {
      look: lookFor(session, this.seen, session && session.id === this.onScreen),
      key: session?.key ?? null,
      pane: session ? urgentPane(session, this.seen)?.id ?? null : null,
    };
  }

  redraw() { for (let i = 0; i < SLOTS; i++) this.stale.add(i); this.draw(); }

  // `drawn` is what the user can see. It changes only once the pad has the new color, so a press
  // always means what the key was showing.
  draw() {
    this.#legend();
    this.dirty = true;
    if (!this.drawing) this.drawing = this.#drawAll().finally(() => { this.drawing = null; if (this.dirty && this.pad.ready) this.draw(); });
    return this.drawing;
  }

  // The panel runs only while star is held. This keeps its file current during that time.
  #legend() {
    if (!this.closeLegend) return;
    const keys = this.slots.map((key, i) => {
      const session = key && this.find(key);
      if (!session) return null;
      const { color, brightness } = lookFor(session, this.seen);
      return {
        label: session.host ? `${session.label} (${session.host})` : session.label,
        color, dim: brightness < 0.5, pinned: Boolean(this.pins[i]), onScreen: session.id === this.onScreen,
      };
    });
    this.saveLegend({ visible: true, keys });
  }

  async #drawAll() {
    while (this.dirty && this.pad.ready) {
      this.dirty = false;
      for (let i = 0; i < SLOTS; i++) {
        const want = this.wanted(i);
        if (!this.stale.has(i) && sameLook(want.look, this.drawn[i].look)) { this.drawn[i] = want; continue; }
        try {
          await this.pad.light(i, want.look);
          this.stale.delete(i);
          this.drawn[i] = want;
        } catch (error) {
          this.note(`Light ${i + 1}: ${error.message}`);
          this.stale.add(i);
          setTimeout(() => this.draw(), 2000).unref?.();
          return void (this.dirty = false);
        }
      }
    }
  }

  key(id, action) {
    const slot = /^rex\.agent\.([1-6])$/.exec(id)?.[1] - 1;
    if (slot >= 0) return this.agentKey(slot, action);
    if (id === 'rex.next') return this.star(action);
    if (action !== 'press') return undefined;
    if (id === 'rex.next.now') return this.next();
    if (id === 'rex.accept') return this.accept();
    return undefined;
  }

  // Tap for the next waiting pane, hold to see which session is on which key.
  star(action) {
    clearTimeout(this.peekTimer);
    if (action === 'press') {
      this.starDown = true;
      this.peekTimer = setTimeout(() => this.#peek(), PEEK_AFTER);
      return undefined;
    }
    if (action !== 'release' || !this.starDown) return undefined;
    this.starDown = false;
    if (!this.peeking) return this.next();
    this.#unpeek();
    return undefined;
  }

  #peek() {
    this.#unpeek();
    this.peeking = true;
    if (!this.config.legend) return;
    this.closeLegend = () => {};
    this.#legend();
    this.closeLegend = this.openLegend();
  }

  #unpeek() {
    this.peeking = false;
    this.closeLegend?.();
    this.closeLegend = null;
  }

  // Tap to jump, hold to pin.
  agentKey(slot, action) {
    if (action === 'press') {
      clearTimeout(this.held.get(slot)?.timer);
      const hold = { shown: this.drawn[slot] };
      hold.timer = setTimeout(() => { hold.done = true; void this.pin(slot); }, this.config.holdMs);
      this.held.set(slot, hold);
      return undefined;
    }
    const hold = this.held.get(slot);
    if (action !== 'release' || !hold) return undefined;
    clearTimeout(hold.timer);
    this.held.delete(slot);
    return hold.done ? undefined : this.press(hold.shown);
  }

  // A quick second tap on the same key waits for the first, so it steps on from where that landed.
  // A double tap inside the session on screen is one step, or two tabs would just swap back.
  // A tap on another key takes over at once.
  press(shown) {
    const same = this.running?.key === shown.key ? this.running.done : null;
    if (!same) this.epoch++;
    const epoch = this.epoch;
    const run = { key: shown.key, at: Date.now() };
    const last = this.lastRun;
    this.lastRun = run;
    run.done = (async () => {
      if (same) await same;
      if (epoch !== this.epoch) return false;
      if (last?.stepped && last.key === run.key && run.at - last.at < DOUBLE_TAP) return true;
      return this.#press(shown, run);
    })().finally(() => { if (this.running === run) this.running = null; });
    this.running = run;
    return run.done;
  }

  async #press(shown, run) {
    const session = shown.key && this.find(shown.key);
    if (!session) return false;
    const now = Date.now();
    const repeat = this.lastPress.key === session.key && now - this.lastPress.at < REPEAT_WINDOW;
    this.lastPress = { key: session.key, at: now };
    const mine = ++this.jump;
    this.jumping = true;
    try {
      // The once-a-second watcher can rule a session out. Only a match needs a fresh look.
      const at = this.onScreen === session.id ? await this.rex.screen() : { front: false };
      const onScreen = at.front && at.session === session.id;
      run.stepped = onScreen;
      if (onScreen && at.pane) session.focused = at.pane;
      const target = pressTarget({ session, shown, onScreen, repeat });
      if (!target || mine !== this.jump) return false;
      return await this.#go(session, target.pane, mine, onScreen ? at.pane : null);
    } catch (error) {
      return this.#failed(mine, error);
    } finally {
      if (mine === this.jump) this.jumping = false;
    }
  }

  async next() {
    this.epoch++;
    const mine = ++this.jump;
    this.jumping = true;
    try {
      const at = await this.rex.screen();
      const current = at.front ? at.pane : null;
      // The user is looking at this pane, so its finished work counts as opened.
      this.#see(this.sessions.flatMap((s) => s.panes).find((p) => p.id === current));
      const target = nextPane(this.sessions, current, this.seen);
      if (mine !== this.jump) return false;
      // Nothing is waiting: from another app, open Rex on the session it last showed.
      if (!target) {
        if (!at.front) await this.rex.openApp();
        return !at.front;
      }
      return await this.#go(target.session, target.pane, mine);
    } catch (error) {
      return this.#failed(mine, error);
    } finally {
      if (mine === this.jump) this.jumping = false;
    }
  }

  async #go(session, pane, mine, from = null) {
    let missing = '';
    let refocused = false;
    let tabMoves = 0;
    const tabOf = (id) => session.tabs.findIndex((t) => t.id === session.panes.find((p) => p.id === id)?.window);
    const tabsAway = (id) => (tabOf(id) < 0 || tabOf(pane) < 0 ? 0 : tabOf(pane) - tabOf(id));
    // Together, so the screen changes without waiting for another machine's answer.
    const move = from && tabsAway(from) ? this.rex.stepTabs(tabsAway(from)) : this.rex.showSession(session.id);
    await Promise.all([pane && this.rex.focusPane(session.host, session.id, pane), move]);
    const began = Date.now();
    for (const until = began + this.confirmFor; Date.now() < until && mine === this.jump;) {
      const at = await this.rex.screen();
      missing = [!at.front && 'Rex is not in front', at.session !== session.id && 'another session is showing', pane && at.pane !== pane && 'another pane has focus'].filter(Boolean).join(', ');
      if (!missing) {
        this.failedAt = 0;
        this.onScreen = session.id;
        this.front = true;
        this.#see(session.panes.find((p) => p.id === pane));
        this.draw();
        return true;
      }
      if (mine !== this.jump) break;
      if (missing === 'another pane has focus' && tabsAway(at.pane)) {
        if (tabMoves++ < 3) await this.rex.stepTabs(tabsAway(at.pane));
        else await sleep(50);
        continue;
      }
      // Rex can put its own last focus back while it brings a session up. Ask once more.
      if (missing === 'another pane has focus' && !refocused && Date.now() - began > this.confirmFor / 10) {
        refocused = true;
        await this.rex.focusPane(session.host, session.id, pane);
        continue;
      }
      await sleep(50);
    }
    return this.#failed(mine, new Error(missing || 'no answer in time'));
  }

  #see(pane) { if (pane?.state === 'done') this.seen.set(pane.id, pane.at); }

  #failed(mine, error) {
    if (mine !== this.jump) return false;
    this.failedAt = Date.now();
    this.log(`Jump failed: ${error.message}`);
    return false;
  }

  // Sends Enter only to the pane that is on screen right now. Anything uncertain drops the press.
  async accept() {
    if (this.jumping || this.accepting || Date.now() - this.failedAt < HOLD_BACK_AFTER_FAILURE) return false;
    this.accepting = true;
    const jump = this.jump;
    try {
      const before = await this.rex.screen();
      const session = before.front && this.sessions.find((s) => s.id === before.session);
      if (!session) return false;
      const { pane } = before;
      const after = await this.rex.screen();
      if (!pane || jump !== this.jump || !after.front || after.session !== session.id || after.pane !== pane) return false;
      await this.rex.sendEnter(session.host, session.id, pane);
      return true;
    } catch (error) {
      this.log(`Accept dropped: ${error.message}`);
      return false;
    } finally {
      this.accepting = false;
    }
  }

  async pin(slot) {
    try {
      const at = await this.rex.screen();
      const session = at.front && this.sessions.find((s) => s.id === at.session);
      if (!session) return;
      this.pins = togglePin(this.pins, slot, session);
      this.savePins(this.pins);
      if (this.pins[slot]) this.slots = this.slots.map((key, i) => (i === slot ? session.key : key === session.key ? null : key));
      await this.drawing;
      const added = Boolean(this.pins[slot]);
      for (const brightness of [1, 0]) {
        await this.pad.light(slot, { color: added ? 0xffffff : 0xff0033, brightness, effect: 1 });
        await sleep(120);
      }
    } catch (error) {
      this.log(`Pin: ${error.message}`);
    }
    this.stale.add(slot);
    this.assign();
  }
}
