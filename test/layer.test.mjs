import assert from 'node:assert/strict';
import { test } from 'node:test';
import { generalLayer, rexLayer } from '../src/layer.mjs';

test('every key in both layers points at something that exists', () => {
  const config = { dictationKeys: ['KC_LCTL', 'KC_SPC'], apps: ['/Applications/A.app', '/Applications/B.app'] };
  for (const layer of [rexLayer(config), generalLayer(config)]) {
    const has = { KA: layer.actions, KM: layer.multiactions, SA: layer.smartActions };
    const refs = JSON.stringify([layer.layer.layout, layer.multiactions]).match(/\b(KA|KM|SA)_\d+/g);
    for (const ref of refs) assert.ok(has[ref.slice(0, 2)].some((a) => a.id === Number(ref.slice(3))), `${layer.name} ${ref}`);
    for (const list of Object.values(has)) assert.equal(new Set(list.map((a) => a.id)).size, list.length);
  }
});
