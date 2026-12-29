import CoreMedia
import Foundation

/// An H.264 access unit in Annex-B form (start codes), as Screen Cast's FRAM carries it, turned into what
/// AVFoundation and VideoToolbox take: a format description from its SPS/PPS and AVCC (length-prefixed) NAL units.
public struct AnnexBUnit {
    public let nals: [Data]
    public init(_ data: Data) { nals = Self.split(data) }

    public static func type(_ nal: Data) -> UInt8 { nal.first.map { $0 & 0x1F } ?? 0 }
    public var sps: Data? { nals.first { Self.type($0) == 7 } }
    public var pps: Data? { nals.first { Self.type($0) == 8 } }
    public var isKey: Bool { nals.contains { Self.type($0) == 5 } }

    /// The NAL units without their start codes (3 or 4 bytes; the 4-byte one's leading zero is not kept)
    public static func split(_ d: Data) -> [Data] {
        let b = [UInt8](d)
        var starts: [(at: Int, len: Int)] = []
        var i = 0
        while i + 2 < b.count {
            if b[i] == 0, b[i + 1] == 0, b[i + 2] == 1 {
                let four = i > 0 && b[i - 1] == 0
                starts.append((four ? i - 1 : i, four ? 4 : 3))
                i += 3
            } else {
                i += 1
            }
        }
        return starts.indices.compactMap { k in
            let from = starts[k].at + starts[k].len
            let to = k + 1 < starts.count ? starts[k + 1].at : b.count
            return to > from ? Data(b[from..<to]) : nil
        }
    }

    /// The frame's slices and SEI as AVCC: 4-byte big-endian lengths (SPS, PPS and access unit delimiters left out)
    public var avcc: Data {
        var out = Data()
        for n in nals where ![7, 8, 9].contains(Self.type(n)) {
            out.appendBE(UInt32(n.count))
            out.append(n)
        }
        return out
    }

    public func formatDescription() -> CMVideoFormatDescription? {
        guard let sps, let pps else { return nil }
        var fd: CMFormatDescription?
        let status = sps.withUnsafeBytes { s in
            pps.withUnsafeBytes { p in
                let ptrs = [s.bindMemory(to: UInt8.self).baseAddress!, p.bindMemory(to: UInt8.self).baseAddress!]
                let sizes = [sps.count, pps.count]
                return CMVideoFormatDescriptionCreateFromH264ParameterSets(
                    allocator: kCFAllocatorDefault, parameterSetCount: 2, parameterSetPointers: ptrs,
                    parameterSetSizes: sizes, nalUnitHeaderLength: 4, formatDescriptionOut: &fd)
            }
        }
        return status == noErr ? fd : nil
    }

    /// A sample buffer of this unit at `pts`, marked not-sync unless it holds an IDR slice
    public func sampleBuffer(format: CMVideoFormatDescription, pts: CMTime) -> CMSampleBuffer? {
        let data = avcc
        guard !data.isEmpty else { return nil }
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: data.count,
                                                 blockAllocator: kCFAllocatorDefault, customBlockSource: nil,
                                                 offsetToData: 0, dataLength: data.count, flags: 0,
                                                 blockBufferOut: &block) == noErr, let block else { return nil }
        let copied = data.withUnsafeBytes {
            CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0,
                                          dataLength: data.count)
        }
        guard copied == noErr else { return nil }
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: pts, decodeTimeStamp: .invalid)
        var size = data.count
        var sb: CMSampleBuffer?
        guard CMSampleBufferCreateReady(allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: format,
                                        sampleCount: 1, sampleTimingEntryCount: 1, sampleTimingArray: &timing,
                                        sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &sb) == noErr,
              let sb else { return nil }
        if !isKey, let atts = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: true),
           CFArrayGetCount(atts) > 0 {
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(atts, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(dict, Unmanaged.passUnretained(kCMSampleAttachmentKey_NotSync).toOpaque(),
                                 Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        return sb
    }
}
