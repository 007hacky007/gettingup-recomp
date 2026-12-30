import CryptoKit
import Foundation

enum Digest {
    static func of(_ s: String) -> String {
        SHA256.hash(data: Data(s.utf8)).prefix(10).map { String(format: "%02x", $0) }.joined()
    }
}

/// Apple's compiler. Found with xcode-select and file checks only: on a Mac without the tools, /usr/bin/clang++
/// is a stand-in that opens Apple's installer.
public enum CompilerTools {
    static let clang = "/usr/bin/clang++"

    public static var installed: Bool {
        var dir = ""
        guard (try? Command("/usr/bin/xcode-select", ["-p"]).run(Cancellation(), line: { dir = $0 })) == 0, !dir.isEmpty else { return false }
        return ["/usr/bin/clang++", "/Toolchains/XcodeDefault.xctoolchain/usr/bin/clang++"]
            .contains { FileManager.default.fileExists(atPath: dir + $0) }
    }
    public static func startInstall() {
        _ = try? Command("/usr/bin/xcode-select", ["--install"]).run(Cancellation())
    }
}

public enum DiskSpace {
    /// At the peak: the disc's files, unpacked and packed, and the translated code.
    public static let install: Int64 = 8_000_000_000
    public static let textures: Int64 = 7_000_000_000

    public static func free(at url: URL) -> Int64 {
        var u = url
        while !FileManager.default.fileExists(atPath: u.path), u.path != "/" { u.deleteLastPathComponent() }
        return (try? u.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage) ?? 0
    }
}
