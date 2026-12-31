import Foundation
import CoreLocation

// Offline tests. No location, search or route requests are made.
@main enum WalkTests {
    static func main() throws {
        typealias Planner = WalkPlanner
        precondition(Planner.radius(minutes: 45) == 1_250)
        precondition(Planner.estimate(out: 900, back: 1_100, minutes: 45) == 45)
        precondition(Planner.estimate(out: 900, back: 1_101, minutes: 45) == nil)
        precondition(Planner.estimate(out: 600, back: 700, minutes: 45) == 31)
        precondition(Planner.estimate(out: 600, back: 0, minutes: 45) == nil)
        precondition(Planner.estimate(out: 600, back: .nan, minutes: 45) == nil)

        let data = try Data(contentsOf: URL(fileURLWithPath: "Liminal/Replay.bin"))
        let field = try Field(data, source: "Replay")
        let origin = CLLocationCoordinate2D(latitude: 41.38, longitude: 2.17)
        let radius = Planner.radius(minutes: 45)
        for mode in Selection.allCases {
            let ranked = Planner.ranked(field, mode)
            let first = field.spot(mode)
            precondition(ranked.count == 128 && ranked[0].angle == first.angle)
            precondition(ranked[0].fraction == first.fraction && ranked[0].count == first.count)

            // In this fixture all five leading spots clear both distance limits.
            let choices = Planner.candidates(spots: ranked, origin: origin, radius: radius)
            precondition(choices.count == 5)
            for (choice, expected) in zip(choices, ranked) {
                precondition(choice.count == expected.count)
                let pin = choice.destination(from: origin, meters: radius)
                let original = expected.destination(from: origin, meters: radius)
                precondition(pin.latitude == original.latitude && pin.longitude == original.longitude)
            }
        }
        let power = Planner.ranked(field, .power).compactMap { $0.count }.map { abs($0 - 16) }
        precondition(power == power.sorted(by: >))

        // A 39 m neighbour of an earlier candidate is skipped even if another
        // spot intervenes. Keep the 41 m neighbour without reordering by distance.
        func picks(_ distances: [Int], within range: Double) -> [Int] {
            let input = distances.map { Spot(fraction: Double($0) / range, angle: 0, count: nil) }
            return Planner.candidates(spots: input, origin: origin, radius: range)
                .map { Int(($0.fraction * range).rounded()) }
        }
        precondition(picks([179, 800, 181, 839, 841, 800, 600, 450, 300], within: radius)
                     == [800, 181, 841, 600, 450])
        precondition(picks([109, 111, 111], within: 500) == [111])
        precondition(picks([0, 100], within: radius).isEmpty)

        // Both route endpoints must be within 30 m, or 20% for shorter legs.
        func north(_ metres: Double) -> CLLocationCoordinate2D {
            Spot(fraction: 1, angle: 0, count: nil).destination(from: origin, meters: metres)
        }
        for (length, tolerance) in [(500.0, 30.0), (100.0, 20.0)] {
            let pin = north(length)
            precondition(Planner.endpointsMatch(start: north(tolerance - 1), end: north(length + tolerance - 1),
                                                from: origin, to: pin))
            precondition(!Planner.endpointsMatch(start: north(tolerance + 1), end: pin, from: origin, to: pin))
            precondition(!Planner.endpointsMatch(start: origin, end: north(length + tolerance + 1), from: origin, to: pin))
        }
        print("Walking budget, ranked coordinates, spacing and route endpoints passed.")
    }
}
