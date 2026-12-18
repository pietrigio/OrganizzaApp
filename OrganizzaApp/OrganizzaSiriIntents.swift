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
        [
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
            ),
            AppShortcut(
                intent: FindOrganizzaEventIntent(),
                phrases: [
                    "Quando ho \(\.$event) in \(.applicationName)",
                    "Trova \(\.$event) in \(.applicationName)",
                    "Quando è \(\.$event) con \(.applicationName)"
                ],
                shortTitle: "Trova evento",
                systemImageName: "calendar"
            ),
            AppShortcut(
                intent: FindOrganizzaCategoryIntent(),
                phrases: [
                    "Mostrami gli eventi nel tag \(\.$category) in \(.applicationName)",
                    "Cosa ho nel tag \(\.$category) con \(.applicationName)",
                    "Consulta il tag \(\.$category) in \(.applicationName)"
                ],
                shortTitle: "Consulta tag",
                systemImageName: "tag"
            )
        ]
    }
}

private enum OrganizzaIntentSnapshot {
    static func load() async -> ([CalendarEntry], [AppCategory]) {
        await MainActor.run {
            let defaults = UserDefaults.standard
            let decoder = JSONDecoder()
            let entries = defaults.data(forKey: "organizza.entries")
                .flatMap { try? decoder.decode([CalendarEntry].self, from: $0) }
            let categories = defaults.data(forKey: "organizza.categories")
                .flatMap { try? decoder.decode([AppCategory].self, from: $0) }
            return (
                entries ?? CalendarStore.shared.entries,
                categories ?? CalendarStore.shared.categories
            )
        }
    }

    static func normalize(_ value: String) -> String {
        value.folding(
            options: [.diacriticInsensitive, .caseInsensitive],
            locale: Locale(identifier: "it_IT")
        )
        .lowercased()
        .unicodeScalars
        .map { CharacterSet.alphanumerics.contains($0) ? String($0) : " " }
        .joined()
        .split(whereSeparator: \.isWhitespace)
        .joined(separator: " ")
    }

    static func cleanSearch(_ value: String) -> String {
        let ignored: Set<String> = [
            "quando", "ho", "hai", "ce", "e", "in", "nel", "nello", "nella",
            "nei", "negli", "nelle", "di", "del", "della", "dei", "degli",
            "le", "gli", "lo", "la", "il", "i", "un", "una", "uno", "che",
            "cosa", "quali", "quale", "dimmi", "mostra", "mostrami", "trova",
            "cerca", "cercami", "trovami", "elenca", "elencami", "tutti",
            "tutte", "eventi", "evento", "impegni", "appuntamenti",
            "appuntamento", "tag", "categoria", "calendario", "organizza",
            "per", "con", "mi", "puoi", "dire", "sapere", "vorrei",
            "data", "giorno", "giorni", "ora", "orario",
            "chiamato", "chiamata", "detto", "detta", "si", "chiama"
        ]
        return normalize(value)
            .split(separator: " ")
            .map(String.init)
            .filter { !ignored.contains($0) }
            .joined(separator: " ")
    }

    static func eventEntity(_ entry: CalendarEntry, categories: [AppCategory]) -> OrganizzaEventEntity {
        let category = categories.first(where: { $0.id == entry.categoryID })?.name ?? "Predefinito"
        return OrganizzaEventEntity(
            id: entry.id.uuidString,
            title: entry.title,
            date: entry.date,
            categoryName: category
        )
    }

    static func categoryScore(_ name: String, query: String) -> Int {
        let normalizedName = normalize(name)
        if normalizedName == query { return 100 }
        if normalizedName.contains(query) { return 80 }
        if query.contains(normalizedName), normalizedName.count >= 3 { return 70 }
        let tokens = query.split(separator: " ").map(String.init)
        let nameTokens = Set(normalizedName.split(separator: " ").map(String.init))
        if !tokens.isEmpty && tokens.allSatisfy({ nameTokens.contains($0) }) { return 60 }
        return 0
    }

    static func eventScore(_ title: String, query: String) -> Int {
        let normalizedTitle = normalize(title)
        if normalizedTitle == query { return 100 }
        if normalizedTitle.contains(query) { return 80 }
        if query.contains(normalizedTitle), normalizedTitle.count >= 3 { return 70 }
        let tokens = query.split(separator: " ").map(String.init)
        if !tokens.isEmpty && tokens.allSatisfy({ normalizedTitle.contains($0) }) { return 60 }
        return 0
    }
}

struct OrganizzaEventEntity: AppEntity {
    let id: String
    let title: String
    let date: Date?
    let categoryName: String

    static var typeDisplayRepresentation = TypeDisplayRepresentation(name: "Evento di Organizza")
    static var defaultQuery = OrganizzaEventEntityQuery()

    var displayRepresentation: DisplayRepresentation {
        let subtitle: String
        if let date {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "it_IT")
            formatter.dateFormat = "EEE d MMM, HH:mm"
            subtitle = "\(categoryName) · \(formatter.string(from: date))"
        } else {
            subtitle = categoryName
        }
        return DisplayRepresentation(title: "\(title)", subtitle: "\(subtitle)")
    }
}

struct OrganizzaEventEntityQuery: EntityStringQuery {
    func entities(for identifiers: [String]) async throws -> [OrganizzaEventEntity] {
        let snapshot = await OrganizzaIntentSnapshot.load()
        let requested = Set(identifiers)
        return snapshot.0
            .filter { requested.contains($0.id.uuidString) }
            .map { OrganizzaIntentSnapshot.eventEntity($0, categories: snapshot.1) }
    }

    func entities(matching string: String) async throws -> [OrganizzaEventEntity] {
        let query = OrganizzaIntentSnapshot.cleanSearch(string)
        guard !query.isEmpty else { return [] }
        let snapshot = await OrganizzaIntentSnapshot.load()
        let matches = snapshot.0
            .filter { $0.needsReview != true && !$0.completed }
            .compactMap { entry -> (CalendarEntry, Int)? in
                let score = OrganizzaIntentSnapshot.eventScore(entry.title, query: query)
                return score > 0 ? (entry, score) : nil
            }
            .sorted { left, right in
                if left.1 != right.1 { return left.1 > right.1 }
                return (left.0.date ?? .distantFuture) < (right.0.date ?? .distantFuture)
            }
        return matches.prefix(12).map {
            OrganizzaIntentSnapshot.eventEntity($0.0, categories: snapshot.1)
        }
    }

    func suggestedEntities() async throws -> [OrganizzaEventEntity] {
        let snapshot = await OrganizzaIntentSnapshot.load()
        let now = Date()
        let candidates = snapshot.0
            .filter { $0.needsReview != true && !$0.completed }
            .sorted { left, right in
                let leftUpcoming = (left.endDate ?? left.date ?? .distantPast) >= now
                let rightUpcoming = (right.endDate ?? right.date ?? .distantPast) >= now
                if leftUpcoming != rightUpcoming { return leftUpcoming }
                return (left.date ?? .distantFuture) < (right.date ?? .distantFuture)
            }
        return candidates.prefix(20).map {
            OrganizzaIntentSnapshot.eventEntity($0, categories: snapshot.1)
        }
    }
}

struct OrganizzaCategoryEntity: AppEntity {
    let id: String
    let name: String

    static var typeDisplayRepresentation = TypeDisplayRepresentation(name: "Tag di Organizza")
    static var defaultQuery = OrganizzaCategoryEntityQuery()

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)")
    }
}

struct OrganizzaCategoryEntityQuery: EntityStringQuery {
    func entities(for identifiers: [String]) async throws -> [OrganizzaCategoryEntity] {
        let snapshot = await OrganizzaIntentSnapshot.load()
        let requested = Set(identifiers)
        return snapshot.1
            .filter { requested.contains($0.id.uuidString) }
            .map { OrganizzaCategoryEntity(id: $0.id.uuidString, name: $0.name) }
    }

    func entities(matching string: String) async throws -> [OrganizzaCategoryEntity] {
        let query = OrganizzaIntentSnapshot.cleanSearch(string)
        guard !query.isEmpty else { return [] }
        let snapshot = await OrganizzaIntentSnapshot.load()
        return snapshot.1
            .filter { OrganizzaIntentSnapshot.categoryScore($0.name, query: query) > 0 }
            .sorted {
                OrganizzaIntentSnapshot.categoryScore($0.name, query: query)
                    > OrganizzaIntentSnapshot.categoryScore($1.name, query: query)
            }
            .map { OrganizzaCategoryEntity(id: $0.id.uuidString, name: $0.name) }
    }

    func suggestedEntities() async throws -> [OrganizzaCategoryEntity] {
        let snapshot = await OrganizzaIntentSnapshot.load()
        return snapshot.1.map {
            OrganizzaCategoryEntity(id: $0.id.uuidString, name: $0.name)
        }
    }
}

struct FindOrganizzaEventIntent: AppIntent {
    static var title: LocalizedStringResource = "Trova un evento in Organizza"
    static var openAppWhenRun = true

    @Parameter(
        title: "Evento",
        description: "Seleziona un evento salvato nel calendario di Organizza.",
        requestValueDialog: "Quale evento vuoi cercare?"
    )
    var event: OrganizzaEventEntity

    static var parameterSummary: some ParameterSummary {
        Summary("Quando ho \(\.$event)?")
    }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let snapshot = await OrganizzaIntentSnapshot.load()
        guard let entry = snapshot.0.first(where: { $0.id.uuidString == event.id }) else {
            return .result(dialog: IntentDialog("Organizza non trova più l'evento \(event.title)."))
        }
        let categoryName = snapshot.1.first(where: { $0.id == entry.categoryID })?.name ?? "Predefinito"
        let details = AgendaSiriAnswer.eventDetail(for: entry, categoryName: categoryName)
        return .result(dialog: IntentDialog("Organizza dice:\n\(details)"))
    }
}

struct FindOrganizzaCategoryIntent: AppIntent {
    static var title: LocalizedStringResource = "Consulta un tag di Organizza"
    static var openAppWhenRun = true

    @Parameter(
        title: "Tag",
        description: "Seleziona un tag creato in Organizza.",
        requestValueDialog: "Quale tag vuoi consultare?"
    )
    var category: OrganizzaCategoryEntity

    static var parameterSummary: some ParameterSummary {
        Summary("Mostra gli eventi nel tag \(.$category)")
    }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let snapshot = await OrganizzaIntentSnapshot.load()
        guard let selected = snapshot.1.first(where: { $0.id.uuidString == category.id }) else {
            return .result(dialog: IntentDialog("Questo tag non esiste più in Organizza."))
        }
        let answer = AgendaSiriAnswer.make(
            question: "tutti gli eventi nel tag \(selected.name)",
            entries: snapshot.0,
            categories: snapshot.1,
            now: Date()
        )
        return .result(dialog: IntentDialog("Organizza dice:\n\(answer)"))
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
        let introduction = introductionText(
            count: totalCount,
            range: dateRange,
            category: category,
            titleQuery: titleQuery
        )
        let list = calendarStyleList(visibleResults, calendar: calendar)
        let remainder = totalCount > visibleResults.count
            ? "\n\nE altri \(totalCount - visibleResults.count) impegni."
            : ""

        return "\(introduction)\n\n\(list)\(remainder)"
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
            "sono", "miei", "mie", "mio", "mia", "gli", "eventi", "evento",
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

    static func eventDetail(for entry: CalendarEntry, categoryName: String) -> String {
        guard let date = entry.date else {
            return "\(entry.title)\nSenza data\nTag: \(categoryName)"
        }

        let calendar = Calendar.current
        let dateFormatter = DateFormatter()
        dateFormatter.locale = italianLocale
        dateFormatter.dateFormat = "EEEE d MMMM"
        let dateText = dateFormatter.string(from: date).capitalized

        let timing: String
        if entry.isAllDay == true {
            timing = "Tutto il giorno"
        } else {
            let timeFormatter = DateFormatter()
            timeFormatter.locale = italianLocale
            timeFormatter.timeStyle = .short
            let start = timeFormatter.string(from: date)
            if let end = entry.endDate,
               end > date.addingTimeInterval(60),
               calendar.isDate(date, inSameDayAs: end) {
                timing = "\(start)–\(timeFormatter.string(from: end))"
            } else {
                timing = start
            }
        }

        return "\(entry.title)\n\(dateText) · \(timing)\nTag: \(categoryName)"
    }

    private struct DayGroup {
        let date: Date?
        var entries: [CalendarEntry]
    }

    private static func calendarStyleList(
        _ entries: [CalendarEntry],
        calendar: Calendar
    ) -> String {
        var groups: [DayGroup] = []
        for entry in entries {
            let day = entry.date.map { calendar.startOfDay(for: $0) }
            if let lastIndex = groups.indices.last, groups[lastIndex].date == day {
                groups[lastIndex].entries.append(entry)
            } else {
                groups.append(DayGroup(date: day, entries: [entry]))
            }
        }

        let headingFormatter = DateFormatter()
        headingFormatter.locale = italianLocale
        headingFormatter.dateFormat = "EEEE d MMMM"

        return groups.map { group in
            let heading = group.date.map {
                headingFormatter.string(from: $0).uppercased(with: italianLocale)
            } ?? "SENZA DATA"
            let rows = group.entries.map { entry in
                "• \(calendarStyleTime(for: entry, calendar: calendar))  \(entry.title)"
            }.joined(separator: "\n")
            return "\(heading)\n\(rows)"
        }.joined(separator: "\n\n")
    }

    private static func calendarStyleTime(
        for entry: CalendarEntry,
        calendar: Calendar
    ) -> String {
        guard let date = entry.date else { return "Senza orario" }
        if entry.isAllDay == true { return "Tutto il giorno" }

        let formatter = DateFormatter()
        formatter.locale = italianLocale
        formatter.timeStyle = .short
        let start = formatter.string(from: date)

        guard let end = entry.endDate, end > date.addingTimeInterval(60) else {
            return start
        }
        if calendar.isDate(date, inSameDayAs: end) {
            return "\(start)–\(formatter.string(from: end))"
        }

        let endDateFormatter = DateFormatter()
        endDateFormatter.locale = italianLocale
        endDateFormatter.dateFormat = "d MMM"
        return "\(start) · fino al \(endDateFormatter.string(from: end))"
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
