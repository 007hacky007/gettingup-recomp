import Foundation

public struct SetupError: Error, Equatable, LocalizedError {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
    public static let cancelled = SetupError("Stopped.")
}

/// Stops a job: the programs it runs get SIGTERM, and it throws `SetupError.cancelled`.
public final class Cancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var running: Set<Process> = []
    private var stopped = false

    public init() {}
    public var isCancelled: Bool { lock.withLock { stopped } }
    public func cancel() {
        let now = lock.withLock { () -> Set<Process> in
            stopped = true
            return running
        }
        now.forEach { $0.terminate() }
    }
    func check() throws { if isCancelled { throw SetupError.cancelled } }
    fileprivate func start(_ p: Process) throws {
        try lock.withLock {
            if stopped { throw SetupError.cancelled }
            try p.run()
            running.insert(p)
        }
    }
    fileprivate func finished(_ p: Process) { lock.withLock { _ = running.remove(p) } }
}

struct Command {
    let executable: URL
    let arguments: [String]
    var directory: URL?

    init(_ executable: URL, _ arguments: [String], in directory: URL? = nil) {
        self.executable = executable
        self.arguments = arguments
        self.directory = directory
    }
    init(_ path: String, _ arguments: [String], in directory: URL? = nil) {
        self.init(URL(fileURLWithPath: path), arguments, in: directory)
    }

    /// Runs to the end, handing each line of output (stdout and stderr together) to `line`.
    /// Returns the exit status; throws if it cannot start or was cancelled.
    func run(_ cancel: Cancellation, line: (String) -> Void = { _ in }) throws -> Int32 {
        let p = Process()
        p.executableURL = executable
        p.arguments = arguments
        p.currentDirectoryURL = directory
        p.standardInput = FileHandle.nullDevice
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        do { try cancel.start(p) } catch let e as SetupError { throw e } catch {
            throw SetupError("\(executable.lastPathComponent) could not be started: \(error.localizedDescription)")
        }
        defer { cancel.finished(p) }
        var rest = Data()
        while case let chunk = pipe.fileHandleForReading.availableData, !chunk.isEmpty {
            rest.append(chunk)
            while let nl = rest.firstIndex(where: { $0 == 10 || $0 == 13 }) {
                line(String(decoding: rest[rest.startIndex..<nl], as: UTF8.self))
                rest = Data(rest[rest.index(after: nl)...])
            }
        }
        if !rest.isEmpty { line(String(decoding: rest, as: UTF8.self)) }
        p.waitUntilExit()
        try cancel.check()
        return p.terminationReason == .exit ? p.terminationStatus : 128 + p.terminationStatus
    }

    /// Runs to the end; anything but status 0 is an error that says `what` failed.
    func require(_ what: String, _ cancel: Cancellation, _ log: Log, line: (String) -> Void = { _ in }) throws {
        log.write("$ " + ([executable.path] + arguments).joined(separator: " "))
        var tail: [String] = []
        let status = try run(cancel) {
            tail.append($0)
            if tail.count > 60 { tail.removeFirst() }
            line($0)
        }
        guard status != 0 else { return }
        tail.forEach(log.write)
        let reason = tail.last(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) ?? "no message"
        throw SetupError("\(what) failed (\(status)): \(reason)")
    }
}

/// A new log, replacing the last one at the first line written: until then that one is kept.
public final class Log: @unchecked Sendable {
    private let lock = NSLock()
    private var url: URL?
    private var handle: FileHandle?

    public init(_ url: URL?) { self.url = url }
    public func write(_ s: String) {
        lock.withLock {
            if let url {
                self.url = nil
                try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                FileManager.default.createFile(atPath: url.path, contents: nil)
                handle = try? FileHandle(forWritingTo: url)
            }
            try? handle?.write(contentsOf: Data((s + "\n").utf8))
        }
    }
}
