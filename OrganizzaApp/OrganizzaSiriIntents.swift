import AppIntents
import Foundation

struct AgendaQuestionEntity: AppEntity {
    let id: String
    let question: String

    static var typeDisplayRepresentation = TypeDisplayRepresentation(name: "Domanda a Organizza")
    static var defaultQuery = AgendaQuestionEntityQuery()

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(question)")
    }
}

struct AgendaQuestionEntityQuery: EntityStringQuery {
    func entities(for identifiers: [String]) async throws -> [AgendaQuestionEntity] {
        identifiers.map { AgendaQuestionEntity(id: $0, question: $0) }
    }

    func entities(matching string: String) async throws -> [AgendaQuestionEntity] {
        let cleaned = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return [] }
        return [AgendaQuestionEntity(id: cleaned, question: cleaned)]
    }

    func suggestedEntities() async throws -> [AgendaQuestionEntity] {
        [
            "dimmi gli eventi che ho oggi",
            "dimmi gli eventi di questa settimana",
            "dimmi gli eventi della prossima settimana",
            "quando ho il dentista",
            "tutti gli eventi in Viaggi",
            "tutti gli eventi in Viaggi nella prossima settimana"
        ].map { AgendaQuestionEntity(id: $0, question: $0) }
    }
}

struct AskOrganizzaIntent: AppIntent {
    static var title: LocalizedStringResource = "Chiedi a Organizza"
    static var openAppWhenRun: Bool = true
    static var description = IntentDescription(
        "Consulta gli impegni di Organizza per data, titolo, categoria e ricorrenze."
    )

    @Parameter(
        title: "Domanda",
        description: "Chiedi quali impegni hai, quando hai un appuntamento o cosa c'è in un tag.",
        requestValueDialog: "Che cosa vuoi sapere sul tuo calendario?"
    )
    var question: AgendaQuestionEntity

    static var parameterSummary: some ParameterSummary {
        Summary("Rispondi a \(\.$question)")
    }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let prompt = question.question

        // Legge esplicitamente lo snapshot persistito da Organizza.
        // Non interroga EventKit, Apple Calendar o Apple Reminders.
        let snapshot = await MainActor.run { () -> ([CalendarEntry], [AppCategory]) in
            let defaults = UserDefaults.standard
            let decoder = JSONDecoder()

            let savedEntries = defaults.data(forKey: "organizza.entries")
                .flatMap { try? decoder.decode([CalendarEntry].self, from: $0) }
            let savedCategories = defaults.data(forKey: "organizza.categories")
                .flatMap { try? decoder.decode([AppCategory].self, from: $0) }

            return (
                savedEntries ?? CalendarStore.shared.entries,
                savedCategories ?? CalendarStore.shared.categories
            )
        }

        let answer = AgendaSiriAnswer.make(
            question: prompt,
            entries: snapshot.0,
            categories: snapshot.1,
            now: Date()
        )
        return .result(dialog: IntentDialog("Organizza dice: \(answer)"))
    }
}

struct OrganizzaAppShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: AskOrganizzaIntent(),
            phrases: [
                "In \(.applicationName), \(\.$question)",
                "Chiedi a \(.applicationName) \(\.$question)",
                "Con \(.applicationName), \(\.$question)",
                "Usa \(.applicationName) per \(\.$question)",
                "Chiedi a \(.applicationName)",
                "Consulta \(.applicationName)"
            ],
            shortTitle: "Chiedi a Organizza",
            systemImageName: "calendar"
        )
    }
}

private struct SiriAgendaDateRange {
    let start: Date
    let end: Date
    let label: String
}

private enum AgendaSiriAnswer {
    private static let italianLocale = Locale(identifier: "it_IT")
    private static let monthNumbers: [String: Int] = [
        "gennaio": 1, "gen": 1,
        "febbraio": 2, "feb": 2,
        "marzo": 3, "mar": 3,
        "aprile": 4, "apr": 4,
        "maggio": 5, "mag": 5,
        "giugno": 6, "giu": 6,
        "luglio": 7, "lug": 7,
        "agosto": 8, "ago": 8,
        "settembre": 9, "set": 9,
        "ottobre": 10, "ott": 10,
        "novembre": 11, "nov": 11,
        "dicembre": 12, "dic": 12
    ]

    static func make(
        question: String,
        entries: [CalendarEntry],
        categories: [AppCategory],
        now: Date
    ) -> String {
        let normalizedQuestion = normalize(question)
        guard !normalizedQuestion.isEmpty else { return helpMessage }

        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = italianLocale
        calendar.timeZone = .current
        calendar.firstWeekday = 2

        let dateRange = detectDateRange(in: normalizedQuestion, now: now, calendar: calendar)
        let category = detectCategory(in: normalizedQuestion, categories: categories)
        let titleQuery = extractTitleQuery(
            from: normalizedQuestion,
            category: category,
            dateRange: dateRange
        )

        guard dateRange != nil || category != nil || !titleQuery.isEmpty else {
            return helpMessage
        }

        var results = entries.filter {
            $0.needsReview != true && !$0.completed
        }

        if let category {
            results = results.filter { $0.categoryID == category.id }
        }

        if let dateRange {
            results = results.filter { overlaps($0, range: dateRange) }
        }

        if !titleQuery.isEmpty {
            results = results.filter { titleMatches($0.title, query: titleQuery) }
        }

        results.sort {
            switch ($0.date, $1.date) {
            case let (left?, right?):
                return left < right
            case (_?, nil):
                return true
            case (nil, _?):
                return false
            case (nil, nil):
                return $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending
            }
        }

        // Le ricorrenze sono salvate come occorrenze individuali:
        // ogni data della serie viene quindi restituita separatamente.
        if dateRange == nil && !titleQuery.isEmpty {
            let future = results.filter {
                guard let date = $0.date else { return true }
                return ($0.endDate ?? date) >= now || date >= now
            }
            if !future.isEmpty {
                results = future
            } else {
                results = Array(results.suffix(3))
            }
        } else if dateRange == nil, category != nil {
            // Senza un periodo esplicito, "tutti gli eventi in Viaggi"
            // restituisce l'intero tag: prima i prossimi, poi i più recenti passati.
            results.sort {
                let leftDate = $0.date ?? .distantFuture
                let rightDate = $1.date ?? .distantFuture
                let leftIsUpcoming = leftDate >= now || ($0.endDate ?? leftDate) >= now
                let rightIsUpcoming = rightDate >= now || ($1.endDate ?? rightDate) >= now
                if leftIsUpcoming != rightIsUpcoming { return leftIsUpcoming }
                if leftIsUpcoming { return leftDate < rightDate }
                return leftDate > rightDate
            }
        }

        guard !results.isEmpty else {
            return noResultsMessage(range: dateRange, category: category, titleQuery: titleQuery)
        }

        let totalCount = results.count
        let limit = (!titleQuery.isEmpty && dateRange == nil) ? 3 : 8
        let visibleResults = Array(results.prefix(limit))
        let eventDescriptions = visibleResults.map {
            describe($0, calendar: calendar, now: now)
        }

        let introduction = introductionText(
            count: totalCount,
            range: dateRange,
            category: category,
            titleQuery: titleQuery
        )
        let list = eventDescriptions.joined(separator: " ")
        let remainder = totalCount > visibleResults.count
            ? " E altri \(totalCount - visibleResults.count) impegni."
            : ""

        return "\(introduction) \(list)\(remainder)"
    }

    private static var helpMessage: String {
        "Posso cercare gli impegni di oggi, domani, questa settimana o la prossima settimana. Puoi anche chiedermi quando hai un appuntamento per nome, oppure tutti gli eventi di un tag, per esempio Viaggi."
    }

    private static func normalize(_ value: String) -> String {
        let folded = value.folding(
            options: [.diacriticInsensitive, .caseInsensitive],
            locale: italianLocale
        ).lowercased()
        let words = folded.unicodeScalars.map { scalar -> String in
            CharacterSet.alphanumerics.contains(scalar) ? String(scalar) : " "
        }
        return words.joined()
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")
    }

    private static func containsPhrase(_ phrase: String, in text: String) -> Bool {
        guard !phrase.isEmpty else { return false }
        return " \(text) ".contains(" \(phrase) ")
    }

    private static func detectCategory(
        in question: String,
        categories: [AppCategory]
    ) -> AppCategory? {
        categories
            .filter { containsPhrase(normalize($0.name), in: question) }
            .sorted { normalize($0.name).count > normalize($1.name).count }
            .first
    }

    private static func detectDateRange(
        in question: String,
        now: Date,
        calendar: Calendar
    ) -> SiriAgendaDateRange? {
        let today = calendar.startOfDay(for: now)

        func oneDay(_ offset: Int, label: String) -> SiriAgendaDateRange? {
            guard let start = calendar.date(byAdding: .day, value: offset, to: today),
                  let end = calendar.date(byAdding: .day, value: 1, to: start) else {
                return nil
            }
            return SiriAgendaDateRange(start: start, end: end, label: label)
        }

        if containsPhrase("dopodomani", in: question) {
            return oneDay(2, label: "Dopodomani")
        }
        if containsPhrase("domani", in: question) {
            return oneDay(1, label: "Domani")
        }
        if containsPhrase("oggi", in: question) {
            return oneDay(0, label: "Oggi")
        }

        let weekday = calendar.component(.weekday, from: today)
        let daysFromWeekStart = (weekday - calendar.firstWeekday + 7) % 7
        guard let currentWeekStart = calendar.date(
            byAdding: .day,
            value: -daysFromWeekStart,
            to: today
        ) else {
            return nil
        }

        if containsPhrase("prossima settimana", in: question)
            || containsPhrase("settimana prossima", in: question) {
            guard let start = calendar.date(byAdding: .day, value: 7, to: currentWeekStart),
                  let end = calendar.date(byAdding: .day, value: 7, to: start) else {
                return nil
            }
            return SiriAgendaDateRange(start: start, end: end, label: "Nella prossima settimana")
        }

        if containsPhrase("questa settimana", in: question)
            || containsPhrase("settimana corrente", in: question)
            || containsPhrase("in settimana", in: question) {
            guard let end = calendar.date(byAdding: .day, value: 7, to: currentWeekStart) else {
                return nil
            }
            return SiriAgendaDateRange(start: currentWeekStart, end: end, label: "Questa settimana")
        }

        if containsPhrase("prossimi sette giorni", in: question)
            || containsPhrase("prossimi 7 giorni", in: question)
            || containsPhrase("nei prossimi sette giorni", in: question)
            || containsPhrase("nei prossimi 7 giorni", in: question) {
            guard let end = calendar.date(byAdding: .day, value: 7, to: today) else { return nil }
            return SiriAgendaDateRange(start: today, end: end, label: "Nei prossimi sette giorni")
        }

        if let weekdayRange = detectWeekday(in: question, today: today, calendar: calendar) {
            return weekdayRange
        }

        if containsPhrase("prossimo mese", in: question)
            || containsPhrase("mese prossimo", in: question) {
            let currentMonth = calendar.dateInterval(of: .month, for: today)?.start ?? today
            guard let start = calendar.date(byAdding: .month, value: 1, to: currentMonth),
                  let end = calendar.date(byAdding: .month, value: 1, to: start) else {
                return nil
            }
            return SiriAgendaDateRange(start: start, end: end, label: "Nel prossimo mese")
        }

        if containsPhrase("questo mese", in: question)
            || containsPhrase("mese corrente", in: question) {
            guard let interval = calendar.dateInterval(of: .month, for: today) else {
                return nil
            }
            return SiriAgendaDateRange(start: interval.start, end: interval.end, label: "Questo mese")
        }

        if let explicitDate = detectExplicitDate(in: question, now: now, calendar: calendar) {
            guard let end = calendar.date(byAdding: .day, value: 1, to: explicitDate) else {
                return nil
            }
            let formatter = DateFormatter()
            formatter.locale = italianLocale
            formatter.dateFormat = "d MMMM"
            return SiriAgendaDateRange(
                start: explicitDate,
                end: end,
                label: "Il \(formatter.string(from: explicitDate))"
            )
        }

        return nil
    }

    private static func detectWeekday(
        in question: String,
        today: Date,
        calendar: Calendar
    ) -> SiriAgendaDateRange? {
        let weekdays: [(name: String, value: Int)] = [
            ("domenica", 1), ("lunedi", 2), ("martedi", 3),
            ("mercoledi", 4), ("giovedi", 5), ("venerdi", 6), ("sabato", 7)
        ]
        let todayWeekday = calendar.component(.weekday, from: today)
        for weekday in weekdays where containsPhrase(weekday.name, in: question) {
            var offset = (weekday.value - todayWeekday + 7) % 7
            let explicitlyNext = containsPhrase("prossimo \(weekday.name)", in: question)
                || containsPhrase("\(weekday.name) prossimo", in: question)
            if explicitlyNext && offset == 0 { offset = 7 }
            guard let start = calendar.date(byAdding: .day, value: offset, to: today),
                  let end = calendar.date(byAdding: .day, value: 1, to: start) else {
                return nil
            }
            return SiriAgendaDateRange(start: start, end: end, label: weekday.name.capitalized)
        }
        return nil
    }

    private static func detectExplicitDate(
        in question: String,
        now: Date,
        calendar: Calendar
    ) -> Date? {
        let words = question.split(separator: " ").map(String.init)
        guard words.count >= 2 else { return nil }

        for index in 0..<(words.count - 1) {
            guard let day = Int(words[index]),
                  let month = monthNumbers[words[index + 1]],
                  (1...31).contains(day) else {
                continue
            }

            let explicitYear: Int? = index + 2 < words.count ? Int(words[index + 2]) : nil
            let currentYear = calendar.component(.year, from: now)
            let candidateYears = explicitYear.map { [$0] } ?? [currentYear, currentYear + 1]

            for year in candidateYears {
                var components = DateComponents()
                components.year = year
                components.month = month
                components.day = day
                guard let candidate = calendar.date(from: components),
                      calendar.component(.month, from: candidate) == month,
                      calendar.component(.day, from: candidate) == day else {
                    continue
                }
                let normalized = calendar.startOfDay(for: candidate)
                if explicitYear != nil || normalized >= calendar.startOfDay(for: now) {
                    return normalized
                }
            }
        }
        return nil
    }

    private static func extractTitleQuery(
        from question: String,
        category: AppCategory?,
        dateRange: SiriAgendaDateRange?
    ) -> String {
        var query = question

        if let category {
            query = query.replacingOccurrences(of: normalize(category.name), with: " ")
        }

        let phrasesToRemove = [
            "prossima settimana", "settimana prossima", "questa settimana",
            "settimana corrente", "in settimana", "prossimo mese",
            "mese prossimo", "questo mese", "mese corrente",
            "nei prossimi sette giorni", "nei prossimi 7 giorni",
            "prossimi sette giorni", "prossimi 7 giorni",
            "dopodomani", "domani", "oggi",
            "lunedi", "martedi", "mercoledi", "giovedi",
            "venerdi", "sabato", "domenica"
        ]
        for phrase in phrasesToRemove {
            query = query.replacingOccurrences(of: phrase, with: " ")
        }

        if let dateRange, dateRange.label.hasPrefix("Il ") {
            let monthWords = Set(monthNumbers.keys)
            query = query.split(separator: " ").map(String.init).filter {
                Int($0) == nil && !monthWords.contains($0) && $0 != "il"
            }.joined(separator: " ")
        }

        let prefixes = [
            "quando ho ", "quando e ", "quando sara ",
            "quando ce ", "che giorno ho ", "in che giorno ho ",
            "a che ora ho ", "trova ", "cerca ", "mostrami "
        ]
        for prefix in prefixes where query.hasPrefix(prefix) {
            query = String(query.dropFirst(prefix.count))
            break
        }

        let ignoredWords: Set<String> = [
            "dimmi", "mostra", "mostrami", "elenca", "quali", "quale",
            "sono", "miei", "mie", "mio", "mia", "gli", "eventi",
            "impegni", "appuntamenti", "appuntamento", "ho", "quando",
            "e", "ce", "che", "hai", "ci", "il", "lo", "la", "l",
            "un", "uno", "una", "di", "del", "della", "dei", "degli",
            "in", "nel", "nella", "per", "tutti", "tutte", "prossimo",
            "prossima", "giorno", "giorni", "data", "orario", "ora",
            "tag", "categoria", "calendario", "organizza", "favore",
            "nella", "nello", "sulla", "sul", "sugli", "alle", "delle",
            "della", "questo", "questa", "prossimi", "prossime",
            "dammi", "elencami", "trovami", "fammi", "vedere", "dici",
            "sapere", "voglio", "quanti", "quante", "puoi", "i", "le",
            "mi", "cosa", "cose", "dal", "dallo", "dalla", "dall",
            "dai", "dagli", "con", "sulle", "sulla", "sui"
        ]
        return query.split(separator: " ").map(String.init)
            .filter { !ignoredWords.contains($0) }
            .joined(separator: " ")
    }

    private static func overlaps(
        _ entry: CalendarEntry,
        range: SiriAgendaDateRange
    ) -> Bool {
        guard let start = entry.date else { return false }
        let end = entry.endDate ?? start
        let beginsInside = start >= range.start && start < range.end
        let continuesIntoRange = end > start && start < range.end && end > range.start
        return beginsInside || continuesIntoRange
    }

    private static func titleMatches(_ title: String, query: String) -> Bool {
        let normalizedTitle = normalize(title)
        guard !query.isEmpty else { return true }
        if normalizedTitle.contains(query) { return true }
        let tokens = query.split(separator: " ").map(String.init)
        return !tokens.isEmpty && tokens.allSatisfy { normalizedTitle.contains($0) }
    }

    private static func introductionText(
        count: Int,
        range: SiriAgendaDateRange?,
        category: AppCategory?,
        titleQuery: String
    ) -> String {
        if let range {
            return "\(range.label): \(count) \(count == 1 ? "impegno" : "impegni")."
        }
        if let category {
            return "Nel tag \(category.name) ho trovato \(count) \(count == 1 ? "impegno" : "impegni")."
        }
        if !titleQuery.isEmpty {
            return "Ho trovato \(count) \(count == 1 ? "occorrenza" : "occorrenze") di \(titleQuery)."
        }
        return "Ho trovato \(count) impegni."
    }

    private static func noResultsMessage(
        range: SiriAgendaDateRange?,
        category: AppCategory?,
        titleQuery: String
    ) -> String {
        if let range {
            return "Non risultano impegni \(range.label.lowercased())."
        }
        if let category {
            return "Non risultano impegni nel tag \(category.name)."
        }
        if !titleQuery.isEmpty {
            return "Non trovo impegni futuri che corrispondano a \(titleQuery)."
        }
        return "Non risultano impegni."
    }

    private static func describe(
        _ entry: CalendarEntry,
        calendar: Calendar,
        now: Date
    ) -> String {
        guard let date = entry.date else {
            return "\(entry.title), senza data."
        }

        let dateText: String
        if calendar.isDateInToday(date) {
            dateText = "oggi"
        } else if calendar.isDateInTomorrow(date) {
            dateText = "domani"
        } else {
            let formatter = DateFormatter()
            formatter.locale = italianLocale
            formatter.dateFormat = "EEEE d MMMM"
            dateText = formatter.string(from: date)
        }

        if entry.isAllDay == true {
            return "\(entry.title), \(dateText), tutto il giorno."
        }

        let timeFormatter = DateFormatter()
        timeFormatter.locale = italianLocale
        timeFormatter.timeStyle = .short
        let startText = timeFormatter.string(from: date)

        if date <= now, let end = entry.endDate, end > now {
            return "\(entry.title), in corso fino alle \(timeFormatter.string(from: end))."
        }

        if let end = entry.endDate,
           calendar.isDate(date, inSameDayAs: end),
           end > date.addingTimeInterval(60) {
            return "\(entry.title), \(dateText) dalle \(startText) alle \(timeFormatter.string(from: end))."
        }
        return "\(entry.title), \(dateText) alle \(startText)."
    }
}
