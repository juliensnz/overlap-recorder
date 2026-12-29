import Foundation
import IOKit
import IOUSBHost

struct GoggleUSBError: Error, CustomStringConvertible, Equatable {
    var description: String
    init(_ s: String) { description = s }
}

/// One of tinkerglass' USB interfaces on the goggles, claimed: whole transfers in and out. Blocking.
protocol GoggleUSBPipe: AnyObject {
    /// The next transfer. `timeout` 0: waits until `close`
    func read(timeout: Double) throws -> Data
    func write(_ d: Data) throws
    /// Ends a read under way and gives the interface back
    func close()
}

/// The goggles on USB, as `GoggleUSBTransport` needs them (the tests have their own)
protocol GoggleUSBPort {
    /// The class ff / subclass 54 interfaces' protocol numbers, in interface order; empty when they have none.
    /// Throws with no goggles plugged in.
    func interfaces() throws -> [UInt8]
    /// Claims the interface at `index` of `interfaces()`
    func open(_ index: Int) throws -> GoggleUSBPipe
}

/// The real ones, through Apple's IOUSBHost: only tinkerglass' own interfaces are opened, never DJI's or ADB's.
final class HostUSBPort: GoggleUSBPort {
    static let vendor = 0x2CA3, product = 0x0020

    private struct Found { var service: io_service_t; var number: Int; var proto: UInt8 }

    func interfaces() throws -> [UInt8] {
        let f = try found()
        f.forEach { IOObjectRelease($0.service) }
        return f.map(\.proto)
    }

    func open(_ index: Int) throws -> GoggleUSBPipe {
        let f = try found()
        defer { f.forEach { IOObjectRelease($0.service) } }
        guard f.indices.contains(index) else { throw GoggleUSBError("the goggles left USB") }
        return try HostUSBPipe(service: f[index].service)
    }

    private func found() throws -> [Found] {
        guard Self.exists("IOUSBHostDevice") else { throw GoggleUSBError("no goggles on USB") }
        var out: [Found] = []
        for s in Self.services("IOUSBHostInterface") {
            if Self.number(s, "idVendor") == Self.vendor, Self.number(s, "idProduct") == Self.product,
               Self.number(s, "bInterfaceClass") == 0xFF, Self.number(s, "bInterfaceSubClass") == 0x54,
               let n = Self.number(s, "bInterfaceNumber"), let p = Self.number(s, "bInterfaceProtocol") {
                out.append(Found(service: s, number: n, proto: UInt8(truncatingIfNeeded: p)))
            } else { IOObjectRelease(s) }
        }
        return out.sorted { $0.number < $1.number }
    }

    private static func exists(_ cls: String) -> Bool {
        let all = services(cls)
        defer { all.forEach { IOObjectRelease($0) } }
        return all.contains { number($0, "idVendor") == vendor && number($0, "idProduct") == product }
    }

    private static func services(_ cls: String) -> [io_service_t] {
        var it: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching(cls), &it) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(it) }
        var out: [io_service_t] = []
        while case let s = IOIteratorNext(it), s != 0 { out.append(s) }
        return out
    }

    private static func number(_ s: io_service_t, _ key: String) -> Int? {
        (IORegistryEntryCreateCFProperty(s, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? NSNumber)?.intValue
    }
}

private final class HostUSBPipe: GoggleUSBPipe {
    /// A whole stream frame, rounded up to 512-byte packets, and one more
    static let readSize = ((GoggleControl.headerSize + GoggleControl.maxPayload + 511) / 512 + 1) * 512
    /// With nothing serving the interface (mods stopped) a write never completes
    static let writeTimeout = 2.0

    private let interface: IOUSBHostInterface
    private let input: IOUSBHostPipe, output: IOUSBHostPipe
    private let packet: Int
    private let buffer = NSMutableData(length: HostUSBPipe.readSize)!
    private let lock = NSLock()
    private var closed = false

    init(service: io_service_t) throws {
        do {
            interface = try IOUSBHostInterface(__ioService: service, options: [], queue: nil, interestHandler: nil)
        } catch { throw GoggleUSBError("the goggles' USB link is in use by another program") }
        var ends: [(address: Int, size: Int)] = []
        let config = interface.configurationDescriptor, desc = interface.interfaceDescriptor
        var at: UnsafePointer<IOUSBDescriptorHeader>?
        while let e = IOUSBGetNextEndpointDescriptor(config, desc, at) {
            if e.pointee.bmAttributes & 3 == 2 { ends.append((Int(e.pointee.bEndpointAddress), Int(e.pointee.wMaxPacketSize))) }
            at = UnsafeRawPointer(e).assumingMemoryBound(to: IOUSBDescriptorHeader.self)
        }
        guard let i = ends.first(where: { $0.address & 0x80 != 0 }), let o = ends.first(where: { $0.address & 0x80 == 0 }) else {
            interface.destroy()
            throw GoggleUSBError("the goggles' USB link has no endpoints")
        }
        packet = max(o.size, 1)
        do {
            input = try interface.copyPipe(withAddress: i.address)
            output = try interface.copyPipe(withAddress: o.address)
        } catch {
            interface.destroy()
            throw GoggleUSBError("can't open the goggles' USB link: \(error.localizedDescription)")
        }
    }

    private var isClosed: Bool { lock.withLock { closed } }

    func read(timeout: Double) throws -> Data {
        if isClosed { throw GoggleUSBError("closed") }
        var n = 0
        do { try input.__sendIORequest(with: buffer, bytesTransferred: &n, completionTimeout: timeout) } catch {
            throw GoggleUSBError("USB read: \(error.localizedDescription)")
        }
        return Data(bytes: buffer.bytes, count: n)
    }

    func write(_ d: Data) throws {
        if isClosed { throw GoggleUSBError("closed") }
        do {
            var n = 0
            try output.__sendIORequest(with: NSMutableData(data: d), bytesTransferred: &n, completionTimeout: Self.writeTimeout)
            // a transfer that fills its last packet ends with an empty one
            if d.count % packet == 0 { try output.__sendIORequest(with: nil, bytesTransferred: &n, completionTimeout: Self.writeTimeout) }
        } catch { throw GoggleUSBError("USB write: \(error.localizedDescription)") }
    }

    func close() {
        let first = lock.withLock { () -> Bool in defer { closed = true }; return !closed }
        guard first else { return }
        // waits for the read under way to come back
        try? input.__abort(with: .synchronous)
        try? output.__abort(with: .synchronous)
        interface.destroy()
    }
}
