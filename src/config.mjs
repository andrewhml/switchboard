import { existsSync, mkdirSync, readFileSync, renameSync, writeFileSync } from 'node:fs';
import { homedir } from 'node:os';
import { dirname, join } from 'node:path';

export const CONFIG_PATH = join(homedir(), '.config/codex-micro-rex/config.json');
const STATE = join(homedir(), '.local/state/codex-micro-rex');
const PINS_PATH = join(STATE, 'pins.json');
export const LEGEND_PATH = join(STATE, 'legend.json');
const DEFAULTS = { hosts: [], holdMs: 800, legend: 'bottom-right', layers: {}, dictationKeys: ['KC_LCTL', 'KC_LALT', 'KC_SPC'], apps: [] };

export function loadConfig() {
  const own = existsSync(CONFIG_PATH) ? JSON.parse(readFileSync(CONFIG_PATH, 'utf8')) : {};
  return { ...DEFAULTS, ...own };
}

export function loadPins(slots) {
  try {
    const pins = JSON.parse(readFileSync(PINS_PATH, 'utf8'));
    return Array.from({ length: slots }, (_, i) => pins[i] ?? null);
  } catch {
    return Array(slots).fill(null);
  }
}

function save(path, text) {
  mkdirSync(dirname(path), { recursive: true });
  writeFileSync(`${path}.tmp`, text);
  renameSync(`${path}.tmp`, path);
}

export const savePins = (pins) => save(PINS_PATH, JSON.stringify(pins, null, 2));
export const saveLegend = (legend) => save(LEGEND_PATH, JSON.stringify(legend));
