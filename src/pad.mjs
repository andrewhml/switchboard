import { EventEmitter } from 'node:events';
import { spawnSync } from 'node:child_process';
import { InputClient } from '@worklouder/input-kit';

const ITEM = ['-s', 'codex-micro-rex', '-a', 'input-kit'];

export function loadToken() {
  const r = spawnSync('/usr/bin/security', ['find-generic-password', ...ITEM, '-w'], { encoding: 'utf8' });
  return r.status === 0 ? JSON.parse(Buffer.from(r.stdout.trim(), 'base64').toString()) : null;
}

// Sent over stdin so the token never shows up in the process list.
export function saveToken(token) {
  const value = Buffer.from(JSON.stringify(token)).toString('base64');
  spawnSync('/usr/bin/security', ['-i'], { input: `add-generic-password -U ${ITEM.join(' ')} -w ${value}\n` });
  if (!loadToken()) throw new Error('The pairing token could not be saved to the Keychain');
}

// Input listens on one loopback address, and which one has varied between versions.
export async function connect() {
  let last;
  for (const host of ['::1', '127.0.0.1']) {
    const client = new InputClient({ applicationName: 'Codex Micro Rex', host });
    client.on('transportError', () => {});
    client.on('protocolError', () => {});
    try { await client.connect(); return client; } catch (error) { last = error; await client.close().catch(() => {}); }
  }
  throw last;
}

export async function findPad(client) {
  return (await client.getDevices()).find((d) => d.deviceType === 'codex_micro') ?? null;
}

// Keeps a connection to the pad. Emits 'key' (identifier, action), 'connected',
// 'ready' (connected, or the layer changed) and 'gone'.
export class Pad extends EventEmitter {
  #client = null; #device = null; #layer; #timer; #delay = 2000; #stopped = false; #writes = [];

  start() { void this.#open(); }

  async stop() { this.#stopped = true; clearTimeout(this.#timer); await this.#client?.close().catch(() => {}); }

  get ready() { return this.#device !== null; }

  async #open() {
    const token = loadToken();
    if (!token) { this.emit('problem', 'Not paired yet. Run: node src/cli.mjs pair'); return this.#retry(); }
    try {
      const client = await connect();
      this.#client = client;
      client.on('disconnected', () => { if (this.#client === client) { this.#client = null; this.#lose(); this.#retry(); } });
      client.on('keyTriggered', (e) => this.emit('key', e.identifier, e.action));
      client.on('devicesUpdated', () => void this.#findDevice().catch((e) => this.emit('problem', e.message)));
      client.on('deviceInfoChanged', ({ deviceId, deviceInfo }) => {
        const layer = deviceInfo?.deviceStatus?.selectedLayerIndex;
        if (deviceId !== this.#device || layer === undefined || layer === this.#layer) return;
        this.#layer = layer;
        this.emit('ready');
      });
      await client.authenticate(token);
      await this.#findDevice();
      this.#delay = 2000;
    } catch (error) {
      this.emit('problem', `${error.code ?? error.name}: ${error.message}`);
      const client = this.#client;
      this.#client = null;
      this.#lose();
      await client?.close().catch(() => {});
      this.#retry();
    }
  }

  async #findDevice() {
    const client = this.#client;
    const found = client && await findPad(client);
    if (!found) return this.#lose();
    const info = await client.getDeviceInfo(found.id);
    if (client !== this.#client) return;
    this.#device = found.id;
    this.#layer = info?.deviceStatus?.selectedLayerIndex;
    this.emit('connected');
    this.emit('ready');
  }

  #lose() { if (this.#device !== null) { this.#device = null; this.emit('gone'); } }

  #retry() {
    if (this.#stopped) return;
    clearTimeout(this.#timer);
    this.#timer = setTimeout(() => void this.#open(), this.#delay);
    this.#delay = Math.min(this.#delay * 2, 30_000);
  }

  async selectLayer(layerIndex) {
    if (!this.ready || !this.#client) return;
    await this.#client.setActiveProfileLayer({ deviceId: this.#device, profileIndex: 0, layerIndex });
  }

  // The pad accepts 60 writes in 10 seconds over USB. Stay under it.
  async light(slot, look) {
    const now = Date.now();
    this.#writes = this.#writes.filter((t) => now - t < 10_000);
    if (this.#writes.length >= 50) await new Promise((r) => setTimeout(r, 10_000 - (now - this.#writes[0])));
    if (!this.ready || !this.#client) throw new Error('The pad is not connected');
    this.#writes.push(Date.now());
    await this.#client.setKeyLighting({ deviceId: this.#device, identifier: `rex.agent.${slot + 1}`, isRegex: false, speed: 0.35, ...look });
  }
}
