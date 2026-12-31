import Foundation
import MapKit

struct WalkPlan {
    var coordinates: String {
        String(format: "%.5f, %.5f", locale: Locale(identifier: "en_US_POSIX"),
               destination.latitude, destination.longitude)
    }
    let destination: CLLocationCoordinate2D
    let spot: Spot
    let outbound: MKRoute
    let inbound: MKRoute
    let totalMinutes: Int
    var walkingMinutes: Int { Int(ceil((outbound.expectedTravelTime + inbound.expectedTravelTime) / 60)) }
    var distance: Double { outbound.distance + inbound.distance }
}

enum WalkPlanner {
    enum Failure: String, LocalizedError {
        case budget = "Choose a budget from 10 to 180 minutes."
        case noRoute = "No walking route fit the coordinates checked. Try more time or another draw."
        case busy = "Apple Maps is busy. Wait a minute before trying again."
        case network = "Couldn’t reach Apple Maps. Check your connection and try again."
        var errorDescription: String? { rawValue }
    }

    private static let reserve = 300.0
    private static let safetyFactor = 1.2

    // Straight-line search bound only. The actual decision uses two walking routes.
    static func radius(minutes: Int) -> Double {
        max(0, Double(minutes) * 60 - reserve) / safetyFactor / 2 * 1.25
    }

    static func estimate(out: Double, back: Double, minutes: Int) -> Int? {
        guard out > 0, back > 0 else { return nil }
        let seconds = (out + back) * safetyFactor + reserve
        guard seconds <= Double(minutes) * 60 else { return nil }
        return Int(ceil(seconds / 60))
    }

    // Rank the original sample without looking up named places. Preserve
    // the same cyclic tie break as Field.spot, including Power's Attractor tie.
    static func ranked(_ field: Field, _ selection: Selection) -> [Spot] {
        if selection == .single { return Array(field.points.prefix(128)) }
        let start = Int(field.first.angle * 64 / .pi)
        func score(_ count: Int) -> Int {
            switch selection {
            case .power: return abs(count - 16)
            case .dense: return count
            case .sparse: return -count
            case .single: return 0
            }
        }
        let ordered = field.counts.indices.sorted { left, right in
            let a = field.counts[left], b = field.counts[right]
            if score(a) != score(b) { return score(a) > score(b) }
            if a != b { return a > b }
            return (left + 128 - start) % 128 < (right + 128 - start) % 128
        }
        return ordered.map { cell in
            Spot(fraction: sqrt((Double(cell / 16) + 0.5) / 8),
                 angle: (Double(cell % 16) + 0.5) * .pi / 8, count: field.counts[cell])
        }
    }

    static func metres(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Double {
        CLLocation(latitude: a.latitude, longitude: a.longitude)
            .distance(from: CLLocation(latitude: b.latitude, longitude: b.longitude))
    }

    // Directions may reject a pin, but must never choose a substitute for it.
    static func candidates(spots: [Spot], origin: CLLocationCoordinate2D, radius: Double) -> [Spot] {
        guard radius.isFinite, radius > 0, CLLocationCoordinate2DIsValid(origin) else { return [] }
        var result: [Spot] = []
        var pins: [CLLocationCoordinate2D] = []
        for spot in spots {
            guard (0...1).contains(spot.fraction), spot.angle.isFinite,
                  spot.fraction * radius >= min(180, 0.22 * radius) else { continue }
            let pin = spot.destination(from: origin, meters: radius)
            guard CLLocationCoordinate2DIsValid(pin),
                  !pins.contains(where: { metres($0, pin) < 40 }) else { continue }
            pins.append(pin)
            result.append(spot)
            if result.count == 5 { break }
        }
        return result
    }

    // Reject routes that silently snap to a distant road, including at the origin.
    static func endpointsMatch(start: CLLocationCoordinate2D, end: CLLocationCoordinate2D,
                               from: CLLocationCoordinate2D, to: CLLocationCoordinate2D) -> Bool {
        let tolerance = min(30, metres(from, to) * 0.2)
        return metres(start, from) <= tolerance && metres(end, to) <= tolerance
    }

    @MainActor private static func leg(from: CLLocationCoordinate2D, to: CLLocationCoordinate2D) async throws -> MKRoute? {
        try Task.checkCancellation()
        let request = MKDirections.Request()
        request.source = MKMapItem(placemark: MKPlacemark(coordinate: from))
        request.destination = MKMapItem(placemark: MKPlacemark(coordinate: to))
        request.transportType = .walking
        let response: MKDirections.Response
        do {
            response = try await MKDirections(request: request).calculate()
        } catch let error as MKError where error.code == .directionsNotFound || error.code == .placemarkNotFound {
            return nil
        }
        try Task.checkCancellation()
        return response.routes.first { route in
            let line = route.polyline
            guard route.transportType == .walking, route.distance > 0, route.expectedTravelTime > 0,
                  line.pointCount > 1 else { return false }
            let points = line.points()
            return endpointsMatch(start: points[0].coordinate, end: points[line.pointCount - 1].coordinate,
                                  from: from, to: to)
        }
    }

    @MainActor static func plan(field: Field, selection: Selection, origin: CLLocationCoordinate2D,
                                minutes: Int, progress: (String) -> Void = { _ in }) async throws -> WalkPlan {
        guard (10...180).contains(minutes) else { throw Failure.budget }
        let range = radius(minutes: minutes)
        let choices = candidates(spots: ranked(field, selection), origin: origin, radius: range)
        do {
            for (i, spot) in choices.enumerated() {
                try Task.checkCancellation()
                let destination = spot.destination(from: origin, meters: range)
                progress("Checking round trip \(i+1) of \(choices.count)…")
                guard let out = try await leg(from: origin, to: destination),
                      let back = try await leg(from: destination, to: origin),
                      let total = estimate(out: out.expectedTravelTime, back: back.expectedTravelTime, minutes: minutes)
                else { continue }
                return WalkPlan(destination: destination, spot: spot, outbound: out,
                                inbound: back, totalMinutes: total)
            }
            throw Failure.noRoute
        } catch {
            try Task.checkCancellation()
            if let failure = error as? Failure { throw failure }
            if let maps = error as? MKError, maps.code == .loadingThrottled { throw Failure.busy }
            throw Failure.network
        }
    }
}
