// The pad layers, in Input's format. Bottom row: the wide mic key counts as two positions.
const k = (keycode) => ({ keycode });
const step = (keycode, actionType) => ({ keycode, delay: 0, actionType });
const chord = (mods, key) => [
  ...mods.map((m) => step(m, 1)), step(key, 1), step(key, 0), ...[...mods].reverse().map((m) => step(m, 0)),
];
const api = (id, name, target) => ({ id, name, color: null, type: 'API', payload: { id: target } });
// Function keys alone are popular as global shortcuts, so these come with three modifiers.
const spare = (id, name, key) => ({ id, name, color: null, keyInputs: chord(['KC_LCTL', 'KC_LALT', 'KC_LSFT'], key) });
const COLOR = '#FF6D00';
// Held for as long as the key is, so push-to-talk works.
const dictate = (id, keys) => ({ id, name: 'Dictate', color: null, keyInputs: keys.map((c) => step(c, 1)) });

export function rexLayer({ dictationKeys }) {
  return {
    id: 1, name: 'Rex', description: 'Rex sessions', os: [0], keyboardLayoutTypes: ['universal'], devices: ['codex_micro'],
    layer: {
      id: 0, name: 'Rex', color: COLOR, os: 0,
      lights: { backlight: { effect: 0 }, underglow: { effect: 1, color: 0xff6d00, brightness: 0.4 } },
      layout: {
        base: [
          [k('SA_1'), k('SA_2')],
          [k('SA_3'), k('SA_4'), k('SA_5'), k('SA_6')],
          [k('SA_7'), k('SA_8'), k('KC_ESC'), k('KA_1')],
          [k('KA_2'), k('KC_NONE'), k('KC_ENT')],
        ],
        // Counterclockwise, clockwise, press. Bound to scrolling in rex/bindings.lua.
        encoders: [[k('KA_4'), k('KA_5'), k('KA_6')]],
        joystick: { type: 'RADIAL', sectors: [
          { k: 'KA_3', a1: 0.625, a2: 0.875 }, // up
          { k: 'KA_8', a1: 0.875, a2: 0.125 }, // right
          { k: 'KA_9', a1: 0.125, a2: 0.375 }, // down
          { k: 'KA_7', a1: 0.375, a2: 0.625 }, // left
        ] },
      },
    },
    actions: [
      { id: 1, name: 'New Tab', color: null, keyInputs: chord(['KC_LGUI'], 'KC_T') },
      dictate(2, dictationKeys),
      spare(4, 'Scroll Up', 'KC_F13'), spare(5, 'Scroll Down', 'KC_F16'), spare(6, 'Latest', 'KC_F17'),
      spare(3, 'Pane Up', 'KC_UP'), spare(7, 'Pane Left', 'KC_LEFT'), spare(8, 'Pane Right', 'KC_RGHT'), spare(9, 'Pane Down', 'KC_DOWN'),
    ],
    actionGroups: [{ id: 1, name: 'Rex', color: COLOR, actionIds: [1, 2, 3, 4, 5, 6, 7, 8, 9] }],
    multiactions: [], multiactionGroups: [],
    smartActions: [
      ...[1, 2, 3, 4, 5, 6].map((i) => api(i, `Session ${i}`, `rex.agent.${i}`)),
      api(7, 'Next Needing Me', 'rex.next'), api(8, 'Accept', 'rex.accept'),
    ],
    smartActionGroups: [{ id: 1, name: 'Rex', color: COLOR, actionIds: [1, 2, 3, 4, 5, 6, 7, 8] }],
  };
}

// Everything except the stick's "Next Needing Me" works when the bridge is stopped.
export function generalLayer({ dictationKeys, apps }) {
  const color = '#00B8A9';
  const keys = Array.from({ length: 6 }, (_, i) => k(apps[i] ? `SA_${i + 1}` : 'KC_NONE'));
  const once = (keycode) => ({ keycode, delay: 0, actionType: 1 });
  const smart = apps.slice(0, 6).map((path, i) => {
    const name = path.split('/').pop().replace(/\.app$/, '');
    return { id: i + 1, name, color: null, type: 'APP_STEP', payload: { name, path } };
  });
  smart.push(api(7, 'Next Needing Me', 'rex.next.now'));
  return {
    id: 1, name: 'General', description: 'Apps, clipboard and media', os: [0], keyboardLayoutTypes: ['universal'], devices: ['codex_micro'],
    layer: {
      id: 0, name: 'General', color, os: 0,
      lights: { backlight: { effect: 1, color: 0xffffff, brightness: 0.25 }, underglow: { effect: 1, color: 0x00b8a9, brightness: 0.4 } },
      layout: {
        base: [keys.slice(0, 2), keys.slice(2), [k('KM_1'), k('KA_3'), k('KC_ESC'), k('KA_4')], [k('KA_5'), k('KC_NONE'), k('KC_ENT')]],
        encoders: [[k('KC_VOLU'), k('KC_VOLD'), k('KC_MUTE')]],
        joystick: { type: 'RADIAL', sectors: [
          { k: 'SA_7', a1: 0.625, a2: 0.875 }, // up
          { k: 'KA_7', a1: 0.875, a2: 0.125 }, // right
          { k: 'KA_6', a1: 0.125, a2: 0.375 }, // down
          { k: 'KA_8', a1: 0.375, a2: 0.625 }, // left
        ] },
      },
    },
    actions: [
      { id: 1, name: 'Copy', color: null, keyInputs: chord(['KC_LGUI'], 'KC_C') },
      { id: 2, name: 'Paste', color: null, keyInputs: chord(['KC_LGUI'], 'KC_V') },
      { id: 3, name: 'Submit', color: null, keyInputs: chord(['KC_LGUI'], 'KC_ENT') },
      { id: 4, name: 'New Tab', color: null, keyInputs: chord(['KC_LGUI'], 'KC_T') },
      dictate(5, dictationKeys),
      { id: 6, name: 'Copy Screen Area', color: null, keyInputs: chord(['KC_LCTL', 'KC_LSFT', 'KC_LGUI'], 'KC_4') },
      { id: 7, name: 'Next Window', color: null, keyInputs: chord(['KC_LGUI'], 'KC_GRV') },
      { id: 8, name: 'Previous Window', color: null, keyInputs: chord(['KC_LSFT', 'KC_LGUI'], 'KC_GRV') },
    ],
    actionGroups: [{ id: 1, name: 'General', color, actionIds: [1, 2, 3, 4, 5, 6, 7, 8] }],
    multiactions: [{ id: 1, name: 'Copy / Paste', color: null, tap: once('KA_1'), onHold: once('KC_NONE'), doubleTap: once('KA_2'), tapHold: once('KC_NONE'), tappingTerms: 250 }],
    multiactionGroups: [{ id: 1, name: 'General', color, actionIds: [1] }],
    smartActions: smart,
    smartActionGroups: [{ id: 1, name: 'General', color, actionIds: smart.map((s) => s.id) }],
  };
}
