import { execFileSync, spawnSync } from 'node:child_process';
import { existsSync, mkdirSync, rmSync, writeFileSync } from 'node:fs';
import { homedir } from 'node:os';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const LABEL = 'com.codex-micro-rex';
const PLIST = join(homedir(), 'Library/LaunchAgents', `${LABEL}.plist`);
export const LOG = join(homedir(), 'Library/Logs/codex-micro-rex.log');
const domain = `gui/${process.getuid()}`;
const xml = (s) => s.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;');

// Version managers put Node in a folder named after its version, which disappears on upgrade.
function stableNode() {
  const fixed = ['/opt/homebrew/opt/node/bin/node', '/usr/local/opt/node/bin/node'].filter(existsSync)
    .find((path) => { const [a, b] = execFileSync(path, ['--version'], { encoding: 'utf8' }).slice(1).split('.').map(Number); return a > 22 || (a === 22 && b >= 4); });
  return fixed ?? process.execPath;
}

export function install() {
  const rex = execFileSync('/usr/bin/which', ['rex'], { encoding: 'utf8' }).trim();
  const node = stableNode();
  const cli = fileURLToPath(new URL('./cli.mjs', import.meta.url));
  mkdirSync(dirname(PLIST), { recursive: true });
  writeFileSync(PLIST, `<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>Label</key><string>${LABEL}</string>
<key>ProgramArguments</key><array><string>${xml(node)}</string><string>${xml(cli)}</string><string>run</string></array>
<key>EnvironmentVariables</key><dict><key>PATH</key><string>${xml(dirname(rex))}:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin</string></dict>
<key>RunAtLoad</key><true/><key>KeepAlive</key><true/><key>ThrottleInterval</key><integer>10</integer>
<key>StandardOutPath</key><string>${xml(LOG)}</string><key>StandardErrorPath</key><string>${xml(LOG)}</string>
</dict></plist>
`);
  spawnSync('/bin/launchctl', ['bootout', `${domain}/${LABEL}`]);
  for (let i = 0; i < 10; i++) {
    if (spawnSync('/bin/launchctl', ['bootstrap', domain, PLIST]).status === 0) return { node, log: LOG };
    spawnSync('/bin/sleep', ['0.5']);
  }
  throw new Error('launchd did not accept the agent');
}

export function uninstall() {
  spawnSync('/bin/launchctl', ['bootout', `${domain}/${LABEL}`]);
  rmSync(PLIST, { force: true });
}
