import Foundation

/// Where things are: the toolkit inside the app (no game code in it) and what is made from the
/// player's own copy, below Application Support.
public struct Places: Sendable {
    public let toolkit: URL
    public let frameworks: URL
    public let data: URL

    public init(toolkit: URL, frameworks: URL, data: URL) {
        self.toolkit = toolkit
        self.frameworks = frameworks
        self.data = data
    }

    /// The running app's. GU_LAUNCHER_DATA moves the data (tests).
    public static func standard() -> Places {
        let bundle = Bundle.main.bundleURL.appendingPathComponent("Contents")
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let data = ProcessInfo.processInfo.environment["GU_LAUNCHER_DATA"].map { URL(fileURLWithPath: $0) }
            ?? support.appendingPathComponent("Getting Up")
        return Places(toolkit: bundle.appendingPathComponent("Resources/toolkit"),
                      frameworks: bundle.appendingPathComponent("Frameworks"), data: data)
    }

    public var game: URL { data.appendingPathComponent("game") }
    public var build: URL { data.appendingPathComponent("build") }
    public var temporary: URL { data.appendingPathComponent("temporary") }
    public var gameApp: URL { data.appendingPathComponent("Getting Up.app") }
    public var gameExecutable: URL { gameApp.appendingPathComponent("Contents/MacOS/gettingup") }
    public var textures: URL { data.appendingPathComponent("textures.pack") }
    public var settings: URL { data.appendingPathComponent("settings.json") }
    public var stamp: URL { data.appendingPathComponent("engine.stamp") }
    public var setupLog: URL { logs.appendingPathComponent("setup.log") }
    public var texturesLog: URL { logs.appendingPathComponent("textures.log") }
    public var gameLog: URL { logs.appendingPathComponent("game.log") }
    var logs: URL { data.appendingPathComponent("logs") }

    func tool(_ name: String) -> URL { toolkit.appendingPathComponent("bin/" + name) }

    /// Changes with everything the engine is built from; written when the app is made.
    var toolkitVersion: String {
        (try? String(contentsOf: toolkit.appendingPathComponent("VERSION"), encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }
}

public enum InstallState: Equatable {
    case nothing          // no game yet
    case needsBuild       // the game's files are here, its code has to be translated (again)
    case ready
}

extension Places {
    public var state: InstallState {
        let fm = FileManager.default
        guard fm.fileExists(atPath: game.appendingPathComponent("_Bin/GettingUp.exe").path) else { return .nothing }
        let built = (try? String(contentsOf: stamp, encoding: .utf8)) ?? ""
        guard !built.isEmpty, built == toolkitVersion, fm.isExecutableFile(atPath: gameExecutable.path) else { return .needsBuild }
        return .ready
    }
    public var hasTextures: Bool { FileManager.default.fileExists(atPath: textures.path) }
    /// An upscaling run was stopped part of the way.
    public var hasPartTextures: Bool { FileManager.default.fileExists(atPath: textures.path + ".part") }
}
