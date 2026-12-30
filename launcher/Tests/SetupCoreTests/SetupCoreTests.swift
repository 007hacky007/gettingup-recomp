import XCTest
@testable import SetupCore

final class SetupCoreTests: XCTestCase {
    var dir: URL!
    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("gu-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    func places() -> Places { Places(toolkit: dir.appendingPathComponent("kit"), frameworks: dir.appendingPathComponent("fw"), data: dir.appendingPathComponent("data")) }

    func testDiscFilesArePickedWhateverTheirCase() {
        let names = [".", "Autorun.exe", "data1.cab", "data1.hdr", "DATA2.CAB", "engine32.cab", "MEGUCUP.DAT", "DirectX/data1.cab", "GettingUp.ico"]
        XCTAssertEqual(Setup.discFiles(names), ["data1.cab", "data1.hdr", "DATA2.CAB", "MEGUCUP.DAT", "GettingUp.ico"])
    }

    func testSomethingElseIsRefusedAndTheInstalledGameKept() throws {
        let p = places()
        let kept = p.game.appendingPathComponent("_Bin/GettingUp.exe")
        try FileManager.default.createDirectory(at: kept.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("mine".utf8).write(to: kept)
        let notes = dir.appendingPathComponent("notes.iso")
        try Data("not a disc".utf8).write(to: notes)
        XCTAssertThrowsError(try Setup(places: p).install(from: notes))
        let folder = dir.appendingPathComponent("empty")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        XCTAssertThrowsError(try Setup(places: p).install(from: folder))
        XCTAssertEqual(try String(contentsOf: kept, encoding: .utf8), "mine")
        XCTAssertFalse(FileManager.default.fileExists(atPath: p.temporary.path))
    }

    func testAnUnknownDiscIsRefusedBeforeItsArchiveIsParsed() throws {
        let disc = dir.appendingPathComponent("disc")
        try FileManager.default.createDirectory(at: disc, withIntermediateDirectories: true)
        for f in ["data1.cab", "data1.hdr", "MEGUCUP.DAT"] { try Data("x".utf8).write(to: disc.appendingPathComponent(f)) }
        // places() has no toolkit: reaching unshield would fail with another message.
        XCTAssertThrowsError(try Setup(places: places()).install(from: disc)) {
            XCTAssertTrue(($0 as! SetupError).message.contains("does not know"))
        }
    }

    func testCompilingReportsOneAtATimeAndInOrder() throws {
        let p = places(), toolkit = p.toolkit, sources = dir.appendingPathComponent("src"), objects = dir.appendingPathComponent("obj")
        for d in [toolkit, sources, objects] { try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true) }
        try Data("-O0 -std=gnu++20".utf8).write(to: toolkit.appendingPathComponent("cxxflags"))
        let files = try (0..<120).map { n -> URL in
            let f = sources.appendingPathComponent("s\(n).cpp")
            try Data("int f\(n)() { return \(n); }\n".utf8).write(to: f)
            return f
        }
        // The second time all is compiled already, and the reports come at once.
        for _ in 0..<2 {
            let lock = NSLock()
            var inside = 0, overlapped = false, seen: [Double] = []
            _ = try Setup(places: p, log: Log(nil)) { s in
                lock.withLock { inside += 1; overlapped = overlapped || inside > 1 }
                usleep(200)
                lock.withLock { inside -= 1; seen.append(s.fraction ?? -1) }
            }.compile(files, include: [sources, sources], into: objects)
            XCTAssertFalse(overlapped)
            XCTAssertEqual(seen, seen.sorted())
            XCTAssertEqual(seen.count, 121)
        }
    }

    func testTheLastLogIsKeptUntilThereIsSomethingToWrite() throws {
        let p = places()
        try FileManager.default.createDirectory(at: p.setupLog.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("last time".utf8).write(to: p.setupLog)
        let setup = Setup(places: p)
        XCTAssertEqual(try String(contentsOf: p.setupLog, encoding: .utf8), "last time")
        // A new attempt starts a new one, even if it fails at once.
        XCTAssertThrowsError(try setup.install(from: dir.appendingPathComponent("gone.iso")))
        XCTAssertEqual(try String(contentsOf: p.setupLog, encoding: .utf8), "setting up from gone.iso\n")
    }

    func testOverallProgressOnlyGrowsToOne() {
        let all = Step.allCases.flatMap { s in [nil, 0.5, 1].map { SetupStatus(step: s, fraction: $0).overall } }
        XCTAssertEqual(all, all.sorted())
        XCTAssertEqual(all.first!, 0)
        XCTAssertEqual(all.last!, 1, accuracy: 1e-9)
    }

    func testUnknownExecutableIsNamed() throws {
        let bin = dir.appendingPathComponent("g/_Bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        try Data("MZ".utf8).write(to: bin.appendingPathComponent("GettingUp.exe"))
        XCTAssertThrowsError(try GameFiles.check(dir.appendingPathComponent("g"))) {
            XCTAssertTrue(($0 as! SetupError).message.contains("another version"))
        }
        XCTAssertNil(GameFiles.peIdentity(bin.appendingPathComponent("GettingUp.exe")))
    }

    func testInstalledCopyIsFoundBelowTheChosenFolder() throws {
        let game = dir.appendingPathComponent("Steam/Getting Up")
        for d in ["_bin", "Engine"] { try FileManager.default.createDirectory(at: game.appendingPathComponent(d), withIntermediateDirectories: true) }
        XCTAssertNil(GameFiles.installed(in: dir))
        try Data().write(to: game.appendingPathComponent("_bin/gcore.dll"))
        XCTAssertEqual(GameFiles.installed(in: dir)?.lastPathComponent, "Getting Up")
    }

    func testCompileJobsFitTheMemory() {
        XCTAssertEqual(Setup.compileJobs(cores: 8, memory: 8 << 30), 4)
        XCTAssertEqual(Setup.compileJobs(cores: 10, memory: 32 << 30), 10)
        XCTAssertEqual(Setup.compileJobs(cores: 8, memory: 1 << 30), 1)
    }

    func testSettings() throws {
        var s = GameSettings()
        XCTAssertEqual(s.environment(textures: nil), ["GU_FULLSCREEN": "desktop", "GU_AA": "1"])
        s.fullscreen = false
        s.prompts = .playStation
        s.subtitles = true
        let e = s.environment(textures: URL(fileURLWithPath: "/t.pack"))
        XCTAssertEqual(e["GU_WIDTH"], "1600")  // never the whole display: that would be fullscreen
        XCTAssertEqual(e["GU_GLYPHS"], "ps")
        XCTAssertEqual(e["GU_TEXTURE_PACK"], "/t.pack")
        XCTAssertEqual(e["GU_VARS"], "subtitles=true")
        let f = dir.appendingPathComponent("s.json")
        s.save(f)
        XCTAssertEqual(GameSettings.load(f), s)
        try Data(#"{"fullscreen": false, "prompts": "no such"}"#.utf8).write(to: f)
        XCTAssertEqual(GameSettings.load(f).prompts, .automatic)
        XCTAssertFalse(GameSettings.load(f).fullscreen)
    }

    func testCancelStopsWhatRuns() {
        let cancel = Cancellation()
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.2) { cancel.cancel() }
        let start = Date()
        XCTAssertThrowsError(try Command("/bin/sleep", ["20"]).run(cancel)) { XCTAssertEqual($0 as? SetupError, .cancelled) }
        XCTAssertLessThan(Date().timeIntervalSince(start), 5)
        XCTAssertThrowsError(try Command("/usr/bin/true", []).run(cancel))
    }

    func testCommandHandsOverEveryLine() throws {
        var lines: [String] = []
        XCTAssertEqual(try Command("/bin/sh", ["-c", "echo a; echo b >&2; printf c; exit 3"]).run(Cancellation()) { lines.append($0) }, 3)
        XCTAssertEqual(lines, ["a", "b", "c"])
    }
}
