import Foundation
import CoreLocation

enum DrawError: String, LocalizedError {
    case gap = "Lost a Bluetooth frame. Please draw again."
    case invalidStatus = "Incomplete or unreadable QREG-2000 status. Reconnect and try again."
    case wrongBoard = "Expected a QREG-2000 board."
    case warming = "QREG-2000 isn’t ready. Wait a few seconds and try again."
    case rawMode = "Raw capture is active. Stop it before drawing."
    case health = "QREG-2000 reports a current health alarm. Check the board."
    case failedDraw = "A health check failed during this draw. Draw discarded. Try again."
    case stale = "QREG-2000 health counters stalled or reset. Reconnect and try again."
    case incomplete = "Expected 8,192 bytes."
    var errorDescription: String? { rawValue }
}

struct Batch {
    static let size = 8192
    private(set) var data = Data()
    private var next: UInt16?

    mutating func receive(_ frame: Data) throws -> Bool {
        guard frame.count > 2 else { throw DrawError.gap }
        let seq = frame.withUnsafeBytes { UInt16(littleEndian: $0.loadUnaligned(as: UInt16.self)) }
        guard next == nil || seq == next else { throw DrawError.gap }
        next = seq &+ 1
        data.append(contentsOf: frame.dropFirst(2).prefix(Self.size - data.count))
        return data.count == Self.size
    }

    struct Status: Decodable {
        let board: String
        let ready, healthy, hv, raw, stalled: Bool
        let failed, blocks: UInt32

        static func checked(_ json: Data) throws -> Status {
            guard let s = try? JSONDecoder().decode(Status.self, from: json) else {
                throw DrawError.invalidStatus
            }
            guard s.board == "revb" else { throw DrawError.wrongBoard }
            guard !s.raw else { throw DrawError.rawMode }
            guard s.healthy, !s.stalled else { throw DrawError.health }
            guard s.ready, s.hv, s.blocks > 0 else { throw DrawError.warming }
            return s
        }
    }

    func validated(_ json: Data, since baseline: Status) throws -> Data {
        let current = try Status.checked(json)
        // The firmware counts every failed block since boot, even after recovery.
        guard current.blocks > baseline.blocks, current.failed >= baseline.failed else {
            throw DrawError.stale
        }
        guard current.failed == baseline.failed else { throw DrawError.failedDraw }
        guard data.count == Self.size else { throw DrawError.incomplete }
        return data
    }
}

enum Selection: String, CaseIterable {
    case dense = "Attractor", sparse = "Void", power = "Power", single = "Blind Spot"

    var hint: String {
        switch self {
        case .dense: "The area with the most points."
        case .sparse: "The area with the fewest points."
        case .power: "Power compares the densest cluster and the emptiest gap. Whichever is further from average wins."
        case .single: "One random point, without density ranking."
        }
    }

    var symbol: String {
        switch self {
        case .dense: "dot.radiowaves.left.and.right"
        case .sparse: "circle.dotted"
        case .power: "bolt.fill"
        case .single: "scope"
        }
    }
}

struct Spot {
    let fraction: Double
    let angle: Double
    let count: Int?

    func destination(from origin: CLLocationCoordinate2D, meters: Double) -> CLLocationCoordinate2D {
        let rad = Double.pi / 180
        let distance = fraction * meters / 6_371_000
        let p = origin.latitude * rad
        let sine = sin(p) * cos(distance) + cos(p) * sin(distance) * cos(angle)
        let q = asin(min(1, max(-1, sine)))
        let delta = atan2(sin(angle) * sin(distance) * cos(p), cos(distance) - sin(p) * sin(q))
        let longitude = (origin.longitude + delta / rad + 540).truncatingRemainder(dividingBy: 360) - 180
        return .init(latitude: q / rad, longitude: longitude)
    }
}

struct Field {
    let first: Spot
    let points: [Spot]
    let counts: [Int]
    let source: String

    init(_ data: Data, source: String) throws {
        guard data.count == Batch.size else { throw DrawError.incomplete }
        self.source = source
        let bytes = [UInt8](data)
        func unit(_ i: Int) -> Double {
            (Double(Int(bytes[i]) + 256 * Int(bytes[i+1])) + 0.5) / 65536
        }
        first = Spot(fraction: sqrt(unit(0)), angle: unit(2) * 2 * .pi, count: nil)
        var samples = [Spot]()
        samples.reserveCapacity(2048)
        var bins = Array(repeating: 0, count: 128)
        for i in stride(from: 0, to: bytes.count, by: 4) {
            let u = unit(i), v = unit(i+2)
            samples.append(Spot(fraction: sqrt(u), angle: v * 2 * .pi, count: nil))
            bins[Int(u * 8) * 16 + Int(v * 16)] += 1
        }
        points = samples
        counts = bins
    }

    func resolved(_ selection: Selection) -> Selection {
        guard selection == .power else { return selection }
        return counts.max()! - 16 >= 16 - counts.min()! ? .dense : .sparse
    }

    func spot(_ selection: Selection) -> Spot {
        if selection == .single { return first }
        let extreme = resolved(selection) == .dense ? counts.max()! : counts.min()!
        var cell = Int(first.angle * 64 / .pi)
        while counts[cell] != extreme { cell = (cell + 1) % counts.count }
        return Spot(fraction: sqrt((Double(cell / 16) + 0.5) / 8),
                    angle: (Double(cell % 16) + 0.5) * .pi / 8, count: extreme)
    }
}
