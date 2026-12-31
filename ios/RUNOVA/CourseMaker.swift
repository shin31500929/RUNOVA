import CoreLocation
import MapKit
import os
import RunCore

/// 希望から、実際の道を通るルートを作る
@MainActor
struct CourseMaker {
    struct Request: Equatable {
        var distanceM: Double
        var kind = CoursePlanner.Kind.loop
        var name = ""
        var placeName: String?
        var place: Coordinate?
        /// 希望どおりにできなかったところ
        var note: String?
    }

    /// 希望の文章を AI に読ませ、場所を地図で探す。AI が答えられなければ、長さだけで作る
    static func request(for wish: String, distanceM: Double, kind: CoursePlanner.Kind, from start: Coordinate) async -> Request {
        var request = Request(distanceM: distanceM, kind: kind)
        let onlyBy = if case .oneWay(_?) = kind { "ゴールだけで" } else { "長さだけで" }
        guard !wish.isEmpty, CourseAI.problem == nil, #available(iOS 26.0, *) else { return request }
        let idea: CourseAI.Idea
        do { idea = try await CourseAI.idea(for: wish) } catch {
            CourseAI.log.error("\(String(describing: error))") // 希望の文章は含まない
            request.note = "AIが希望を読み取れなかったため、\(onlyBy)作りました"
            return request
        }
        request.name = idea.name
        guard let query = idea.place else { return request }
        let found = await places(matching: query, near: start, within: request.distanceM)
        if let place = found.first(where: { CoursePlanner.canPass($0.at, from: start, distanceM: request.distanceM, kind: kind) }) {
            (request.placeName, request.place) = (place.name, place.at)
        } else {
            request.note = found.isEmpty ? "近くに「\(query)」が見つからず、\(onlyBy)作りました" : "「\(query)」までは距離が合わず、\(onlyBy)作りました"
        }
        return request
    }

    static func plans(for request: Request, from start: Coordinate, variant: Int, avoiding shown: [CoursePlan]) async -> (plans: [CoursePlan], next: Int) {
        let began = ContinuousClock.now
        defer { log.notice("案を作る時間: \((ContinuousClock.now - began).formatted(), privacy: .public)") }
        return await CoursePlanner.plans(from: start, distanceM: request.distanceM, through: request.place, kind: request.kind, variant: variant, avoiding: shown) {
            try await roadWaitingForTurn(from: $0, to: $1)
        }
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
    static func walkingRoad(from: Coordinate, to: Coordinate) async -> [Coordinate]? { try? await road(from: from, to: to) }

    /// 続けて調べると、Apple の地図にしばらく断られる。そのときは、また使えるまで待つ
    private static func roadWaitingForTurn(from: Coordinate, to: Coordinate) async throws -> [Coordinate]? {
        for _ in 0..<2 {
            do { return try await road(from: from, to: to) } catch let error as MKError where error.code == .loadingThrottled {
                let wait = waitingTime(error)
                log.notice("地図が混み合っている。\(wait, privacy: .public)秒待つ")
                try await Task.sleep(for: .seconds(wait + 1))
            }
        }
        return try await road(from: from, to: to)
    }

    /// 地図が知らせる、また使えるまでの秒数。決まった場所にないため、入れ子の中も探す
    private static func waitingTime(_ error: MKError) -> Double {
        func search(_ value: Any) -> Double? {
            guard let values = value as? [AnyHashable: Any] else { return (value as? [Any])?.lazy.compactMap(search).first }
            return (values["timeUntilReset"] as? NSNumber)?.doubleValue ?? values.values.lazy.compactMap(search).first
        }
        return min(60, max(1, search(error.userInfo) ?? 15))
    }

    /// 道がなければ nil。調べられなければ投げる
    private static func road(from: Coordinate, to: Coordinate) async throws -> [Coordinate]? {
        try Task.checkCancellation()
        let request = MKDirections.Request()
        request.source = MKMapItem(placemark: MKPlacemark(coordinate: from.location))
        request.destination = MKMapItem(placemark: MKPlacemark(coordinate: to.location))
        request.transportType = .walking
        let directions = MKDirections(request: request)
        return try await withCheckedThrowingContinuation { continuation in
            let answer = Answer(continuation)
            directions.calculate { response, error in
                let path = response?.routes.first.map { route in
                    var locations = [CLLocationCoordinate2D](repeating: CLLocationCoordinate2D(), count: route.polyline.pointCount)
                    route.polyline.getCoordinates(&locations, range: NSRange(location: 0, length: locations.count))
                    return locations.map { Coordinate(lat: $0.latitude, lon: $0.longitude) }
                }
                let result: Result<[Coordinate]?, any Error> = if let error, (error as? MKError)?.code != .directionsNotFound { .failure(error) } else { .success(path) }
                if case .failure(let error) = result { log.notice("道を調べられない: \((error as NSError).domain, privacy: .public) \((error as NSError).code)") }
                MainActor.assumeIsolated { answer.give(result) }
            }
            // 電波が弱いと返事に 1 分以上かかることがある
            Task {
                try? await Task.sleep(for: .seconds(10))
                answer.give(.failure(URLError(.timedOut)))
                directions.cancel()
            }
        }
    }

    private nonisolated static let log = Logger(subsystem: "com.shin31500929.runova", category: "course")

    /// 返事と時間切れのうち、先に来た方だけを返す
    @MainActor
    private final class Answer {
        private var continuation: CheckedContinuation<[Coordinate]?, any Error>?
        init(_ continuation: CheckedContinuation<[Coordinate]?, any Error>) { self.continuation = continuation }
        func give(_ result: Result<[Coordinate]?, any Error>) {
            continuation?.resume(with: result)
            continuation = nil
        }
    }
}
