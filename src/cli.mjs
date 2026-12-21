#!/usr/bin/env node
import { Bridge } from './bridge.mjs';
import { LEGEND_PATH, loadConfig, loadPins, saveLegend, savePins } from './config.mjs';
import { install, uninstall } from './launchd.mjs';
import { generalLayer, rexLayer } from './layer.mjs';
import { Pad, connect, findPad, loadToken, saveToken } from './pad.mjs';
import { showLegend } from './rex.mjs';
import { SLOTS } from './rules.mjs';

const log = (text) => console.log(new Date().toISOString(), text);

const commands = {
  async pair() {
    const client = await connect();
    try {
      const token = loadToken();
      if (token && await client.authenticate(token).then(() => true, () => false)) return console.log('Already paired.');
      console.log('Approve the request in Input.');
      saveToken(await client.requestAuthorization());
      console.log('Paired.');
    } finally { await client.close(); }
  },
  async 'add-layer'() {
    const build = { rex: rexLayer, general: generalLayer }[process.argv[3]];
    if (!build) throw new Error('Usage: node src/cli.mjs add-layer rex|general');
    const token = loadToken();
    if (!token) throw new Error('Not paired yet. Run: node src/cli.mjs pair');
    const client = await connect();
    try {
      await client.authenticate(token);
      const pad = await findPad(client);
      if (!pad) throw new Error('No Codex Micro found. Connect it over USB and open Input.');
      await client.getDeviceInfo(pad.id);
      await client.addLayer({ deviceId: pad.id, profileIndex: 0, definition: build(loadConfig()) });
      console.log('Added the layer. Running this again adds a second copy.');
    } finally { await client.close(); }
  },
  async run() {
    const config = loadConfig();
    const bridge = new Bridge({ pad: new Pad(), config, pins: loadPins(SLOTS), savePins, saveLegend, openLegend: () => showLegend(LEGEND_PATH, config.legend), log });
    bridge.start();
    for (const signal of ['SIGINT', 'SIGTERM']) process.on(signal, () => void bridge.stop().finally(() => process.exit(0)));
  },
  async install() { const { node, log: path } = install(); console.log(`Started with ${node}. It also starts at login. Log: ${path}`); },
  async uninstall() { uninstall(); console.log('Stopped and removed from login.'); },
};

const command = commands[process.argv[2]];
if (!command) {
  console.error(`Usage: node src/cli.mjs ${Object.keys(commands).join('|')}`);
  process.exitCode = 2;
} else {
  command().catch((error) => { console.error(error.message); process.exitCode = 1; });
}
