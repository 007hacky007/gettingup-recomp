@preconcurrency import AppKit
import SetupCore

@MainActor
final class LauncherModel: ObservableObject {
    struct Failure: Identifiable {
        let id = UUID()
        let title: String, message: String
        var log: URL?
    }

    let places = Places.standard()
    @Published var state: InstallState
    @Published var progress: SetupStatus? { didSet { showInDock() } }            // while the game is being set up
    @Published var textures: (done: Int, total: Int)? { didSet { showInDock() } }  // while textures are being upscaled
    @Published var hasTextures: Bool
    @Published var hasPartTextures: Bool
    @Published var hasCompiler = CompilerTools.installed
    @Published var isPlaying = false
    @Published var failure: Failure?
    @Published var settings: GameSettings { didSet { if settings != oldValue { settings.save(places.settings) } } }

    private var setupCancel: Cancellation?
    private var texturesCancel: Cancellation?
    private var game: Process?

    init() {
        state = places.state
        hasTextures = places.hasTextures
        hasPartTextures = places.hasPartTextures
        settings = GameSettings.load(places.settings)
    }

    var isBusy: Bool { progress != nil || textures != nil }

    private let dock = DockProgress()
    private func showInDock() {
        dock.show(progress?.overall ?? textures.map { $0.total > 0 ? Double($0.done) / Double($0.total) : 0 })
    }

    func refresh() {
        hasCompiler = CompilerTools.installed
        if progress == nil { state = places.state }
        hasTextures = places.hasTextures
        hasPartTextures = places.hasPartTextures
    }

    // MARK: setting up

    func chooseSource() {
        let p = NSOpenPanel()
        p.message = "Choose the disc image (.iso) of the PC game, the disc itself, or a folder with the installed game."
        p.prompt = "Use This"
        p.canChooseDirectories = true
        p.canChooseFiles = true
        if p.runModal() == .OK, let url = p.url { install(url) }
    }

    func install(_ url: URL) { setUp(needing: DiskSpace.install) { try $0.install(from: url) } }
    func rebuild() { setUp(needing: 1_500_000_000) { try $0.build() } }

    private func setUp(needing bytes: Int64, _ work: @escaping @Sendable (Setup) throws -> Void) {
        guard !isBusy, !isPlaying else { return }
        guard hasRoom(bytes) else { return }
        let cancel = Cancellation(), places = places
        setupCancel = cancel
        progress = SetupStatus(step: .disc, fraction: nil)
        run("Setting up the game") {
            try work(Setup(places: places, cancel: cancel) { p in Task { @MainActor in if self.setupCancel === cancel { self.progress = p } } })
        } done: { error in
            self.setupCancel = nil
            self.progress = nil
            self.refresh()
            if let error { self.fail("The game could not be set up", error, self.places.setupLog) }
        }
    }
    func stopSetup() { setupCancel?.cancel() }

    // MARK: textures

    func upscale() {
        guard !isBusy, state != .nothing, hasRoom(DiskSpace.textures) else { return }
        let cancel = Cancellation(), places = places
        texturesCancel = cancel
        textures = (0, 0)
        run("Upscaling the textures") {
            try Setup(places: places, cancel: cancel, log: Log(places.texturesLog)).upscale { done, total in
                Task { @MainActor in if self.texturesCancel === cancel { self.textures = (done, total) } }
            }
        } done: { error in
            self.texturesCancel = nil
            self.textures = nil
            self.refresh()
            if let error { self.fail("The textures could not be upscaled", error, nil) }
        }
    }
    func stopTextures() { texturesCancel?.cancel() }
    func removeTextures() {
        Setup(places: places, log: Log(nil)).removeTextures()
        refresh()
    }

    // MARK: playing

    func play() {
        guard state == .ready, !isPlaying, progress == nil else { return }
        let p = places.gameProcess(settings)
        p.terminationHandler = { p in
            let bad = p.terminationReason == .uncaughtSignal || p.terminationStatus != 0
            Task { @MainActor in
                self.game = nil
                self.isPlaying = false
                NSApp.unhide(nil)
                NSApp.activate(ignoringOtherApps: true)
                if bad { self.failure = Failure(title: "The game stopped unexpectedly", message: "Its log says what happened last.", log: self.places.gameLog) }
            }
        }
        do {
            try p.run()
            game = p
            isPlaying = true
            NSApp.hide(nil)
        } catch { fail("The game could not be started", error, nil) }
    }

    /// Leaving the launcher stops its work; the game, once started, goes on without it.
    func quit() {
        stopSetup()
        stopTextures()
    }

    // MARK: -

    private func hasRoom(_ bytes: Int64) -> Bool {
        let free = DiskSpace.free(at: places.data)
        if free >= bytes { return true }
        let f = ByteCountFormatter()
        failure = Failure(title: "Not enough free space", message: "This needs about \(f.string(fromByteCount: bytes)); \(f.string(fromByteCount: free)) are free.")
        return false
    }
    private func fail(_ title: String, _ error: Error, _ log: URL?) {
        if error as? SetupError == .cancelled { return }
        failure = Failure(title: title, message: error.localizedDescription, log: log)
    }
    private func run(_ reason: String, _ work: @escaping @Sendable () throws -> Void, done: @escaping @MainActor (Error?) -> Void) {
        let activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: reason)
        DispatchQueue.global(qos: .userInitiated).async {
            var failed: Error?
            do { try work() } catch { failed = error }
            let result = failed
            Task { @MainActor in
                ProcessInfo.processInfo.endActivity(activity)
                done(result)
            }
        }
    }
}
