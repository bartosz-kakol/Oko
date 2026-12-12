import Foundation

/// Looks up strings in the **assistant language** from the `Assistant` table, independent of the
/// iOS UI language. Used for confirmations, progress labels, transcript errors and hints.
nonisolated struct AssistantStrings: Sendable {
    let language: AssistantLanguage
    private let bundle: Bundle

    init(language: AssistantLanguage) {
        self.language = language
        if let url = Bundle.main.url(forResource: language.rawValue, withExtension: "lproj"),
           let bundle = Bundle(url: url) {
            self.bundle = bundle
        } else {
            self.bundle = .main
        }
    }

    var locale: Locale { language.formattingLocale }

    /// The raw localized string for `key` (falls back to the key).
    func string(_ key: String) -> String {
        bundle.localizedString(forKey: key, value: key, table: "Assistant")
    }

    /// A localized format string filled with `%@` arguments.
    func format(_ key: String, _ arguments: String...) -> String {
        let template = string(key)
        return String(format: template, locale: locale, arguments: arguments.map { $0 as CVarArg })
    }

    // MARK: Formatting helpers

    /// "5 minut", "1 godzina, 30 minut", "2 minutes".
    func duration(seconds: Int) -> String {
        Duration.seconds(seconds).formatted(
            Duration.UnitsFormatStyle(allowedUnits: [.hours, .minutes, .seconds], width: .wide).locale(locale)
        )
    }

    /// Short clock time in the assistant locale: "07:30" / "7:30 AM".
    func time(_ date: Date) -> String {
        date.formatted(Date.FormatStyle(date: .omitted, time: .shortened).locale(locale))
    }

    /// Abbreviated weekday, day, abbreviated month (+ short time): "czw. 30 paź, 10:00".
    func when(_ date: Date, allDay: Bool) -> String {
        var style = Date.FormatStyle().weekday(.abbreviated).day().month(.abbreviated).locale(locale)
        if !allDay { style = style.hour().minute() }
        return date.formatted(style)
    }

    /// Repeat description for weekday codes ("mon"…"sun").
    func repeatDescription(_ days: [String]) -> String {
        let set = Set(days)
        if set == ["mon", "tue", "wed", "thu", "fri"] { return string("alarm.repeat.weekdays") }
        if set == ["sat", "sun"] { return string("alarm.repeat.weekends") }
        if set.count == 7 { return string("alarm.repeat.daily") }
        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = locale
        let symbols = calendar.shortWeekdaySymbols
        let order = ["sun", "mon", "tue", "wed", "thu", "fri", "sat"]
        let sorted = ["mon", "tue", "wed", "thu", "fri", "sat", "sun"].filter(set.contains)
        return sorted.compactMap { code in order.firstIndex(of: code).map { symbols[$0] } }.joined(separator: ", ")
    }
}
