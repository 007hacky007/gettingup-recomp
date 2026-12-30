import Foundation
import SetupCore

/// The launcher; with arguments, the same work without a window:
///   "Getting Up" --install <disc image or folder> | --build | --textures | --play | --state
@main
enum Main {
    static func main() {
        let args = Array(CommandLine.arguments.dropFirst())
        guard let first = args.first, ["--install", "--build", "--textures", "--play", "--state"].contains(first) else {
            return LauncherApp.main()
        }
        setvbuf(stdout, nil, _IOLBF, 0)
        let places = Places.standard()
        var last = ""
        let setup = Setup(places: places) { p in
            let line = p.step.title + (p.fraction.map { " \(Int($0 * 20) * 5)%" } ?? "")
            if line != last { print(line) }
            last = line
        }
        do {
            switch first {
            case "--install":
                guard args.count == 2 else { throw SetupError("usage: --install <disc image or folder>") }
                try setup.install(from: URL(fileURLWithPath: args[1]))
            case "--build": try setup.build()
            case "--textures": try Setup(places: places, log: Log(places.texturesLog)).upscale { print("textures \($0) of \($1)") }
            case "--play":
                guard places.state == .ready else { throw SetupError("The game is not set up yet.") }
                let p = places.gameProcess(GameSettings.load(places.settings))
                try p.run()
                p.waitUntilExit()
                exit(p.terminationStatus)
            default: break
            }
            print("\(places.state)\(places.hasTextures ? ", upscaled textures" : "")")
        } catch {
            FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
            exit(1)
        }
    }
}
