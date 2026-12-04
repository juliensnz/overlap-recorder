import AppKit
import AVFoundation
import Foundation
import Observation
import RecorderCore

/// A clip on the Mac: its file, what its sidecar says, and whether a phone took it.
struct ClipItem: Identifiable, Hashable {
    /// `freeFlight`: flown from the Mac's cockpit with no phone, sent to the phone like a race clip
    enum Kind: Hashable { case race, flight, manual, freeFlight }
    enum Delivery: Hashable {
        /// A phone linked it to its race
        case onPhone(Date)
        case waiting
        /// Not a race clip: no phone asks for it
        case staysOnMac
    }

    /// The file name without its extension, as the outbox knows it
    var id: String
    var url: URL
    var kind: Kind
    var code: String?
    var startDate: Date
    var duration: Double
    var size: Int64
    var channelMHz: Int?
    /// Race clock 0 in clip time, the code reads and the alignment's precision (s)
    var raceZero: Double?
    var reads: Int
    var precision: Double?
    var delivery: Delivery
}

/// The clips in the recordings folder (`<out>/session-*/*.mov` with their sidecar), newest first.
@Observable
@MainActor
final class ClipLibrary {
    enum Filter: Hashable, CaseIterable { case all, waiting, races, other }

    private(set) var clips: [ClipItem] = []
    var filter = Filter.all
    var selection: ClipItem.ID?
    @ObservationIgnored private var thumbnails: [String: NSImage] = [:]

    var shown: [ClipItem] {
        clips.filter {
            switch filter {
            case .all: true
            case .waiting: $0.delivery == .waiting
            case .races: $0.kind == .race
            case .other: $0.kind != .race
            }
        }
    }

    var selected: ClipItem? { clips.first { $0.id == selection } }

    /// Days, newest first, each with its clips
    var days: [(day: Date, clips: [ClipItem])] {
        let cal = Calendar.current
        let groups = Dictionary(grouping: shown) { cal.startOfDay(for: $0.startDate) }
        return groups.keys.sorted(by: >).map { ($0, groups[$0]!) }
    }

    func reload(root: URL) {
        let fm = FileManager.default
        let outbox = Dictionary(ClipOutbox(root: root).entries.map { ($0.info.id, $0.delivered) }, uniquingKeysWith: { a, _ in a })
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        var found: [ClipItem] = []
        let sessions = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        for s in sessions where s.lastPathComponent.hasPrefix("session-") {
            for f in (try? fm.contentsOfDirectory(at: s, includingPropertiesForKeys: [.fileSizeKey])) ?? [] where f.pathExtension == "mov" {
                let side = f.deletingPathExtension().appendingPathExtension("json")
                guard let d = try? Data(contentsOf: side), let sc = try? dec.decode(ClipSidecar.self, from: d) else { continue }
                let id = f.deletingPathExtension().lastPathComponent
                let kind: ClipItem.Kind = sc.kind == "manual" ? .manual : sc.kind == "freeFlight" ? .freeFlight
                    : sc.code == nil ? .flight : .race
                var delivery = ClipItem.Delivery.staysOnMac
                if kind.goesToPhone {
                    if case .some(.some(let at)) = outbox[id] { delivery = .onPhone(at) } else if outbox[id] != nil { delivery = .waiting }
                }
                let size = (try? f.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
                found.append(ClipItem(id: id, url: f, kind: kind, code: sc.code, startDate: sc.startDate, duration: sc.duration,
                                      size: size, channelMHz: sc.channelMHz, raceZero: sc.alignment?.origin,
                                      reads: sc.samples.count, precision: sc.alignment?.precision, delivery: delivery))
            }
        }
        clips = found.sorted { $0.startDate > $1.startDate }
        if selection == nil || selected == nil { selection = clips.first?.id }
    }

    /// A frame a second in, cached.
    func thumbnail(_ clip: ClipItem) async -> NSImage? {
        if let t = thumbnails[clip.id] { return t }
        let g = AVAssetImageGenerator(asset: AVURLAsset(url: clip.url))
        g.maximumSize = CGSize(width: 240, height: 180)
        g.appliesPreferredTrackTransform = true
        guard let cg = try? await g.image(at: CMTime(seconds: min(1, clip.duration / 2), preferredTimescale: 600)).image else { return nil }
        let img = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        thumbnails[clip.id] = img
        return img
    }
}

extension ClipItem.Kind {
    /// Race clips and the Mac's free flights: a phone asks for them
    var goesToPhone: Bool { self == .race || self == .freeFlight }
}
