import Foundation

/// The OverLap radio script (`radio/edgetx/SCRIPTS`, bundled in the app as `RadioScript`) and the radio's SD card,
/// mounted when the radio is plugged in as "USB Storage (SD)": finds the card, tells whether the script on it is the
/// app's, copies it.
public struct RadioScriptInstall: Sendable {
    /// The bundled `SCRIPTS` folder
    public let source: URL

    public init(source: URL) { self.source = source }

    public enum State: Equatable, Sendable { case missing, outdated, current }

    /// The script's files, relative to the card's root: `SCRIPTS/OLAP/…`, `SCRIPTS/TELEMETRY/olap.lua`
    public func files() -> [String] {
        let fm = FileManager.default
        guard let e = fm.enumerator(at: source, includingPropertiesForKeys: [.isRegularFileKey]) else { return [] }
        let root = source.resolvingSymlinksInPath().path
        var out: [String] = []
        for case let u as URL in e where u.pathExtension == "lua" {
            let p = u.resolvingSymlinksInPath().path
            guard p.hasPrefix(root + "/") else { continue }
            out.append("SCRIPTS/" + p.dropFirst(root.count + 1))
        }
        return out.sorted()
    }

    /// Mounted volumes that look like an EdgeTX SD card (a `RADIO` or `MODELS` folder)
    public static func cards(in volumes: [URL]? = nil) -> [URL] {
        let fm = FileManager.default
        let all = volumes ?? fm.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: [.skipHiddenVolumes]) ?? []
        return all.filter { v in
            ["RADIO", "MODELS"].contains { isDir(v.appendingPathComponent($0)) }
        }
    }

    public func state(on card: URL) -> State {
        let names = files()
        let present = names.filter { FileManager.default.fileExists(atPath: card.appendingPathComponent($0).path) }
        if present.isEmpty { return .missing }
        guard present.count == names.count else { return .outdated }
        for n in names {
            let a = try? Data(contentsOf: source.deletingLastPathComponent().appendingPathComponent(n))
            let b = try? Data(contentsOf: card.appendingPathComponent(n))
            if a == nil || a != b { return .outdated }
        }
        return .current
    }

    /// Copies the script's files, replacing older ones (`names.txt`, the quad's saved name, stays)
    public func install(on card: URL) throws {
        let fm = FileManager.default
        for n in files() {
            let to = card.appendingPathComponent(n)
            try fm.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
            if fm.fileExists(atPath: to.path) { try fm.removeItem(at: to) }
            try fm.copyItem(at: source.deletingLastPathComponent().appendingPathComponent(n), to: to)
        }
    }

    private static func isDir(_ u: URL) -> Bool {
        var d: ObjCBool = false
        return FileManager.default.fileExists(atPath: u.path, isDirectory: &d) && d.boolValue
    }
}
