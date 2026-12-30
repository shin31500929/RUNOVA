import Foundation
import Observation
import RunCore

/// 作ったルートと、次に走るルート。端末にだけ残す
@MainActor @Observable
final class CourseLibrary {
    private(set) var courses: [Course] = []
    /// 走行中に落ちた後もルートを出せるよう、端末に控える
    private var selectedID: UUID? { didSet { UserDefaults.standard.set(selectedID?.uuidString, forKey: Self.key) } }
    @ObservationIgnored private let store: CourseStore
    @ObservationIgnored private var user: UUID?
    private static let key = "selectedCourse"

    init(store: CourseStore, user: UUID?) {
        self.store = store
        self.user = user
        selectedID = UserDefaults.standard.string(forKey: Self.key).flatMap(UUID.init)
        reload()
    }

    var selected: Course? { courses.first { $0.id == selectedID } }

    func select(_ course: Course?) { selectedID = course?.id }

    /// アカウントが変わったとき
    func use(_ user: UUID?) {
        self.user = user
        reload()
    }

    /// 保存し、次に走るルートにする
    func add(_ course: Course) throws {
        try store.add(course, owner: user)
        reload()
        select(course)
    }

    func delete(_ course: Course) throws {
        try store.delete(course.id)
        reload()
    }

    func forget(_ user: UUID, deletingCourses: Bool) throws {
        defer { reload() }
        try store.forget(user, deletingCourses: deletingCourses)
    }

    private func reload() { courses = (try? store.courses(for: user)) ?? [] }
}
