import Foundation

/// A weekly time window, e.g. Mon–Fri 07:00–22:00.
/// `end <= start` means the window runs past midnight into the next day.
nonisolated struct ScheduleWindow: Codable, Sendable, Hashable, Identifiable {
    var id = UUID()
    /// Calendar weekdays: 1 = Sunday … 7 = Saturday.
    var weekdays: Set<Int> = [2, 3, 4, 5, 6]
    /// Minutes after midnight.
    var start: Int = 7 * 60
    var end: Int = 22 * 60

    func contains(_ date: Date, calendar: Calendar = .current) -> Bool {
        let parts = calendar.dateComponents([.weekday, .hour, .minute], from: date)
        guard let weekday = parts.weekday, let hour = parts.hour, let minute = parts.minute else { return false }
        let now = hour * 60 + minute
        if start == end { return weekdays.contains(weekday) } // whole day
        if start < end {
            return weekdays.contains(weekday) && now >= start && now < end
        }
        // Overnight: today's part after start, or yesterday's part before end.
        let yesterday = weekday == 1 ? 7 : weekday - 1
        return (weekdays.contains(weekday) && now >= start) || (weekdays.contains(yesterday) && now < end)
    }

    // MARK: Text form used by the agent API: days ["mon","tue"], times "07:00".

    static let dayKeys = ["sun", "mon", "tue", "wed", "thu", "fri", "sat"]

    static func weekday(from key: String) -> Int? {
        let k = key.lowercased().prefix(3)
        return dayKeys.firstIndex(of: String(k)).map { $0 + 1 }
    }

    static func minutes(from text: String) -> Int? {
        let parts = text.split(separator: ":")
        guard parts.count == 2, let h = Int(parts[0]), let m = Int(parts[1]),
              (0...24).contains(h), (0..<60).contains(m), h * 60 + m <= 24 * 60 else { return nil }
        return h * 60 + m
    }

    static func timeText(_ minutes: Int) -> String {
        String(format: "%02d:%02d", minutes / 60, minutes % 60)
    }

    var dayKeysSorted: [String] {
        // Monday first.
        [2, 3, 4, 5, 6, 7, 1].filter { weekdays.contains($0) }.map { Self.dayKeys[$0 - 1] }
    }

    var summary: String {
        let names = ["Su", "Mo", "Tu", "We", "Th", "Fr", "Sa"]
        let days: String
        switch weekdays {
        case Set(1...7): days = "Every day"
        case [2, 3, 4, 5, 6]: days = "Mo–Fr"
        case [1, 7]: days = "Weekends"
        default: days = [2, 3, 4, 5, 6, 7, 1].filter { weekdays.contains($0) }.map { names[$0 - 1] }.joined(separator: " ")
        }
        return "\(days) \(Self.timeText(start))–\(Self.timeText(end))"
    }
}

nonisolated extension Array where Element == ScheduleWindow {
    func isActive(at date: Date) -> Bool { contains { $0.contains(date) } }
}
