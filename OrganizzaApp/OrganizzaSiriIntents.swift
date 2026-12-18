import AppIntents
import Foundation
import SwiftUI

@available(iOS 26.0, *)
struct AskOrganizzaIntent: AppIntent {
    static var title: LocalizedStringResource = "Consulta Organizza"
    static var description = IntentDescription(
        "Consulta gli impegni di Organizza per data, titolo, categoria e ricorrenze."
    )

    @Parameter(
        title: "Domanda",
        description: "Puoi fare qualsiasi domanda sul calendario: eventi per nome, date, tag, promemoria e combinazioni.",
        requestValueDialog: "Che cosa vuoi sapere sul tuo calendario?"
    )
    var question: String

    static var parameterSummary: some ParameterSummary {
        Summary("Rispondi a \(\.$question)")
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog & ShowsSnippetIntent {
        let prompt = question.trimmingCharacters(in: .whitespacesAndNewlines)

        // Legge esclusivamente lo snapshot locale di Organizza.
        // Non interroga EventKit, Apple Calendar o Apple Reminders.
        let defaults = UserDefaults.standard
        let decoder = JSONDecoder()

        let savedEntries = defaults.data(forKey: "organizza.entries")
            .flatMap { try? decoder.decode([CalendarEntry].self, from: $0) }
        let savedCategories = defaults.data(forKey: "organizza.categories")
            .flatMap { try? decoder.decode([AppCategory].self, from: $0) }
        let snapshot = (
            savedEntries ?? CalendarStore.shared.entries,
            savedCategories ?? CalendarStore.shared.categories
        )

        var matchingEntries: [CalendarEntry] = []
        var resultHeading = "Risultati"
        var totalCount = 0

        let answer = AgendaSiriAnswer.make(
            question: prompt,
            entries: snapshot.0,
            categories: snapshot.1,
            now: Date()
        ) { matches, heading, count in
            matchingEntries = matches
            resultHeading = heading
            totalCount = count
        }

        let entryIDs = matchingEntries.map { $0.id.uuidString }.joined(separator: ",")

        // La scheda è uno SnippetIntent autonomo: iOS ne gestisce il ciclo
        // di vita e la mantiene visibile finché l'utente non la chiude.
        // Il dialogo dinamico usa l'inizializzatore stringLiteral, compatibile
        // con una risposta calcolata in fase di esecuzione.
        return .result(
            dialog: IntentDialog(stringLiteral: answer),
            snippetIntent: OrganizzaAgendaSnippetIntent(
                entryIDs: entryIDs,
                heading: resultHeading,
                totalCount: totalCount,
                emptyMessage: answer
            )
        )
    }
}

@available(iOS 26.0, *)
struct OrganizzaAppShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: AskOrganizzaIntent(),
            phrases: [
                "Consulta il calendario con \(.applicationName)",
                "Mostrami i miei impegni in \(.applicationName)"
            ],
            shortTitle: "Consulta Organizza",
            systemImageName: "calendar"
        )
    }
}


@available(iOS 26.0, *)
struct OrganizzaAgendaSnippetIntent: SnippetIntent {
    static var title: LocalizedStringResource = "Agenda di Organizza"
    static var isDiscoverable: Bool = false

    @Parameter(title: "Identificativi degli impegni")
    var entryIDs: String

    @Parameter(title: "Titolo")
    var heading: String

    @Parameter(title: "Numero totale")
    var totalCount: Int

    @Parameter(title: "Messaggio")
    var emptyMessage: String

    init() {
        entryIDs = ""
        heading = "Risultati"
        totalCount = 0
        emptyMessage = "Nessun impegno trovato."
    }

    init(entryIDs: String, heading: String, totalCount: Int, emptyMessage: String) {
        self.entryIDs = entryIDs
        self.heading = heading
        self.totalCount = totalCount
        self.emptyMessage = emptyMessage
    }

    @MainActor
    func perform() async throws -> some IntentResult & ShowsSnippetView {
        // Lo snippet può essere rigenerato da iOS durante la sua permanenza
        // sullo schermo: rilegge lo snapshot locale senza modificare i dati.
        let defaults = UserDefaults.standard
        let decoder = JSONDecoder()
        let savedEntries = defaults.data(forKey: "organizza.entries")
            .flatMap { try? decoder.decode([CalendarEntry].self, from: $0) }
        let savedCategories = defaults.data(forKey: "organizza.categories")
            .flatMap { try? decoder.decode([AppCategory].self, from: $0) }
        let snapshot = (
            savedEntries ?? CalendarStore.shared.entries,
            savedCategories ?? CalendarStore.shared.categories
        )

        let entriesByID = Dictionary(
            uniqueKeysWithValues: snapshot.0.map { ($0.id.uuidString, $0) }
        )
        let orderedEntries = entryIDs
            .split(separator: ",")
            .compactMap { entriesByID[String($0)] }

        let items = orderedEntries.map { entry -> SiriAgendaSnippetItem in
            let category = snapshot.1.first(where: { $0.id == entry.categoryID })
            return SiriAgendaSnippetItem(
                id: entry.id.uuidString,
                title: entry.title,
                date: entry.date,
                endDate: entry.endDate,
                isAllDay: entry.isAllDay == true,
                categoryName: category?.name ?? "Predefinito",
                categoryHex: category?.hex ?? "8B929B"
            )
        }

        return .result(
            view: OrganizzaAgendaSnippetView(
                heading: heading,
                totalCount: totalCount,
                items: items,
                emptyMessage: emptyMessage
            )
        )
    }
}

private struct SiriAgendaSnippetItem: Identifiable {
    let id: String
    let title: String
    let date: Date?
    let endDate: Date?
    let isAllDay: Bool
    let categoryName: String
    let categoryHex: String
}

@available(iOS 26.0, *)
private struct OrganizzaAgendaSnippetView: View {
    let heading: String
    let totalCount: Int
    let items: [SiriAgendaSnippetItem]
    let emptyMessage: String

    private struct DayGroup: Identifiable {
        let id: String
        let date: Date?
        let items: [SiriAgendaSnippetItem]
    }

    private var visibleItems: [SiriAgendaSnippetItem] {
        Array(items.prefix(6))
    }

    private var dayGroups: [DayGroup] {
        var groups: [DayGroup] = []
        for item in visibleItems {
            let day = item.date.map { Calendar.current.startOfDay(for: $0) }
            let key = day.map { String(Int($0.timeIntervalSince1970)) } ?? "undated"
            if let last = groups.indices.last, groups[last].id == key {
                let previous = groups[last]
                groups[last] = DayGroup(
                    id: previous.id,
                    date: previous.date,
                    items: previous.items + [item]
                )
            } else {
                groups.append(DayGroup(id: key, date: day, items: [item]))
            }
        }
        return groups
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            header

            if items.isEmpty {
                HStack(spacing: 10) {
                    Image(systemName: "calendar.badge.exclamationmark")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                    Text(emptyMessage)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, 8)
            } else {
                VStack(alignment: .leading, spacing: 13) {
                    ForEach(dayGroups) { group in
                        daySection(group)
                    }
                }

                if totalCount > visibleItems.count {
                    Text("Mostrati \(visibleItems.count) di \(totalCount) impegni")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
            }
        }
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var header: some View {
        HStack(spacing: 11) {
            Image(systemName: "calendar")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(.tint)

            VStack(alignment: .leading, spacing: 2) {
                Text("Organizza")
                    .font(.headline.weight(.bold))
                Text(heading)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }

            Spacer(minLength: 4)

            if totalCount > 0 {
                Text("\(totalCount)")
                    .font(.system(size: 15, weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private func daySection(_ group: DayGroup) -> some View {
        HStack(alignment: .top, spacing: 10) {
            dateColumn(group.date)
                .frame(width: 48)

            VStack(spacing: 7) {
                ForEach(group.items) { item in
                    eventRow(item)
                }
            }
        }
    }

    @ViewBuilder
    private func dateColumn(_ date: Date?) -> some View {
        if let date {
            VStack(spacing: 1) {
                Text(date.formatted(.dateTime.weekday(.abbreviated)).uppercased())
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Text(date.formatted(.dateTime.day()))
                    .font(.system(size: 23, weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundStyle(.primary)
                Text(date.formatted(.dateTime.month(.abbreviated)).uppercased())
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 8)
        } else {
            VStack(spacing: 2) {
                Image(systemName: "tray")
                    .font(.caption)
                Text("SENZA\nDATA")
                    .font(.system(size: 8, weight: .bold))
                    .multilineTextAlignment(.center)
            }
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity)
            .padding(.top, 10)
        }
    }

    private func eventRow(_ item: SiriAgendaSnippetItem) -> some View {
        HStack(alignment: .center, spacing: 9) {
            Text(timeLabel(for: item))
                .font(.system(size: 11, weight: .semibold, design: .rounded).monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 66, alignment: .trailing)
                .fixedSize(horizontal: true, vertical: false)

            RoundedRectangle(cornerRadius: 2)
                .fill(Color(hex: item.categoryHex))
                .frame(width: 4)

            VStack(alignment: .leading, spacing: 4) {
                Text(item.title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                    .lineLimit(3)

                HStack(spacing: 5) {
                    Circle()
                        .fill(Color(hex: item.categoryHex))
                        .frame(width: 5, height: 5)
                    Text(item.categoryName)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 0)
        }
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func timeLabel(for item: SiriAgendaSnippetItem) -> String {
        guard let date = item.date else { return "—" }
        if item.isAllDay { return "Tutto il giorno" }

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "it_IT")
        formatter.timeStyle = .short
        let start = formatter.string(from: date)

        guard let end = item.endDate, end > date.addingTimeInterval(60) else {
            return start
        }

        if Calendar.current.isDate(date, inSameDayAs: end) {
            return "\(start)–\(formatter.string(from: end))"
        }

        let endDate = DateFormatter()
        endDate.locale = Locale(identifier: "it_IT")
        endDate.dateFormat = "d MMM"
        return "\(start) · fino al \(endDate.string(from: end))"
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
        now: Date,
        onResults: (([CalendarEntry], String, Int) -> Void)? = nil
    ) -> String {
        let normalizedQuestion = normalize(question)
        guard !normalizedQuestion.isEmpty else {
            onResults?([], helpMessage, 0)
            return helpMessage
        }

        var calendar = Calendar(identifier: .gregorian)
        calendar.locale = italianLocale
        calendar.timeZone = .current
        calendar.firstWeekday = 2

        if let countdownTarget = countdownTarget(in: normalizedQuestion) {
            let today = calendar.startOfDay(for: now)
            let nextMatch = entries
                .filter { $0.needsReview != true && !$0.completed }
                .compactMap { entry -> (CalendarEntry, Date)? in
                    guard let eventDate = entry.date,
                          calendar.startOfDay(for: eventDate) >= today,
                          entryMatches(entry, query: countdownTarget) else {
                        return nil
                    }
                    return (entry, calendar.startOfDay(for: eventDate))
                }
                .sorted { $0.1 < $1.1 }
                .first

            if let (event, eventDay) = nextMatch {
                let days = max(0, calendar.dateComponents([.day], from: today, to: eventDay).day ?? 0)
                let message: String
                if days == 0 {
                    message = "\(event.title) è oggi."
                } else if days == 1 {
                    message = "Manca 1 giorno a \(event.title)."
                } else {
                    message = "Mancano \(days) giorni a \(event.title)."
                }
                onResults?([], "Countdown a \(event.title)", 0)
                return message
            }

            let message = "Non trovo una prossima data per \(countdownTarget)."
            onResults?([], "Countdown", 0)
            return message
        }

        var dateRange = detectDateRange(in: normalizedQuestion, now: now, calendar: calendar)
        let category = detectCategory(in: normalizedQuestion, categories: categories)
        let asksForReminders = containsPhrase("promemoria", in: normalizedQuestion)
            || containsPhrase("reminder", in: normalizedQuestion)
        let asksWithoutDate = containsPhrase("senza data", in: normalizedQuestion)
            || containsPhrase("senza una data", in: normalizedQuestion)
        let titleQuery = extractTitleQuery(
            from: normalizedQuestion,
            category: category,
            dateRange: dateRange
        )

        // Una domanda generica come "che impegni ho?" mostra automaticamente
        // i prossimi sette giorni, invece di richiedere una formula precisa.
        if dateRange == nil && category == nil && titleQuery.isEmpty
            && !asksForReminders && !asksWithoutDate {
            dateRange = defaultUpcomingRange(now: now, calendar: calendar)
        }

        var results = entries.filter {
            $0.needsReview != true && !$0.completed
        }

        if let category {
            if asksForReminders {
                // "Promemoria" comprende sia il tag sia i promemoria importati,
                // anche se un elemento importato conserva un'altra categoria.
                results = results.filter {
                    $0.categoryID == category.id || $0.sourceKind == "reminder"
                }
            } else {
                results = results.filter { $0.categoryID == category.id }
            }
        } else if asksForReminders {
            results = results.filter { $0.sourceKind == "reminder" }
        }

        if asksWithoutDate {
            results = results.filter { $0.date == nil }
        }

        if let dateRange {
            results = results.filter { overlaps($0, range: dateRange) }
        }

        if !titleQuery.isEmpty {
            results = results.filter { entryMatches($0, query: titleQuery) }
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
                // For title-only questions, show only the next occurrence of each annual series.
                var shownAnnualSeries = Set<String>()
                results = future.filter { entry in
                    guard entry.recurrenceFrequency == "Annuale" else { return true }
                    let seriesKey: String
                    if let seriesID = entry.recurrenceSeriesID ?? entry.recurrenceGroupID {
                        seriesKey = "series:\(seriesID.uuidString)"
                    } else {
                        seriesKey = "annual:\(normalize(entry.title)):\(entry.categoryID.uuidString)"
                    }
                    return shownAnnualSeries.insert(seriesKey).inserted
                }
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
            let message = noResultsMessage(range: dateRange, category: category, titleQuery: titleQuery)
            onResults?([], message, 0)
            return message
        }

        let totalCount = results.count
        let introduction = introductionText(
            count: totalCount,
            range: dateRange,
            category: category,
            titleQuery: titleQuery
        )

        // La vista mostra fino a 40 righe in formato agenda; il dialogo
        // conserva invece una sintesi leggibile e pronunciabile da Siri.
        onResults?(Array(results.prefix(40)), introduction, totalCount)
        let spokenItems = results.prefix(8).map {
            describe($0, calendar: calendar, now: now)
        }.joined(separator: " ")
        let remainder = totalCount > 8 ? " E altri \(totalCount - 8) impegni." : ""
        return "\(introduction) \(spokenItems)\(remainder)"
    }

    private static var helpMessage: String {
        "Puoi chiedermi qualsiasi cosa sul calendario: un evento per nome, gli impegni di un giorno o di un periodo, tutti gli eventi di un tag, i promemoria importati oppure combinazioni come gli impegni di Università domani."
    }

    private static func countdownTarget(in question: String) -> String? {
        let prefixes = [
            "quanti giorni mancano al ",
            "quanti giorni mancano a ",
            "quante settimane mancano a ",
            "quanto manca fino al ",
            "quanto manca fino a ",
            "quanto manca per ",
            "quanto manca al ",
            "quanto manca a "
        ]
        for prefix in prefixes where question.hasPrefix(prefix) {
            let target = String(question.dropFirst(prefix.count))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !target.isEmpty { return target }
        }
        return nil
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

    private static func defaultUpcomingRange(
        now: Date,
        calendar: Calendar
    ) -> SiriAgendaDateRange {
        let start = calendar.startOfDay(for: now)
        let end = calendar.date(byAdding: .day, value: 7, to: start)
            ?? start.addingTimeInterval(7 * 24 * 60 * 60)
        return SiriAgendaDateRange(
            start: start,
            end: end,
            label: "Nei prossimi sette giorni"
        )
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
        if containsPhrase("oggi", in: question)
            || containsPhrase("stasera", in: question)
            || containsPhrase("questa sera", in: question)
            || containsPhrase("stanotte", in: question) {
            return oneDay(0, label: "Oggi")
        }

        if containsPhrase("questo weekend", in: question)
            || containsPhrase("nel weekend", in: question)
            || containsPhrase("fine settimana", in: question) {
            let weekday = calendar.component(.weekday, from: today)
            let daysUntilSaturday = (7 - weekday + 7) % 7
            let saturdayOffset = daysUntilSaturday == 0 ? 0 : daysUntilSaturday
            guard let start = calendar.date(byAdding: .day, value: saturdayOffset, to: today),
                  let end = calendar.date(byAdding: .day, value: 2, to: start) else {
                return nil
            }
            return SiriAgendaDateRange(start: start, end: end, label: "Questo weekend")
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
            "senza una data", "senza data",
            "dopodomani", "domani", "oggi", "stasera", "questa sera", "stanotte",
            "questo weekend", "nel weekend", "fine settimana",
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
            "quando ho ", "quando e ", "quand e ", "quando sara ",
            "quando ce ", "quand ce ", "che giorno ho ", "in che giorno ho ",
            "a che ora ho ", "a che ora e ", "quando si tiene ",
            "quando si svolge ", "quando si fa ", "quando si terra ",
            "trova ", "cerca ", "mostrami ", "dimmi quando "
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
            "dai", "dagli", "con", "sulle", "sulla", "sui",
            "quand", "quando", "si", "tiene", "svolge", "terra",
            "fara", "fara", "previsto", "programmato", "fissato",
            "avro", "avrei", "ce", "c e", "hai", "abbiamo",
            "ricordami", "ricorda", "ricordare", "appena", "esattamente",
            "che", "quale", "quali", "checosa", "perché", "perche"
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

    private static func entryMatches(_ entry: CalendarEntry, query: String) -> Bool {
        let normalizedQuery = normalize(query)
        guard !normalizedQuery.isEmpty else { return true }

        let searchFields = [normalize(entry.title), normalize(entry.notes)]
        let queryTokens = normalizedQuery.split(separator: " ").map(String.init)

        return searchFields.contains { field in
            guard !field.isEmpty else { return false }
            if field.contains(normalizedQuery) { return true }

            let fieldTokens = field.split(separator: " ").map(String.init)
            return !queryTokens.isEmpty && queryTokens.allSatisfy { queryToken in
                fieldTokens.contains { fieldToken in
                    fieldToken == queryToken
                        || fieldToken.hasPrefix(queryToken)
                        || fieldToken.contains(queryToken)
                }
            }
        }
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
