#if os(watchOS)
import WatchKit
#else
import UIKit
#endif

@MainActor
enum Haptic {
    case tick, start, stop, warning, goal

    func play() {
        #if os(watchOS)
        let type: WKHapticType = switch self {
        case .tick: .click
        case .start: .start
        case .stop: .stop
        case .warning: .notification
        case .goal: .success
        }
        WKInterfaceDevice.current().play(type)
        #else
        switch self {
        case .tick: UIImpactFeedbackGenerator(style: .light).impactOccurred()
        case .start, .stop: UIImpactFeedbackGenerator(style: .heavy).impactOccurred()
        case .warning: UINotificationFeedbackGenerator().notificationOccurred(.warning)
        case .goal: UINotificationFeedbackGenerator().notificationOccurred(.success)
        }
        #endif
    }
}
