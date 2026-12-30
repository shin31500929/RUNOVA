import CoreLocation
import MapKit
import RunCore

/// 希望から、実際の道を通るルートを作る
@MainActor
struct CourseMaker {
    struct Request: Equatable {
        var distanceM: Double
        var name = ""
        var placeName: String?
        var place: Coordinate?
        /// 希望どおりにできなかったところ
        var note: String?
    }

    /// 希望の文章を AI に読ませ、場所を地図で探す。文章に書かれた距離は、AI の答えより優先する
    static func request(for wish: String, from start: Coordinate, goal: Goal) async throws -> Request {
        guard #available(iOS 26.0, *) else { throw CancellationError() } // AI を使えないときは呼ばない
        let usual: Double = switch goal.target {
        case .distance(let meters): meters
        case .duration(let seconds): Double(seconds) / Double(goal.paceS) * 1000
        }
        let idea = try await CourseAI.idea(for: wish, usualKm: (usual / 100).rounded() / 10)
        let distance = CoursePlanner.distanceM(in: wish, paceS: goal.paceS) ?? idea.distanceKm * 1000
        var request = Request(distanceM: min(42_195, max(500, distance)), name: idea.name)
        guard let query = idea.place else { return request }
        let found = await places(matching: query, near: start, within: request.distanceM)
        if let place = found.first(where: { CoursePlanner.canPass($0.at, from: start, distanceM: request.distanceM) }) {
            (request.placeName, request.place) = (place.name, place.at)
        } else {
            request.note = found.isEmpty ? "近くに「\(query)」が見つからず、距離だけで作りました" : "「\(query)」までは距離が合わず、距離だけで作りました"
        }
        return request
    }

    static func course(for request: Request, from start: Coordinate, variant: Int) async -> CourseDraft? {
        await CoursePlanner.loop(from: start, distanceM: request.distanceM, through: request.place, variant: variant) { await walkingRoad(from: $0, to: $1) }
    }

    /// 近い順に探した場所
    private nonisolated static func places(matching query: String, near start: Coordinate, within meters: Double) async -> [(name: String, at: Coordinate)] {
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = query
        request.region = MKCoordinateRegion(center: start.location, latitudinalMeters: meters, longitudinalMeters: meters)
        guard let items = try? await MKLocalSearch(request: request).start().mapItems else { return [] }
        return items.map { item in
            let at = item.placemark.coordinate
            return (name: item.name ?? query, at: Coordinate(lat: at.latitude, lon: at.longitude))
        }
        .sorted { $0.at.distance(to: start) < $1.at.distance(to: start) }
    }

    /// 歩いて行ける道。見つからないときや、10 秒待っても返事がないときは nil
    static func walkingRoad(from: Coordinate, to: Coordinate) async -> [Coordinate]? {
        let request = MKDirections.Request()
        request.source = MKMapItem(placemark: MKPlacemark(coordinate: from.location))
        request.destination = MKMapItem(placemark: MKPlacemark(coordinate: to.location))
        request.transportType = .walking
        let directions = MKDirections(request: request)
        return await withCheckedContinuation { continuation in
            let answer = Answer(continuation)
            directions.calculate { response, _ in
                let path = response?.routes.first.map { route in
                    var locations = [CLLocationCoordinate2D](repeating: CLLocationCoordinate2D(), count: route.polyline.pointCount)
                    route.polyline.getCoordinates(&locations, range: NSRange(location: 0, length: locations.count))
                    return locations.map { Coordinate(lat: $0.latitude, lon: $0.longitude) }
                }
                MainActor.assumeIsolated { answer.give(path) }
            }
            // 電波が弱いと返事に 1 分以上かかることがある
            Task {
                try? await Task.sleep(for: .seconds(10))
                answer.give(nil)
                directions.cancel()
            }
        }
    }

    /// 返事と時間切れのうち、先に来た方だけを返す
    @MainActor
    private final class Answer {
        private var continuation: CheckedContinuation<[Coordinate]?, Never>?
        init(_ continuation: CheckedContinuation<[Coordinate]?, Never>) { self.continuation = continuation }
        func give(_ path: [Coordinate]?) {
            continuation?.resume(returning: path)
            continuation = nil
        }
    }
}
