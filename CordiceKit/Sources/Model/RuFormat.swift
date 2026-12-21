import Foundation

/// Russian wording shared with the web app (cordice-web/src/data/api/mappers.ts).
public enum RuFormat {
    private static let months = [
        "января", "февраля", "марта", "апреля", "мая", "июня",
        "июля", "августа", "сентября", "октября", "ноября", "декабря",
    ]
    private static let weekdays = ["вс", "пн", "вт", "ср", "чт", "пт", "сб"]

    /// 1 участник, 2 участника, 5 участников.
    public static func plural(_ n: Int, _ one: String, _ few: String, _ many: String) -> String {
        let a = abs(n) % 100
        let b = a % 10
        if a > 10 && a < 20 { return many }
        if b > 1 && b < 5 { return few }
        if b == 1 { return one }
        return many
    }

    /// «22:38».
    public static func time(_ date: Date, calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", c.hour ?? 0, c.minute ?? 0)
    }

    /// Day separator: «Сегодня», «Вчера», «12 сентября», «12 сентября 2025».
    public static func day(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let diff = daysBetween(date, now, calendar)
        if diff == 0 { return "Сегодня" }
        if diff == 1 { return "Вчера" }
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        let year = calendar.component(.year, from: now)
        let month = months[max(0, min(11, (c.month ?? 1) - 1))]
        let base = "\(c.day ?? 1) \(month)"
        return c.year == year ? base : "\(base) \(c.year ?? year)"
    }

    /// Chat list time: today «22:38», this week «вт», older «12.09».
    public static func listTime(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let diff = daysBetween(date, now, calendar)
        if diff == 0 { return time(date, calendar: calendar) }
        if diff > 0 && diff < 7 {
            let weekday = calendar.component(.weekday, from: date) // 1 = Sunday
            return weekdays[(weekday - 1) % 7]
        }
        let c = calendar.dateComponents([.month, .day], from: date)
        return String(format: "%02d.%02d", c.day ?? 1, c.month ?? 1)
    }

    /// «Алина Ким» → «АК», «Nord» → «N», «@alina» → «A».
    public static func initials(_ name: String) -> String {
        let words = name.split(whereSeparator: { $0.isWhitespace })
        let letters = words.prefix(2).compactMap { word -> String? in
            guard let ch = word.first(where: { $0.isLetter || $0.isNumber }) ?? word.first else { return nil }
            return String(ch).uppercased()
        }
        let result = letters.joined()
        return result.isEmpty ? "?" : result
    }

    private static func daysBetween(_ date: Date, _ now: Date, _ calendar: Calendar) -> Int {
        let a = calendar.startOfDay(for: date)
        let b = calendar.startOfDay(for: now)
        return calendar.dateComponents([.day], from: a, to: b).day ?? 0
    }
}

public extension Date {
    init(ms: Int64) {
        self.init(timeIntervalSince1970: TimeInterval(ms) / 1000)
    }
}
