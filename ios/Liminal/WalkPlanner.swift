import Foundation
import MapKit

struct WalkPlan {
    let name: String
    let destination: CLLocationCoordinate2D
    let spot: Spot
    let outbound: MKRoute
    let inbound: MKRoute
    let totalMinutes: Int
    let offset: Double
    var walkingMinutes: Int { Int(ceil((outbound.expectedTravelTime + inbound.expectedTravelTime) / 60)) }
    var distance: Double { outbound.distance + inbound.distance }
}

enum WalkPlanner {
    enum Failure: String, LocalizedError {
        case budget = "Choose a budget from 10 to 180 minutes."
        case empty = "No nearby sights found. Try a longer walk."
        case noRoute = "No round trip fit among the places checked. Try more time or another draw."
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

    // Rank the original sample before matching it to nearby real places. Preserve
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

    struct Place {
        let name: String
        let coordinate: CLLocationCoordinate2D
    }

    struct Candidate {
        let place: Place
        let spot: Spot
        let offset: Double
    }

    static func metres(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Double {
        CLLocation(latitude: a.latitude, longitude: a.longitude)
            .distance(from: CLLocation(latitude: b.latitude, longitude: b.longitude))
    }

    static func candidates(places: [Place], spots: [Spot], origin: CLLocationCoordinate2D,
                           radius: Double) -> [Candidate] {
        var pool = places.filter {
            guard CLLocationCoordinate2DIsValid($0.coordinate) else { return false }
            let distance = metres(origin, $0.coordinate)
            return distance >= min(180, 0.22 * radius) && distance <= radius
        }
        var result: [Candidate] = []
        for spot in spots {
            let pin = spot.destination(from: origin, meters: radius)
            let nearest = pool.map { Candidate(place: $0, spot: spot, offset: metres(pin, $0.coordinate)) }
                .min { $0.offset < $1.offset }
            guard let nearest, nearest.offset <= min(450, radius * 0.28) else { continue }
            result.append(nearest)
            pool.removeAll { metres($0.coordinate, nearest.place.coordinate) < 40 }
            if result.count == 5 || pool.isEmpty { break }
        }
        return result
    }

    // Reject routes that silently snap to a distant road, including at the origin.
    static func endpointsMatch(start: CLLocationCoordinate2D, end: CLLocationCoordinate2D,
                               from: CLLocationCoordinate2D, to: CLLocationCoordinate2D) -> Bool {
        let tolerance = min(75, metres(from, to) * 0.2)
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
        var categories: [MKPointOfInterestCategory] = [.park, .nationalPark, .beach, .marina, .museum, .library, .theater]
        if #available(iOS 18, macOS 15, *) {
            categories += [.castle, .landmark, .nationalMonument, .fortress]
        }
        if #available(iOS 27, macOS 27, *) {
            categories += [.scenicView, .picnicArea]
        }
        let spots = ranked(field, selection)
        let filter = MKPointOfInterestFilter(including: categories)
        func search(_ center: CLLocationCoordinate2D, within metres: Double) async throws -> [Place] {
            let request = MKLocalPointsOfInterestRequest(center: center, radius: metres)
            request.pointOfInterestFilter = filter
            do {
                let response = try await MKLocalSearch(request: request).start()
                return response.mapItems.compactMap { item in
                    guard let name = item.name, !name.isEmpty else { return nil }
                    return Place(name: name, coordinate: item.placemark.coordinate)
                }
            } catch let error as MKError where error.code == .placemarkNotFound {
                return []
            }
        }
        var best: WalkPlan?
        do {
            try Task.checkCancellation()
            progress("Finding nearby sights…")
            // Dense cities can fill the local search result limit near the start.
            // Search near a ranked point first, then include nearby fallbacks.
            let focus = spots.first { (0.40...0.65).contains($0.fraction) } ?? spots[0]
            var places = try await search(focus.destination(from: origin, meters: range),
                                          within: min(260, range * 0.18))
            try Task.checkCancellation()
            places += try await search(origin, within: range)
            try Task.checkCancellation()
            let preferred = spots.filter { (0.40...0.68).contains($0.fraction) }
            let choices = candidates(places: places, spots: preferred + spots.filter { !(0.40...0.68).contains($0.fraction) }, origin: origin, radius: range)
            guard !choices.isEmpty else { throw Failure.empty }
            for (i, candidate) in choices.enumerated() {
                let destination = candidate.place.coordinate
                progress("Checking round trip \(i+1) of \(choices.count)…")
                guard let out = try await leg(from: origin, to: destination),
                      let back = try await leg(from: destination, to: origin),
                      let total = estimate(out: out.expectedTravelTime, back: back.expectedTravelTime, minutes: minutes)
                else { continue }
                let plan = WalkPlan(name: candidate.place.name, destination: destination, spot: candidate.spot,
                                outbound: out, inbound: back, totalMinutes: total, offset: candidate.offset)
                // Keep the draw order for comparable walks. A short first match
                // is a fallback while we look for a better use of the budget.
                if total * 4 >= minutes * 3 { return plan }
                if total > (best?.totalMinutes ?? 0) { best = plan }
            }
            if let best { return best }
            throw Failure.noRoute
        } catch {
            try Task.checkCancellation()
            if let best { return best }
            if let failure = error as? Failure { throw failure }
            if let maps = error as? MKError {
                if maps.code == .loadingThrottled { throw Failure.busy }
                if maps.code == .placemarkNotFound { throw Failure.empty }
            }
            throw Failure.network
        }
    }
}
