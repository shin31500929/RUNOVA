import Foundation

public enum Format {
    public static func duration(ms: Int) -> String {
        let s = max(0, ms) / 1000
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
    }

    public static func pace(_ secondsPerKm: Double?) -> String {
        guard let value = secondsPerKm, value.isFinite, value < 3600 else { return "--:--" }
        return duration(ms: Int(value.rounded()) * 1000)
    }

    public static func km(_ meters: Double) -> String { String(format: "%.2f", (meters / 10).rounded(.down) / 100) }
}
