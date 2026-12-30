import Foundation

public enum Step: Int, CaseIterable, Sendable {
    case disc, files, check, translate, compile, finish

    public var title: String {
        switch self {
        case .disc: "Read the disc"
        case .files: "Unpack the game's files"
        case .check: "Check the version"
        case .translate: "Translate the game's code"
        case .compile: "Compile it for this Mac"
        case .finish: "Put the game together"
        }
    }

    /// Its share of the time all of them take, roughly.
    var share: Double {
        switch self {
        case .disc: 0.03
        case .files: 0.10
        case .check: 0.01
        case .translate: 0.15
        case .compile: 0.69
        case .finish: 0.02
        }
    }
}

/// `fraction` is of the step; nil while its length is not known.
public struct SetupStatus: Equatable, Sendable {
    public let step: Step
    public let fraction: Double?

    public init(step: Step, fraction: Double?) {
        self.step = step
        self.fraction = fraction
    }

    /// How much of the whole setup is done.
    public var overall: Double {
        Step.allCases.prefix { $0 != step }.reduce(0) { $0 + $1.share } + step.share * (fraction ?? 0)
    }
}

/// Makes the playable game from the player's own copy. Blocking: call it off the main thread.
public struct Setup {
    let places: Places
    let cancel: Cancellation
    let log: Log
    let report: (SetupStatus) -> Void
    let fm = FileManager.default

    public init(places: Places, cancel: Cancellation = Cancellation(), log: Log? = nil,
                report: @escaping (SetupStatus) -> Void = { _ in }) {
        self.places = places
        self.cancel = cancel
        self.log = log ?? Log(places.setupLog)
        self.report = report
    }

    /// `source`: the disc image, the disc itself (its folder), or an installed copy.
    public func install(from source: URL) throws {
        log.write("setting up from \(source.lastPathComponent)")
        try fm.createDirectory(at: places.data, withIntermediateDirectories: true)
        try? fm.removeItem(at: places.temporary)
        defer { try? fm.removeItem(at: places.temporary) }
        try fm.createDirectory(at: places.temporary, withIntermediateDirectories: true)
        let staged = places.temporary.appendingPathComponent("game")
        try gather(source, into: staged)
        report(SetupStatus(step: .check, fraction: nil))
        log.write("version: " + (try GameFiles.check(staged)))
        try cancel.check()
        // Everything before this left an installed game alone.
        try? fm.removeItem(at: places.stamp)
        try? fm.removeItem(at: places.temporary.appendingPathComponent("disc"))  // 2 GB, no longer needed
        if fm.fileExists(atPath: places.game.path) { try fm.removeItem(at: places.game) }
        try fm.moveItem(at: staged, to: places.game)
        try build()
    }

    // MARK: the game's files

    private func gather(_ source: URL, into staged: URL) throws {
        var isFolder: ObjCBool = false
        guard fm.fileExists(atPath: source.path, isDirectory: &isFolder) else { throw SetupError("\(source.lastPathComponent) is not there any more.") }
        if isFolder.boolValue {
            if let game = GameFiles.installed(in: source) { return try copyInstalled(game, into: staged) }
            guard GameFiles.child(source, "data1.cab") != nil else {
                throw SetupError("\(source.lastPathComponent) holds neither the game's disc nor an installed copy of it.")
            }
            return try unpack(disc: source, into: staged)
        }
        report(SetupStatus(step: .disc, fraction: nil))
        let tar = "/usr/bin/tar"  // libarchive: reads ISO 9660
        var names: [String] = []
        guard try Command(tar, ["-tf", source.path]).run(cancel, line: { names.append($0) }) == 0 else {
            throw SetupError("\(source.lastPathComponent) cannot be read as a disc image (.iso).")
        }
        let wanted = Self.discFiles(names)
        guard wanted.contains(where: { $0.lowercased().hasSuffix("data1.cab") }),
              wanted.contains(where: { $0.lowercased().hasSuffix("megucup.dat") }) else {
            throw SetupError("\(source.lastPathComponent) is not the PC disc of Marc Ecko's Getting Up.")
        }
        let disc = places.temporary.appendingPathComponent("disc")
        try fm.createDirectory(at: disc, withIntermediateDirectories: true)
        try Command(tar, ["-xf", source.path, "-C", disc.path] + wanted).require("Reading the disc image", cancel, log)
        try unpack(disc: disc, into: staged)
    }

    /// The installer's archive and the game's executable, which the disc carries under another name.
    static func discFiles(_ names: [String]) -> [String] {
        names.filter {
            let n = $0.lowercased().replacingOccurrences(of: "./", with: "")
            return n == "megucup.dat" || n == "gettingup.ico" || n.range(of: #"^data\d+\.(cab|hdr)$"#, options: .regularExpression) != nil
        }
    }

    private func unpack(disc: URL, into staged: URL) throws {
        guard let cab = GameFiles.child(disc, "data1.cab"), let index = GameFiles.child(disc, "data1.hdr"),
              let exe = GameFiles.child(disc, "MEGUCUP.DAT") else {
            throw SetupError("This is not the PC disc of Marc Ecko's Getting Up.")
        }
        // Before anything parses it.
        let hash = try GameFiles.sha256(index)
        guard GameFiles.discIndexes.contains(hash) else {
            throw SetupError("This is a disc of the game this app does not know yet (data1.hdr \(hash.prefix(12))).")
        }
        report(SetupStatus(step: .files, fraction: nil))
        let unshield = places.tool("unshield")
        var total = 0
        try Command(unshield, ["l", cab.path]).require("Reading the installer's archive", cancel, log) {
            let words = $0.split(separator: " ")  // the last line: "20644 files"
            if words.count == 2, words[1] == "files", let n = Int(words[0]) { total = n }
        }
        let out = places.temporary.appendingPathComponent("cab")
        var done = 0
        try Command(unshield, ["-d", out.path, "x", cab.path]).require("Unpacking the game's files", cancel, log) {
            guard $0.contains("extracting:") else { return }
            done += 1
            if total > 0, done % 100 == 0 { report(SetupStatus(step: .files, fraction: min(1, Double(done) / Double(total)))) }
        }
        guard let game = GameFiles.installed(in: out) else { throw SetupError("The disc's archive does not hold the game's files.") }
        try fm.moveItem(at: game, to: staged)
        try settleNames(staged)
        try fm.copyItem(at: exe, to: staged.appendingPathComponent("_Bin/GettingUp.exe"))
        try? fm.removeItem(at: out)
    }

    private func copyInstalled(_ game: URL, into staged: URL) throws {
        report(SetupStatus(step: .files, fraction: nil))
        try fm.createDirectory(at: staged, withIntermediateDirectories: true)
        for name in ["_Bin", "engine"] {
            guard let from = GameFiles.child(game, name) else { continue }
            try cancel.check()
            try fm.copyItem(at: from, to: staged.appendingPathComponent(name))  // clones on the same disk
        }
        try settleNames(staged)
    }

    /// The two folders as the port spells them (the disc has "_bin"), writable, as one's own files.
    private func settleNames(_ game: URL) throws {
        for name in ["_Bin", "engine"] {
            guard let is_ = GameFiles.child(game, name) else { throw SetupError("The game's files have no \(name) folder.") }
            if is_.lastPathComponent != name {
                let between = game.appendingPathComponent(name + ".renaming")
                try fm.moveItem(at: is_, to: between)
                try fm.moveItem(at: between, to: game.appendingPathComponent(name))
            }
        }
        _ = try Command("/bin/chmod", ["-R", "u+rwX", game.path]).run(cancel)
    }

    // MARK: the game's code

    /// Translates, compiles and links the game's code. Compiled files are kept, so doing it again after an
    /// update of this app only does what changed.
    public func build() throws {
        try? fm.removeItem(at: places.stamp)
        guard CompilerTools.installed else { throw SetupError("Apple's command line tools are needed to compile the game.") }
        report(SetupStatus(step: .translate, fraction: nil))
        let generated = places.build.appendingPathComponent("generated"), objects = places.build.appendingPathComponent("objects")
        try? fm.removeItem(at: generated)
        for d in [generated, objects] { try fm.createDirectory(at: d, withIntermediateDirectories: true) }
        defer { try? fm.removeItem(at: generated) }  // 400 MB of source
        try Command(places.tool("recomp_lift"), try liftArguments(out: generated)).require("Translating the game's code", cancel, log)
        let sources = try fm.contentsOfDirectory(at: generated, includingPropertiesForKeys: [.fileSizeKey])
            .filter { $0.pathExtension == "cpp" } + [places.toolkit.appendingPathComponent("include/runtime/lifted_table.cpp")]
        let made = try compile(sources, include: [places.toolkit.appendingPathComponent("include"), generated], into: objects)
        report(SetupStatus(step: .finish, fraction: nil))
        try link(made)
        let keep = Set(made.map(\.lastPathComponent))
        for f in try fm.contentsOfDirectory(atPath: objects.path) where !keep.contains(f) {
            try? fm.removeItem(at: objects.appendingPathComponent(f))
        }
        try places.toolkitVersion.write(to: places.stamp, atomically: true, encoding: .utf8)
    }

    /// toolkit/modules lists what tools/lift.sh translates: "<file in _Bin> <symbols and manifest> [base]".
    private func liftArguments(out: URL) throws -> [String] {
        let list = try String(contentsOf: places.toolkit.appendingPathComponent("modules"), encoding: .utf8)
        var a: [String] = []
        for line in list.split(separator: "\n") {
            let w = line.split(separator: " ").map(String.init)
            guard w.count >= 2 else { continue }
            a += [a.isEmpty ? "--exe" : "--module", places.game.appendingPathComponent("_Bin/" + w[0]).path,
                  "--symbols", places.toolkit.appendingPathComponent("symbols/" + w[1]).path,
                  "--manifest", places.toolkit.appendingPathComponent("manifest/\(w[1]).manifest").path]
            if w.count > 2 { a += ["--base", w[2]] }
        }
        return a + ["--out", out.path]
    }

    func compile(_ sources: [URL], include: [URL], into objects: URL) throws -> [URL] {
        let flags = try String(contentsOf: places.toolkit.appendingPathComponent("cxxflags"), encoding: .utf8)
            .split(whereSeparator: \.isWhitespace).map(String.init)
        // What an object depends on besides its source: the flags, the headers, the compiler.
        var common = flags.joined(separator: " ")
        _ = try Command(CompilerTools.clang, ["--version"]).run(cancel) { common += "\n" + $0 }
        let headers = try fm.subpathsOfDirectory(atPath: include[0].path).filter { $0.hasSuffix(".h") }.sorted()
        for h in headers + [] { common += "\n" + (try GameFiles.sha256(include[0].appendingPathComponent(h))) }
        for h in try fm.contentsOfDirectory(atPath: include[1].path).filter({ $0.hasSuffix(".h") }).sorted() {
            common += "\n" + (try GameFiles.sha256(include[1].appendingPathComponent(h)))
        }
        let jobs = Self.compileJobs(cores: ProcessInfo.processInfo.activeProcessorCount, memory: ProcessInfo.processInfo.physicalMemory)
        log.write("compiling \(sources.count) files, \(jobs) at a time: \(flags.joined(separator: " "))")
        // Biggest first, so that the last ones are short.
        let order = sources.sorted { (try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0 > (try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0 }
        let lock = NSLock()
        var next = 0, made: [URL] = [], failure: Error?
        report(SetupStatus(step: .compile, fraction: 0))
        DispatchQueue.concurrentPerform(iterations: jobs) { _ in
            while true {
                let mine: URL? = lock.withLock {
                    guard failure == nil, !cancel.isCancelled, next < order.count else { return nil }
                    next += 1
                    return order[next - 1]
                }
                guard let source = mine else { return }
                do {
                    let key = Digest.of(common + "\n" + (try GameFiles.sha256(source)))
                    let object = objects.appendingPathComponent(source.deletingPathExtension().lastPathComponent + "-" + key + ".o")
                    if !fm.fileExists(atPath: object.path) {
                        let part = object.appendingPathExtension("part")
                        try Command(CompilerTools.clang, flags + include.flatMap { ["-I", $0.path] } + ["-c", source.path, "-o", part.path])
                            .require("Compiling \(source.lastPathComponent)", cancel, log)
                        try fm.moveItem(at: part, to: object)
                    }
                    // Reported under the lock: one call at a time, in order.
                    lock.withLock {
                        made.append(object)
                        report(SetupStatus(step: .compile, fraction: Double(made.count) / Double(order.count)))
                    }
                } catch {
                    lock.withLock { failure = failure ?? error }
                }
            }
        }
        try cancel.check()
        if let failure { throw failure }
        return made.sorted { $0.path < $1.path }
    }

    /// One compiler per core, but no more than fit: each can take 1.5 GB.
    static func compileJobs(cores: Int, memory: UInt64) -> Int {
        max(1, min(cores, Int(memory / (3 << 29)) - 1))
    }

    /// The game as an app of its own, so that macOS shows its name and icon and treats it as a game.
    private func link(_ objects: [URL]) throws {
        let app = places.temporary.appendingPathComponent("Getting Up.app"), contents = app.appendingPathComponent("Contents")
        try? fm.removeItem(at: app)
        try fm.createDirectory(at: contents.appendingPathComponent("MacOS"), withIntermediateDirectories: true)
        try fm.createDirectory(at: contents.appendingPathComponent("Resources"), withIntermediateDirectories: true)
        try fm.copyItem(at: places.frameworks, to: contents.appendingPathComponent("Frameworks"))
        let port = try fm.contentsOfDirectory(at: places.toolkit.appendingPathComponent("port"), includingPropertiesForKeys: nil).filter { $0.pathExtension == "o" }
        let libraries = try fm.contentsOfDirectory(at: places.frameworks, includingPropertiesForKeys: nil).filter { $0.pathExtension == "dylib" }
        // The 200-odd names go through a file: they would do on the command line, but the log stays readable.
        let list = places.temporary.appendingPathComponent("objects.txt")
        try fm.createDirectory(at: places.temporary, withIntermediateDirectories: true)
        try (objects + port).map(\.path).joined(separator: "\n").write(to: list, atomically: true, encoding: .utf8)
        let exe = contents.appendingPathComponent("MacOS/gettingup")
        try Command(CompilerTools.clang, ["-arch", "arm64", "-mmacosx-version-min=14.0", "-o", exe.path, "-Wl,-filelist," + list.path]
            + libraries.map(\.path) + ["-Wl,-rpath,@executable_path/../Frameworks"]).require("Linking the game", cancel, log)
        for (from, to) in [("game-Info.plist", "Info.plist"), ("AppIcon.icns", "Resources/AppIcon.icns")] {
            try fm.copyItem(at: places.toolkit.appendingPathComponent(from), to: contents.appendingPathComponent(to))
        }
        try Command("/usr/bin/codesign", ["--force", "--deep", "--sign", "-", app.path]).require("Signing the game", cancel, log)
        if fm.fileExists(atPath: places.gameApp.path) { try fm.removeItem(at: places.gameApp) }
        try fm.moveItem(at: app, to: places.gameApp)
        try? fm.removeItem(at: places.temporary)
    }

    // MARK: textures

    /// Upscales the game's textures. A run that is stopped goes on where it was the next time.
    public func upscale(progress: @escaping (_ done: Int, _ total: Int) -> Void) throws {
        try Command(places.tool("hdtex"), ["build", "--game", places.game.path, "--runner", places.tool("realesrgan-ncnn-vulkan").path,
                                           "--models", places.toolkit.appendingPathComponent("models").path, "--out", places.textures.path])
            .require("Upscaling the textures", cancel, log) {
                let w = $0.split(separator: " ")
                if w.count == 3, w[0] == "progress", let done = Int(w[1]), let total = Int(w[2]) { progress(done, total) }
            }
    }

    public func removeTextures() {
        for f in ["", ".part", ".part.idx", ".tmp"] { try? fm.removeItem(atPath: places.textures.path + f) }
    }
}
