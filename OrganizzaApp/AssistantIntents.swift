import AppIntents
import Foundation

enum OrganizzaRepeat: String, AppEnum, CaseIterable {
    case mai = "Mai"
    case giornaliera = "Giornaliera"
    case settimanale = "Settimanale"
    case mensile = "Mensile"
    case annuale = "Annuale"

    static var typeDisplayRepresentation = TypeDisplayRepresentation(name: "ripetizione")
    static var caseDisplayRepresentations: [OrganizzaRepeat: DisplayRepresentation] = [
        .mai: "Mai",
        .giornaliera: "Ogni giorno",
        .settimanale: "Ogni settimana",
        .mensile: "Ogni mese",
        .annuale: "Ogni anno"
    ]
}

struct CalendarEntryEntity: AppEntity, Hashable {
    let id: UUID

    @Property(title: "Titolo")
    var title: String

    @Property(title: "Data e ora")
    var date: Date?

    @Property(title: "Categoria")
    var categoryName: String

    static var typeDisplayRepresentation = TypeDisplayRepresentation(name: "impegno")
    static var defaultQuery = CalendarEntryEntityQuery()

    var displayRepresentation: DisplayRepresentation {
        let when = date?.formatted(date: .abbreviated, time: .shortened) ?? "Senza data"
        return DisplayRepresentation(
            title: "\(title)",
            subtitle: "\(when) · \(categoryName)"
        )
    }

    static func == (lhs: CalendarEntryEntity, rhs: CalendarEntryEntity) -> Bool {
        lhs.id == rhs.id
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }

    @MainActor
    init(entry: CalendarEntry, category: AppCategory) {
        id = entry.id
        title = entry.title
        date = entry.date
        categoryName = category.name
    }
}

struct CalendarEntryEntityQuery: EntityStringQuery {
    func entities(for identifiers: [UUID]) async throws -> [CalendarEntryEntity] {
        await MainActor.run {
            let store = CalendarStore.shared
            return store.entries
                .filter { identifiers.contains($0.id) }
                .map { CalendarEntryEntity(entry: $0, category: store.category($0)) }
        }
    }

    func suggestedEntities() async throws -> [CalendarEntryEntity] {
        await MainActor.run {
            let store = CalendarStore.shared
            let now = Date()
            let sorted = store.entries.sorted {
                let left = $0.date ?? .distantFuture
                let right = $1.date ?? .distantFuture
                if (left < now) != (right < now) { return left >= now }
                return left < right
            }
            return sorted.prefix(40).map {
                CalendarEntryEntity(entry: $0, category: store.category($0))
            }
        }
    }

    func entities(matching string: String) async throws -> [CalendarEntryEntity] {
        let query = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return try await suggestedEntities() }

        return await MainActor.run {
            let store = CalendarStore.shared
            return store.entries
                .filter {
                    $0.title.localizedCaseInsensitiveContains(query) ||
                    $0.notes.localizedCaseInsensitiveContains(query)
                }
                .sorted { ($0.date ?? .distantFuture) < ($1.date ?? .distantFuture) }
                .prefix(40)
                .map { CalendarEntryEntity(entry: $0, category: store.category($0)) }
        }
    }
}

@MainActor
private enum OrganizzaIntentSupport {
    static func categoryID(named name: String?, store: CalendarStore) -> UUID {
        if let name = name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            if let exact = store.categories.first(where: { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }) {
                return exact.id
            }
            if let partial = store.categories.first(where: { $0.name.localizedCaseInsensitiveContains(name) }) {
                return partial.id
            }
            let category = AppCategory(name: name, hex: "8B929B")
            store.categories.append(category)
            return category.id
        }

        return store.categories.first(where: { $0.name.localizedCaseInsensitiveContains("Personale") })?.id
            ?? store.categories.first?.id
            ?? {
                let category = AppCategory(name: "Personale", hex: "8B929B")
                store.categories.append(category)
                return category.id
            }()
    }

    static func format(_ entry: CalendarEntry, store: CalendarStore) -> String {
        let category = store.category(entry).name
        guard let start = entry.date else {
            return "\(entry.title), senza data, categoria \(category)"
        }

        let startText = start.formatted(date: .complete, time: .shortened)
        if let end = entry.endDate,
           !Calendar.current.isDate(start, inSameDayAs: end) {
            return "\(entry.title), dal \(startText) al \(end.formatted(date: .complete, time: .shortened)), categoria \(category)"
        }
        if let end = entry.endDate {
            return "\(entry.title), il \(start.formatted(date: .complete, time: .omitted)), dalle \(start.formatted(date: .omitted, time: .shortened)) alle \(end.formatted(date: .omitted, time: .shortened)), categoria \(category)"
        }
        return "\(entry.title), il \(startText), categoria \(category)"
    }

    static func addOccurrences(
        title: String,
        categoryID: UUID,
        startDate: Date,
        endDate: Date?,
        notes: String,
        reminderEnabled: Bool,
        reminderHours: Int,
        recurrence: OrganizzaRepeat,
        recurrenceEnd: Date?,
        store: CalendarStore
    ) -> Int {
        let repeating = recurrence != .mai
        let limit = repeating
            ? max(startDate, recurrenceEnd ?? Calendar.current.date(byAdding: .year, value: 1, to: startDate) ?? startDate)
            : startDate
        let groupID = repeating ? UUID() : nil
        let duration = max(3600, (endDate ?? startDate.addingTimeInterval(3600)).timeIntervalSince(startDate))
        var cursor = startDate
        var count = 0

        repeat {
            let occurrence = CalendarEntry(
                id: UUID(),
                title: title,
                categoryID: categoryID,
                date: cursor,
                endDate: cursor.addingTimeInterval(duration),
                notes: notes,
                reminderEnabled: reminderEnabled,
                reminderHours: reminderHours,
                recurrenceGroupID: groupID,
                recurrenceFrequency: repeating ? recurrence.rawValue : nil,
                recurrenceEnd: repeating ? limit : nil
            )
            store.add(occurrence)
            count += 1

            guard repeating else { break }
            let component: Calendar.Component
            switch recurrence {
            case .mai: component = .day
            case .giornaliera: component = .day
            case .settimanale: component = .weekOfYear
            case .mensile: component = .month
            case .annuale: component = .year
            }
            guard let next = Calendar.current.date(byAdding: component, value: 1, to: cursor),
                  next > cursor else { break }
            cursor = next
        } while cursor <= limit

        return count
    }
}

struct CreateCalendarEntryIntent: AppIntent {
    static var openAppWhenRun: Bool = true
    static var title: LocalizedStringResource = "Aggiungi impegno senza data"
    static var description = IntentDescription("Aggiunge un impegno senza data a Organizza.")

    @Parameter(title: "Titolo", default: "")
    var titleText: String

    static var parameterSummary: some ParameterSummary {
        Summary("Aggiungi \(\.$titleText)")
    }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        var cleanTitle = titleText.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleanTitle.isEmpty {
            cleanTitle = try await $titleText.requestValue("Quale impegno vuoi aggiungere senza data?")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !cleanTitle.isEmpty else {
            return .result(dialog: "Non ho aggiunto nulla perché manca il titolo.")
        }
        let finalTitle = cleanTitle

        let message = await MainActor.run { () -> String in
            let store = CalendarStore.shared
            let categoryID = OrganizzaIntentSupport.categoryID(named: "Promemoria", store: store)
            let item = CalendarEntry(
                title: finalTitle,
                categoryID: categoryID,
                date: nil,
                endDate: nil,
                notes: "",
                reminderEnabled: false,
                reminderHours: 24
            )
            store.add(item)
            return "Ho aggiunto \(finalTitle) in Organizza senza data."
        }
        return .result(dialog: "\(message)")
    }
}

struct CreateDatedCalendarEntryIntent: AppIntent {
    static var openAppWhenRun: Bool = true
    static var title: LocalizedStringResource = "Pianifica impegno"
    static var description = IntentDescription("Crea un impegno in Organizza con data e ora.")

    @Parameter(title: "Titolo", default: "")
    var titleText: String

    @Parameter(title: "Data e ora")
    var startDate: Date?

    static var parameterSummary: some ParameterSummary {
        Summary("Pianifica \(\.$titleText)")
    }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        var cleanTitle = titleText.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleanTitle.isEmpty {
            cleanTitle = try await $titleText.requestValue("Qual è il titolo dell'impegno?")
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !cleanTitle.isEmpty else {
            return .result(dialog: "Non ho creato l'impegno perché manca il titolo.")
        }
        let finalTitle = cleanTitle
        let date = try await $startDate.requestValue("Per quando vuoi fissare \(finalTitle)?")
        let message = await MainActor.run { () -> String in
            let store = CalendarStore.shared
            let categoryID = OrganizzaIntentSupport.categoryID(named: "Promemoria", store: store)
            let item = CalendarEntry(
                title: finalTitle,
                categoryID: categoryID,
                date: date,
                endDate: date.addingTimeInterval(3600),
                notes: "",
                reminderEnabled: false,
                reminderHours: 24
            )
            store.add(item)
            return "Ho aggiunto \(finalTitle) in Organizza per \(date.formatted(date: .complete, time: .shortened))."
        }
        return .result(dialog: "\(message)")
    }
}

struct FindCalendarEntriesIntent: AppIntent {
    static var openAppWhenRun: Bool = true
    static var title: LocalizedStringResource = "Cerca impegni"
    static var description = IntentDescription("Trova gli impegni in una data oppure cerca un appuntamento per nome.")

    @Parameter(title: "Giorno")
    var day: Date?

    @Parameter(title: "Nome o parole da cercare")
    var searchTerm: String?

    @Parameter(title: "Categoria", description: "Per esempio Viaggi, Università o Lavoro")
    var categoryName: String?

    static var parameterSummary: some ParameterSummary {
        Summary("Cerca gli impegni") {
            \.$day
            \.$searchTerm
            \.$categoryName
        }
    }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let query = searchTerm?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let categoryQuery = categoryName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let targetDay = day ?? (query.isEmpty && categoryQuery.isEmpty ? Date() : nil)

        let message = await MainActor.run { () -> String in
            let store = CalendarStore.shared
            let calendar = Calendar.current
            var matches = store.entries.filter { entry in
                let matchesText = query.isEmpty ||
                    entry.title.localizedCaseInsensitiveContains(query) ||
                    entry.notes.localizedCaseInsensitiveContains(query)
                let matchesCategory = categoryQuery.isEmpty ||
                    store.category(entry).name.localizedCaseInsensitiveContains(categoryQuery)
                guard matchesText && matchesCategory else { return false }

                if let targetDay {
                    let startOfDay = calendar.startOfDay(for: targetDay)
                    let endOfDay = calendar.date(byAdding: .day, value: 1, to: startOfDay) ?? startOfDay
                    guard let eventStart = entry.date else { return false }
                    let eventEnd = entry.endDate ?? eventStart
                    return eventStart < endOfDay && eventEnd >= startOfDay
                }

                return entry.date == nil || (entry.endDate ?? entry.date ?? .distantPast) >= Date()
            }

            matches.sort {
                let left = $0.date ?? .distantFuture
                let right = $1.date ?? .distantFuture
                return left < right
            }

            if targetDay == nil {
                var seenSeries = Set<UUID>()
                matches = matches.filter { entry in
                    guard let group = entry.recurrenceGroupID, entry.sourceKind == nil else { return true }
                    return seenSeries.insert(group).inserted
                }
            }

            guard !matches.isEmpty else {
                if !categoryQuery.isEmpty {
                    return "Non risultano impegni nella categoria \(categoryQuery)."
                }
                if let targetDay {
                    if day == nil && query.isEmpty {
                        let today = calendar.startOfDay(for: Date())
                        let nextWeek = calendar.date(byAdding: .day, value: 7, to: today) ?? today
                        let next = store.entries
                            .filter { item in
                                guard let date = item.date else { return false }
                                return date >= today && date <= nextWeek && !item.completed
                            }
                            .sorted { ($0.date ?? .distantFuture) < ($1.date ?? .distantFuture) }
                        if let first = next.first {
                            return "Oggi non hai impegni. Il prossimo è: \(OrganizzaIntentSupport.format(first, store: store))."
                        }
                        return "Oggi non hai impegni e non risultano impegni nei prossimi sette giorni."
                    }
                    return "Non risultano impegni per il \(targetDay.formatted(date: .complete, time: .omitted))."
                }
                return "Non trovo impegni corrispondenti a \(query)."
            }

            let shown = matches.prefix(8).map { OrganizzaIntentSupport.format($0, store: store) }
            if day == nil && query.isEmpty && !categoryQuery.isEmpty {
                return "Hai \(matches.count) impegni nella categoria \(categoryQuery). \(shown.joined(separator: ". "))."
            }
            if day == nil && query.isEmpty && categoryQuery.isEmpty {
                return "Oggi hai \(matches.count) impegni. \(shown.joined(separator: ". "))."
            }
            if matches.count == 1 {
                return "Ho trovato: \(shown[0])."
            }
            return "Ho trovato \(matches.count) impegni. \(shown.joined(separator: ". "))."
        }
        return .result(dialog: "\(message)")
    }
}

struct FindSpecificEntryIntent: AppIntent {
    static var openAppWhenRun: Bool = true
    static var title: LocalizedStringResource = "Quando ho un impegno?"
    static var description = IntentDescription("Trova un impegno per nome e comunica data e orario.")

    @Parameter(title: "Impegno")
    var entry: CalendarEntryEntity

    static var parameterSummary: some ParameterSummary {
        Summary("Quando ho \(\.$entry)?")
    }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let message = await MainActor.run { () -> String in
            let store = CalendarStore.shared
            guard let item = store.entries.first(where: { $0.id == entry.id }) else {
                return "Non trovo più questo impegno in Organizza."
            }
            guard let date = item.date else {
                return "\(item.title) è salvato senza data e orario."
            }
            let time = date.formatted(date: .complete, time: .shortened)
            if let end = item.endDate {
                return "\(item.title) è in programma per \(time), fino alle \(end.formatted(date: .omitted, time: .shortened))."
            }
            return "\(item.title) è in programma per \(time)."
        }
        return .result(dialog: "\(message)")
    }
}

struct UpdateCalendarEntryIntent: AppIntent {
    static var openAppWhenRun: Bool = true
    static var title: LocalizedStringResource = "Modifica impegno"
    static var description = IntentDescription("Modifica titolo, data, orario, note, categoria o notifiche di un impegno.")

    @Parameter(title: "Impegno da modificare")
    var entry: CalendarEntryEntity

    @Parameter(title: "Nuovo titolo")
    var newTitle: String?

    @Parameter(title: "Nuova data e ora di inizio")
    var newDate: Date?

    @Parameter(title: "Nuova data e ora di fine")
    var newEndDate: Date?

    @Parameter(title: "Nuove note")
    var newNotes: String?

    @Parameter(title: "Nuova categoria")
    var newCategory: String?

    @Parameter(title: "Attiva o disattiva la notifica")
    var newReminderEnabled: Bool?

    @Parameter(title: "Ore di anticipo")
    var newReminderHours: Int?

    @Parameter(title: "Modifica tutta la serie", default: false)
    var entireSeries: Bool

    static var parameterSummary: some ParameterSummary {
        Summary("Modifica \(\.$entry)") {
            \.$newTitle
            \.$newDate
            \.$newEndDate
            \.$newNotes
            \.$newCategory
            \.$newReminderEnabled
            \.$newReminderHours
        }
    }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard newTitle != nil || newDate != nil || newEndDate != nil ||
              newNotes != nil || newCategory != nil ||
              newReminderEnabled != nil || newReminderHours != nil else {
            return .result(dialog: "Dimmi cosa vuoi modificare: titolo, data, orario, note, categoria o notifica.")
        }

        let message = await MainActor.run { () -> String in
            let store = CalendarStore.shared
            guard let selected = store.entries.first(where: { $0.id == entry.id }) else {
                return "Non trovo più questo impegno in Organizza."
            }
            guard selected.sourceKind == nil else {
                return "Questo elemento proviene da Apple Promemoria o dalla Rubrica. La sincronizzazione è a senso unico: per modificarlo devi intervenire nell'app Apple di origine."
            }

            let title = newTitle?.trimmingCharacters(in: .whitespacesAndNewlines)
            let finalTitle = (title?.isEmpty == false) ? title! : selected.title
            let categoryID = newCategory == nil
                ? selected.categoryID
                : OrganizzaIntentSupport.categoryID(named: newCategory, store: store)
            let reminderHours = newReminderHours.map { [1, 24, 48, 168].contains($0) ? $0 : 24 } ?? selected.reminderHours

            if entireSeries, let groupID = selected.recurrenceGroupID {
                let series = store.entries.filter { $0.recurrenceGroupID == groupID && $0.sourceKind == nil }
                guard let first = series.compactMap({ item -> (CalendarEntry, Date)? in
                    guard let date = item.date else { return nil }
                    return (item, date)
                }).min(by: { $0.1 < $1.1 })?.0,
                      let originalStart = first.date else {
                    return "Non riesco a ricostruire la serie da modificare."
                }

                let frequency = first.recurrenceFrequency ?? selected.recurrenceFrequency ?? "Settimanale"
                let oldRecurrenceEnd = first.recurrenceEnd ?? series.compactMap(\.date).max() ?? originalStart
                let newStart = newDate ?? originalStart
                let shift = newStart.timeIntervalSince(originalStart)
                let recurrenceEnd = max(newStart, oldRecurrenceEnd.addingTimeInterval(shift))
                let oldEnd = first.endDate ?? originalStart.addingTimeInterval(3600)
                let defaultDuration = max(3600, oldEnd.timeIntervalSince(originalStart))
                let duration = newEndDate.map { max(3600, $0.timeIntervalSince(newStart)) } ?? defaultDuration
                let reminderEnabled = newReminderEnabled ?? first.reminderEnabled
                let notes = newNotes ?? first.notes

                store.delete(selected)
                var cursor = newStart
                var firstOccurrence = true
                var created = 0
                let step: Calendar.Component = frequency == "Giornaliera" ? .day :
                    frequency == "Settimanale" ? .weekOfYear :
                    frequency == "Mensile" ? .month : .year

                while cursor <= recurrenceEnd {
                    let item = CalendarEntry(
                        id: firstOccurrence ? first.id : UUID(),
                        title: finalTitle,
                        categoryID: categoryID,
                        date: cursor,
                        endDate: cursor.addingTimeInterval(duration),
                        notes: notes,
                        reminderEnabled: reminderEnabled,
                        reminderHours: reminderHours,
                        completed: false,
                        recurrenceGroupID: groupID,
                        recurrenceFrequency: frequency,
                        recurrenceEnd: recurrenceEnd
                    )
                    store.add(item)
                    created += 1
                    firstOccurrence = false
                    guard let next = Calendar.current.date(byAdding: step, value: 1, to: cursor),
                          next > cursor else { break }
                    cursor = next
                }
                return "Ho aggiornato tutta la serie di \(finalTitle): \(created) occorrenze."
            }

            var updated = selected
            updated.title = finalTitle
            if let newDate {
                let oldStart = selected.date ?? newDate
                let oldEnd = selected.endDate ?? oldStart.addingTimeInterval(3600)
                let duration = max(3600, oldEnd.timeIntervalSince(oldStart))
                updated.date = newDate
                updated.endDate = newEndDate ?? newDate.addingTimeInterval(duration)
            } else if let newEndDate {
                updated.endDate = newEndDate
            } else if updated.date != nil, updated.endDate == nil {
                updated.endDate = updated.date!.addingTimeInterval(3600)
            }
            if let newNotes { updated.notes = newNotes }
            updated.categoryID = categoryID
            if let newReminderEnabled { updated.reminderEnabled = newReminderEnabled }
            updated.reminderHours = reminderHours
            store.update(updated)
            return "Ho modificato \(updated.title). \(OrganizzaIntentSupport.format(updated, store: store))."
        }

        return .result(dialog: "\(message)")
    }
}

struct DeleteCalendarEntryIntent: AppIntent {
    static var openAppWhenRun: Bool = true
    static var parameterSummary: some ParameterSummary {
        Summary("Elimina \(\.$entry)")
    }
    static var title: LocalizedStringResource = "Elimina impegno"
    static var description = IntentDescription("Elimina un impegno da Organizza. Se è ricorrente, elimina tutta la serie.")

    @Parameter(title: "Impegno da eliminare")
    var entry: CalendarEntryEntity

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let details = await MainActor.run { () -> (String, Bool, Bool) in
            let store = CalendarStore.shared
            guard let selected = store.entries.first(where: { $0.id == entry.id }) else {
                return ("Non trovo più questo impegno in Organizza.", false, false)
            }
            if selected.sourceKind != nil {
                return ("Questo elemento proviene da Apple Promemoria o dalla Rubrica e non può essere eliminato da Organizza, perché la sincronizzazione è a senso unico.", false, false)
            }
            let recurring = selected.recurrenceGroupID != nil
            return (selected.title, recurring, true)
        }

        guard details.2 else {
            return .result(dialog: "\(details.0)")
        }

        if #available(iOS 18.0, *) {
            try await requestConfirmation(
                actionName: .custom(acceptLabel: "Elimina", acceptAlternatives: [], denyLabel: "Annulla", denyAlternatives: [], destructive: true),
                dialog: "Vuoi eliminare \(details.0)\(details.1 ? " e tutte le sue ripetizioni" : "")?"
            )
        } else {
            try await requestConfirmation()
        }

        let result = await MainActor.run { () -> String in
            let store = CalendarStore.shared
            guard let selected = store.entries.first(where: { $0.id == entry.id }) else {
                return "L'impegno non è più presente in Organizza."
            }
            store.delete(selected)
            return details.1
                ? "Ho eliminato \(details.0) e tutte le occorrenze della serie."
                : "Ho eliminato \(details.0)."
        }
        return .result(dialog: "\(result)")
    }
}

struct CompleteCalendarEntryIntent: AppIntent {
    static var openAppWhenRun: Bool = true
    static var parameterSummary: some ParameterSummary {
        Summary("Completa \(\.$entry)") {
            \.$entireSeries
        }
    }
    static var title: LocalizedStringResource = "Completa impegno"
    static var description = IntentDescription("Segna un impegno come completato. Per una serie ricorrente puoi completare tutte le occorrenze.")

    @Parameter(title: "Impegno")
    var entry: CalendarEntryEntity

    @Parameter(title: "Completa tutta la serie", default: false)
    var entireSeries: Bool

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let message = await MainActor.run { () -> String in
            let store = CalendarStore.shared
            guard let selected = store.entries.first(where: { $0.id == entry.id }) else {
                return "Non trovo più questo impegno in Organizza."
            }
            guard selected.sourceKind == nil else {
                return "Questo elemento proviene da Apple Promemoria o dalla Rubrica. Per completarlo devi usare l'app Apple di origine."
            }

            let targets: [CalendarEntry]
            if entireSeries, let groupID = selected.recurrenceGroupID {
                targets = store.entries.filter { $0.recurrenceGroupID == groupID && $0.sourceKind == nil }
            } else {
                targets = [selected]
            }

            for var item in targets {
                item.completed = true
                store.update(item)
            }

            return entireSeries && selected.recurrenceGroupID != nil
                ? "Ho segnato come completate tutte le occorrenze di \(selected.title)."
                : "Ho segnato \(selected.title) come completato."
        }
        return .result(dialog: "\(message)")
    }
}

struct OrganizzaShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {

            AppShortcut(
                intent: CreateCalendarEntryIntent(),
                phrases: [
                    "Aggiungi un impegno in \(.applicationName)",
                    "Crea un evento in \(.applicationName)"
                ],
                shortTitle: "Aggiungi impegno",
                systemImageName: "calendar.badge.plus"
            )
            AppShortcut(
                intent: CreateDatedCalendarEntryIntent(),
                phrases: [
                    "Pianifica un impegno in \(.applicationName)",
                    "Aggiungi un impegno con data in \(.applicationName)"
                ],
                shortTitle: "Pianifica impegno",
                systemImageName: "calendar.badge.plus"
            )
            AppShortcut(
                intent: FindCalendarEntriesIntent(),
                phrases: [
                    "Cerca un impegno in \(.applicationName)",
                    "Dimmi i miei impegni con \(.applicationName)",
                    "Mostrami tutti gli eventi della categoria \(\.$categoryName) in \(.applicationName)"
                ],
                shortTitle: "Cerca impegni",
                systemImageName: "magnifyingglass"
            )
            AppShortcut(
                intent: FindSpecificEntryIntent(),
                phrases: [
                    "A che ora ho \(\.$entry) con \(.applicationName)",
                    "Quando ho \(\.$entry) in \(.applicationName)"
                ],
                shortTitle: "Quando ho l'impegno?",
                systemImageName: "clock"
            )
            AppShortcut(
                intent: UpdateCalendarEntryIntent(),
                phrases: [
                    "Modifica \(\.$entry) in \(.applicationName)",
                    "Sposta \(\.$entry) con \(.applicationName)"
                ],
                shortTitle: "Modifica impegno",
                systemImageName: "calendar"
            )
            AppShortcut(
                intent: DeleteCalendarEntryIntent(),
                phrases: [
                    "Elimina \(\.$entry) in \(.applicationName)",
                    "Cancella \(\.$entry) con \(.applicationName)"
                ],
                shortTitle: "Elimina impegno",
                systemImageName: "calendar.badge.minus"
            )
            AppShortcut(
                intent: CompleteCalendarEntryIntent(),
                phrases: [
                    "Completa \(\.$entry) in \(.applicationName)",
                    "Segna \(\.$entry) come fatto con \(.applicationName)"
                ],
                shortTitle: "Completa impegno",
                systemImageName: "checkmark.circle"
            )

    }
}
