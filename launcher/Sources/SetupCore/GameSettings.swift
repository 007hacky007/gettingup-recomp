import Foundation

public struct GameSettings: Codable, Equatable {
    public enum Prompts: String, Codable, CaseIterable { case automatic, playStation = "ps", xbox, keyboard }
    public struct Size: Codable, Hashable {
        public var width: Int, height: Int
        public init(_ width: Int, _ height: Int) { self.width = width; self.height = height }
    }

    public var fullscreen = true
    /// nil: the display's own.
    public var size: Size?
    public var upscaledTextures = true
    public var antialiasing = true
    public var subtitles = false
    public var cutsceneBars = false
    public var prompts = Prompts.automatic
    public var showFrameRate = false

    public init() {}

    /// Anything missing (an older file) or unreadable takes its default.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self), d = GameSettings()
        func get<T: Decodable>(_ k: CodingKeys, _ fallback: T) -> T { (try? c.decodeIfPresent(T.self, forKey: k)) ?? fallback }
        fullscreen = get(.fullscreen, d.fullscreen)
        size = (try? c.decodeIfPresent(Size.self, forKey: .size)) ?? nil
        upscaledTextures = get(.upscaledTextures, d.upscaledTextures)
        antialiasing = get(.antialiasing, d.antialiasing)
        subtitles = get(.subtitles, d.subtitles)
        cutsceneBars = get(.cutsceneBars, d.cutsceneBars)
        prompts = get(.prompts, d.prompts)
        showFrameRate = get(.showFrameRate, d.showFrameRate)
    }

    public static func load(_ url: URL) -> GameSettings {
        (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(GameSettings.self, from: $0) } ?? GameSettings()
    }
    public func save(_ url: URL) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? e.encode(self).write(to: url, options: .atomic)
    }

    static let windowSize = Size(1600, 900)

    /// The game's switches (README.md, "Settings").
    public func environment(textures: URL?) -> [String: String] {
        var e = ["GU_FULLSCREEN": fullscreen ? "desktop" : "window", "GU_AA": antialiasing ? "1" : "0"]
        // A window the size of the display would be made fullscreen.
        if let s = size ?? (fullscreen ? nil : Self.windowSize) {
            e["GU_WIDTH"] = String(s.width)
            e["GU_HEIGHT"] = String(s.height)
        }
        if upscaledTextures, let textures { e["GU_TEXTURE_PACK"] = textures.path }
        if cutsceneBars { e["GU_CUTSCENE_BARS"] = "1" }
        if prompts != .automatic { e["GU_GLYPHS"] = prompts.rawValue }
        if subtitles { e["GU_VARS"] = "subtitles=true" }
        if showFrameRate { e["MTL_HUD_ENABLED"] = "1" }
        return e
    }
}

extension Places {
    /// The game, ready to be started, its output going to `gameLog`.
    public func gameProcess(_ settings: GameSettings) -> Process {
        let p = Process()
        p.executableURL = gameExecutable
        p.arguments = ["--game-dir", game.path]
        // GU_* set outside win: they are how one tries something.
        p.environment = settings.environment(textures: hasTextures ? textures : nil)
            .merging(ProcessInfo.processInfo.environment) { _, outer in outer }
        try? FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: gameLog.path, contents: nil)
        if let h = try? FileHandle(forWritingTo: gameLog) {
            p.standardOutput = h
            p.standardError = h
        }
        p.standardInput = FileHandle.nullDevice
        return p
    }
}
