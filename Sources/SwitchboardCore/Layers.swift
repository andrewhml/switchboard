import Foundation

// The pad layers, in Input's format. Bottom row: the wide mic key counts as two positions.
private typealias Object = [String: Any]

private func k(_ keycode: String) -> Object { ["keycode": keycode] }
private func step(_ keycode: String, down: Bool = true) -> Object { ["keycode": keycode, "delay": 0, "actionType": down ? 1 : 0] }
private func action(_ id: Int, _ name: String, _ inputs: [Object]) -> Object { ["id": id, "name": name, "color": NSNull(), "keyInputs": inputs] }
private func chord(_ id: Int, _ name: String, _ mods: [String], _ key: String) -> Object {
    action(id, name, mods.map { step($0) } + [step(key), step(key, down: false)] + mods.reversed().map { step($0, down: false) })
}
// Function keys alone are popular as global shortcuts, so these come with three modifiers.
private func spare(_ id: Int, _ name: String, _ key: String) -> Object { chord(id, name, ["KC_LCTL", "KC_LALT", "KC_LSFT"], key) }
// Held for as long as the key is, so push-to-talk works.
private func dictate(_ id: Int, _ keys: [String]) -> Object { action(id, "Dictate", keys.map { step($0) }) }
private func smart(_ id: Int, _ name: String, _ type: String, _ payload: Object) -> Object {
    ["id": id, "name": name, "color": NSNull(), "type": type, "payload": payload]
}
private func api(_ id: Int, _ name: String, _ target: String) -> Object { smart(id, name, "API", ["id": target]) }
private func stick(up: String, right: String, down: String, left: String) -> Object {
    ["type": "RADIAL", "sectors": [(up, 0.625, 0.875), (right, 0.875, 0.125), (down, 0.125, 0.375), (left, 0.375, 0.625)]
        .map { ["k": $0.0, "a1": $0.1, "a2": $0.2] as Object }]
}
private func group(_ name: String, _ color: String, _ items: [Object]) -> [Object] {
    items.isEmpty ? [] : [["id": 1, "name": name, "color": color, "actionIds": items.map { $0["id"]! }]]
}

private func definition(name: String, description: String, color: String, lights: Object, layout: Object,
                        actions: [Object], multiactions: [Object] = [], smartActions: [Object]) -> [String: Any] {
    [
        "id": 1, "name": name, "description": description, "os": [0], "keyboardLayoutTypes": ["universal"], "devices": ["codex_micro"],
        "layer": ["id": 0, "name": name, "color": color, "os": 0, "lights": lights, "layout": layout] as Object,
        "actions": actions, "actionGroups": group(name, color, actions),
        "multiactions": multiactions, "multiactionGroups": group(name, color, multiactions),
        "smartActions": smartActions, "smartActionGroups": group(name, color, smartActions),
    ]
}

func rexLayer(_ config: Config) -> [String: Any] {
    definition(
        name: "Rex", description: "Rex sessions", color: "#FF6D00",
        lights: ["backlight": ["effect": 0], "underglow": ["effect": 1, "color": 0xff6d00, "brightness": 0.4]],
        layout: [
            "base": [
                [k("SA_1"), k("SA_2")],
                [k("SA_3"), k("SA_4"), k("SA_5"), k("SA_6")],
                [k("SA_7"), k("SA_8"), k("KC_ESC"), k("KA_1")],
                [k("KA_2"), k("KC_NONE"), k("KC_ENT")],
            ],
            // Counterclockwise, clockwise, press. Bound to scrolling in rex/bindings.lua.
            "encoders": [[k("KA_4"), k("KA_5"), k("KA_6")]],
            "joystick": stick(up: "KA_3", right: "KA_8", down: "KA_9", left: "KA_7"),
        ],
        actions: [
            chord(1, "New Tab", ["KC_LGUI"], "KC_T"), dictate(2, config.dictationKeys), spare(3, "Pane Up", "KC_UP"),
            spare(4, "Scroll Up", "KC_F13"), spare(5, "Scroll Down", "KC_F16"), spare(6, "Latest", "KC_F17"),
            spare(7, "Pane Left", "KC_LEFT"), spare(8, "Pane Right", "KC_RGHT"), spare(9, "Pane Down", "KC_DOWN"),
        ],
        smartActions: (1...slotCount).map { api($0, "Session \($0)", "rex.agent.\($0)") }
            + [api(7, "Next Needing Me", "rex.next"), api(8, "Accept", "rex.accept")])
}

// Everything except the stick's "Next Needing Me" works when the bridge is stopped.
func generalLayer(_ config: Config) -> [String: Any] {
    let apps = config.apps.prefix(slotCount).enumerated().map { i, path in
        smart(i + 1, URL(filePath: path).deletingPathExtension().lastPathComponent, "APP_STEP",
              ["name": URL(filePath: path).deletingPathExtension().lastPathComponent, "path": path])
    }
    let keys = (0..<slotCount).map { k($0 < apps.count ? "SA_\($0 + 1)" : "KC_NONE") }
    return definition(
        name: "General", description: "Apps, clipboard and media", color: "#00B8A9",
        lights: ["backlight": ["effect": 1, "color": 0xffffff, "brightness": 0.25], "underglow": ["effect": 1, "color": 0x00b8a9, "brightness": 0.4]],
        layout: [
            "base": [
                Array(keys[..<2]), Array(keys[2...]),
                [k("KM_1"), k("KA_3"), k("KC_ESC"), k("KA_4")],
                [k("KA_5"), k("KC_NONE"), k("KC_ENT")],
            ],
            "encoders": [[k("KC_VOLU"), k("KC_VOLD"), k("KC_MUTE")]],
            "joystick": stick(up: "SA_7", right: "KA_7", down: "KA_6", left: "KA_8"),
        ],
        actions: [
            chord(1, "Copy", ["KC_LGUI"], "KC_C"), chord(2, "Paste", ["KC_LGUI"], "KC_V"),
            chord(3, "Submit", ["KC_LGUI"], "KC_ENT"), chord(4, "New Tab", ["KC_LGUI"], "KC_T"), dictate(5, config.dictationKeys),
            chord(6, "Copy Screen Area", ["KC_LCTL", "KC_LSFT", "KC_LGUI"], "KC_4"),
            chord(7, "Next Window", ["KC_LGUI"], "KC_GRV"), chord(8, "Previous Window", ["KC_LSFT", "KC_LGUI"], "KC_GRV"),
        ],
        multiactions: [["id": 1, "name": "Copy / Paste", "color": NSNull(), "tap": step("KA_1"), "onHold": step("KC_NONE"),
                        "doubleTap": step("KA_2"), "tapHold": step("KC_NONE"), "tappingTerms": 250]],
        smartActions: apps + [api(7, "Next Needing Me", "rex.next.now")])
}
