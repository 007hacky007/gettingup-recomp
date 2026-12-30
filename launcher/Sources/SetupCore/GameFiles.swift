import CryptoKit
import Foundation

/// The builds of the game the translation's address tables (toolkit/symbols) fit.
public enum GameFiles {
    /// GettingUp.exe, by SHA-256. The disc's and Steam's differ in a few bytes, not in where the code is.
    public static let executables = [
        "e2f4aac494617d3136d64ae54af2cb294d92dfc24e30fcba8ff6ec8ba8ecc995": "PC DVD",
        "55e9e2cf87b862b044f9f1f6d36a2fdd27d28aff5efafd079d1ea5e566dfca81": "Steam",
    ]
    /// The installer archive's index (data1.hdr): what unshield parses, and the names it writes to.
    static let discIndexes: Set = ["59f161044ed6d418414b2fd8bd2cde47971940867c80676eb798ab05e653546b"]

    struct Module {
        let name: String, sha256: String, linked: UInt32, size: UInt32
        /// Known to be the same file in Steam's release (the port's author published its hash).
        var sameOnSteam = false
    }
    /// The DLLs that are translated with it: the PC DVD's. Steam's were linked at the same time and have the same
    /// size; where their hash is not known, that is what is checked. It tells versions apart, not tampering: such a
    /// copy is as trustworthy as where the player got it.
    static let modules = [
        Module(name: "GCore.dll", sha256: "dac63a65f201320679fd060c82858e244816b2a16ae64e68b0776b7e9fc368b6", linked: 0x43DA_D528, size: 0x536000, sameOnSteam: true),
        Module(name: "g_Rhapsody.sgl", sha256: "3cc4496c8d14d292a0e661585b2a007a7bd574522d7970421b67daf9246f107c", linked: 0x43DA_D5E9, size: 0x345000),
        Module(name: "GScript_Rhapsody.dll", sha256: "07ca7bb8ce55d6e73d319ddcc22c5e5bea02146ef55804bc8aeabebfe994e5ed", linked: 0x43DA_D61A, size: 0x26F000),
        Module(name: "msvcr71.dll", sha256: "8094af5ee310714caebccaeee7769ffb08048503ba478b879edfef5f1a24fefe", linked: 0x3E56_1EAC, size: 0x56000),
        Module(name: "msvcp71.dll", sha256: "df96156f6a548fd6fe5672918de5ae4509d3c810a57bffd2a91de45a3ed5b23b", linked: 0x3E77_EEBB, size: 0x7B000),
    ]

    static func sha256(_ url: URL) throws -> String {
        let f = try FileHandle(forReadingFrom: url)
        defer { try? f.close() }
        var h = SHA256()
        while let d = try f.read(upToCount: 1 << 20), !d.isEmpty { h.update(data: d) }
        return h.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func peIdentity(_ url: URL) -> (linked: UInt32, size: UInt32)? {
        guard let f = try? FileHandle(forReadingFrom: url), let d = try? f.read(upToCount: 4096), d.count >= 64 else { return nil }
        func u32(_ at: Int) -> UInt32? {
            at >= 0 && at + 4 <= d.count ? (0..<4).reduce(0) { $0 | UInt32(d[at + $1]) << (8 * UInt32($1)) } : nil
        }
        guard d[0] == 0x4D, d[1] == 0x5A, let pe = u32(0x3C).map(Int.init), u32(pe) == 0x4550,
              let linked = u32(pe + 8), let size = u32(pe + 24 + 56) else { return nil }
        return (linked, size)
    }

    /// Which release a folder with `_Bin` and `engine` holds; throws what is wrong with it.
    public static func check(_ game: URL) throws -> String {
        let bin = game.appendingPathComponent("_Bin"), fm = FileManager.default
        let exe = bin.appendingPathComponent("GettingUp.exe")
        guard fm.fileExists(atPath: exe.path) else { throw SetupError("GettingUp.exe is missing.") }
        let hash = try sha256(exe)
        guard let release = executables[hash] else {
            throw SetupError("This is another version of the game (GettingUp.exe \(hash.prefix(12))). The PC DVD and the Steam version work.")
        }
        for m in modules {
            let file = bin.appendingPathComponent(m.name)
            guard let id = peIdentity(file) else { throw SetupError("\(m.name) is missing or damaged.") }
            let same = release == "PC DVD" || m.sameOnSteam ? try sha256(file) == m.sha256 : id.linked == m.linked && id.size == m.size
            guard same else { throw SetupError("\(m.name) is changed or from another version of the game.") }
        }
        for name in ["textures", "Levels", "Movies", "Interfc", "default_pc.cfg"]
        where !fm.fileExists(atPath: game.appendingPathComponent("engine/" + name).path) {
            throw SetupError("The game's data is incomplete: engine/\(name) is missing.")
        }
        return release
    }

    /// An installed copy at or just below `folder`: the one that has _Bin/GCore.dll.
    static func installed(in folder: URL, depth: Int = 2) -> URL? {
        let fm = FileManager.default
        if let bin = child(folder, "_Bin"), child(bin, "GCore.dll") != nil, child(folder, "engine") != nil { return folder }
        guard depth > 0 else { return nil }
        let inside = (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey])) ?? []
        for d in inside.sorted(by: { $0.path < $1.path })
        where (try? d.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
            if let found = installed(in: d, depth: depth - 1) { return found }
        }
        return nil
    }

    /// The entry called `name`, whatever its case (discs and case-sensitive volumes).
    static func child(_ folder: URL, _ name: String) -> URL? {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.first { $0.lowercased() == name.lowercased() }.map { folder.appendingPathComponent($0) }
    }
}
