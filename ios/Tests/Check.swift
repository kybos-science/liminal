import Foundation

@main enum Check {
    static func main() throws {
        let replay = try Data(contentsOf: URL(fileURLWithPath: "Liminal/Replay.bin"))
        let field = try Field(replay, source: "Replay")
        let reference: [(Selection, Int?, Double, Double)] = [
            (.power, 26, 41.38187357572401, 2.1662628028403788),
            (.dense, 26, 41.38187357572401, 2.1662628028403788),
            (.sparse, 8, 41.37792854338594, 2.1658686237009306),
            (.single, nil, 41.37607644391544, 2.172190793456366)
        ]
        for (mode, count, lat, lon) in reference {
            let spot = field.spot(mode)
            let p = spot.destination(from: .init(latitude: 41.38, longitude: 2.17), meters: 500)
            precondition(spot.count == count && abs(p.latitude-lat) < 1e-10 && abs(p.longitude-lon) < 1e-10)
        }
        precondition(field.points.count == 2048)
        // Uniform cloud, then move one sector into sixteen others.
        var uniform = Data()
        for cell in 0..<128 {
            for _ in 0..<16 { uniform.append(contentsOf: [0, UInt8(cell / 16 * 32), 0, UInt8(cell % 16 * 16)]) }
        }
        let tie = try Field(uniform, source: "fixture")
        precondition(tie.resolved(.power) == .dense)
        for i in 0..<16 { uniform[i*4+1] = 32; uniform[i*4+3] = UInt8(i*16) }
        let empty = try Field(uniform, source: "fixture")
        precondition(empty.resolved(.power) == .sparse && empty.spot(.power).count == 0)
        var batch = Batch()
        let part = try batch.receive(Data([255,255]) + replay.prefix(4096))
        let done = try batch.receive(Data([0,0]) + replay.suffix(4096) + Data([99]))
        func status(_ blocks: Int, _ failed: Int, healthy: Bool = true) -> Data {
            Data(#"{"board":"revb","ready":true,"healthy":\#(healthy),"hv":true,"raw":false,"stalled":false,"failed":\#(failed),"blocks":\#(blocks)}"#.utf8)
        }
        let baseline = try Batch.Status.checked(status(1188, 12))
        let validated = try batch.validated(status(1194, 12), since: baseline)
        precondition(!part && done && validated == replay)
        precondition((try? batch.receive(Data([2,0,9]))) == nil)
        for (json, expected) in [(Data(), DrawError.invalidStatus), (status(1194, 13), .failedDraw),
                                 (status(1194, 12, healthy: false), .health), (status(1188, 12), .stale),
                                 (status(1194, 0), .stale), (status(0, 0), .warming)] {
            do {
                _ = try batch.validated(json, since: baseline)
                fatalError("Invalid status accepted")
            } catch let error as DrawError { precondition(error == expected) }
        }
        if CommandLine.arguments.count == 2 {
            let path = URL(fileURLWithPath: CommandLine.arguments[1])
            func read(_ name: String) throws -> Data { try Data(contentsOf: path.appendingPathComponent(name)) }
            var live = Batch()
            var i = 0
            while try !live.receive(read("\(i).bin")) { i += 1 }
            let bytes = try live.validated(read("after"), since: Batch.Status.checked(read("before")))
            _ = try Field(bytes, source: "BLE test capture")
            print("Validated \(bytes.count) live bytes in \(i + 1) frames.")
        }
        print("Web parity, BLE continuity, truncation and status checks passed.")
    }
}
