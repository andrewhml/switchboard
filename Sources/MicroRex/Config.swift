import Foundation

public struct Config: Decodable {
    var hosts: [String] = []
    var holdMs = 800
    var legend: String? = "bottom-right"
    var layers: [String: Int] = [:]
    var dictationKeys = ["KC_LCTL", "KC_LALT", "KC_SPC"]
    var apps: [String] = []

    enum CodingKeys: CodingKey { case hosts, holdMs, legend, layers, dictationKeys, apps }

    init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        hosts = try c.decodeIfPresent([String].self, forKey: .hosts) ?? hosts
        holdMs = try c.decodeIfPresent(Int.self, forKey: .holdMs) ?? holdMs
        layers = try c.decodeIfPresent([String: Int].self, forKey: .layers) ?? layers
        dictationKeys = try c.decodeIfPresent([String].self, forKey: .dictationKeys) ?? dictationKeys
        apps = try c.decodeIfPresent([String].self, forKey: .apps) ?? apps
        // `false` turns the key map off.
        if c.contains(.legend) { legend = try? c.decode(String.self, forKey: .legend) }
    }

    static let home = FileManager.default.homeDirectoryForCurrentUser
    static let state = home.appending(path: ".local/state/codex-micro-rex")
    static let path = home.appending(path: ".config/codex-micro-rex/config.json")
    static let pinsPath = state.appending(path: "pins.json")

    public static func load() throws -> Config {
        try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
        guard let data = try? Data(contentsOf: path) else { return Config() }
        do { return try JSONDecoder().decode(Config.self, from: data) } catch {
            throw Problem("\(path.path) could not be read: \(error)")
        }
    }

    public static func loadPins() -> [Pin?] {
        let saved = (try? JSONDecoder().decode([Pin?].self, from: Data(contentsOf: pinsPath))) ?? []
        return (0..<slotCount).map { $0 < saved.count ? saved[$0] : nil }
    }

    public static func savePins(_ pins: [Pin?]) {
        try? JSONEncoder().encode(pins).write(to: pinsPath, options: .atomic)
    }
}

public struct Problem: LocalizedError {
    public let errorDescription: String?
    public init(_ text: String) { errorDescription = text }
}

public func log(_ text: String) {
    FileHandle.standardOutput.write(Data("\(Date().formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))) \(text)\n".utf8))
}
