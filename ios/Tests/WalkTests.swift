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
        for mode in Selection.allCases {
            let ranked = Planner.ranked(field, mode)
            let first = field.spot(mode)
            precondition(ranked.count == 128 && ranked[0].angle == first.angle)
            precondition(ranked[0].fraction == first.fraction && ranked[0].count == first.count)
        }
        let power = Planner.ranked(field, .power).compactMap { $0.count }.map { abs($0 - 16) }
        precondition(power == power.sorted(by: >))

        let origin = CLLocationCoordinate2D(latitude: 41.38, longitude: 2.17)
        let radius = Planner.radius(minutes: 45)
        let spots = Planner.ranked(field, .dense)
        let pin = spots[0].destination(from: origin, meters: radius)
        let places = spots.prefix(24).enumerated().map { index, spot in
            Planner.Place(name: "Park \(index)", coordinate: spot.destination(from: origin, meters: radius))
        }
        let duplicate = Planner.Place(name: "Duplicate", coordinate: pin)
        let choices = Planner.candidates(places: places + [duplicate], spots: spots, origin: origin, radius: radius)
        precondition(choices.count == 5 && choices[0].offset == 0)
        precondition(choices.filter { Planner.metres($0.place.coordinate, pin) < 40 }.count == 1)

        let invalid = [Planner.Place(name: "Here", coordinate: origin),
                       Planner.Place(name: "Far", coordinate: spots[0].destination(from: origin, meters: 10_000))]
        precondition(Planner.candidates(places: invalid, spots: spots, origin: origin, radius: radius).isEmpty)
        precondition(Planner.endpointsMatch(start: origin, end: pin, from: origin, to: pin))
        precondition(!Planner.endpointsMatch(start: origin, end: origin, from: origin, to: pin))
        precondition(!Planner.endpointsMatch(start: pin, end: origin, from: origin, to: pin))
        print("Walking budget, ranking, candidate deduplication and route endpoints passed.")
    }
}
