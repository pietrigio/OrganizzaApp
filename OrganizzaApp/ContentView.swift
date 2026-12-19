import SwiftUI
import UserNotifications
import EventKit
import Contacts

struct AppCategory: Identifiable, Codable, Hashable {
    var id = UUID()
    var name: String
    var hex: String
    var emoji: String? = nil

    var isSystemManaged: Bool {
        let normalized = name.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return normalized.contains("compleann")
            || normalized.contains("birthday")
            || normalized.contains("festivita")
            || normalized.contains("holiday")
    }

    var notificationEmoji: String {
        if let emoji, !emoji.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return emoji
        }
        let normalized = name.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
        if normalized.contains("universita") { return "🎓" }
        if normalized.contains("viagg") { return "✈️" }
        if normalized.contains("svago") { return "🎉" }
        if normalized.contains("lavoro") { return "💼" }
        if normalized.contains("promemoria") { return "🔔" }
        if normalized.contains("compleann") || normalized.contains("birthday") { return "🎂" }
        if normalized.contains("festivit") || normalized.contains("holiday") { return "🎊" }
        if normalized.contains("personal") { return "👤" }
        return "📅"
    }
}

struct CalendarEntry: Identifiable, Codable, Hashable {
    var id = UUID()
    var isReadOnly: Bool { sourceKind == "birthday" || sourceKind == "holiday" }
    var title: String
    var categoryID: UUID
    var date: Date?
    var endDate: Date?
    var notes = ""
    var reminderEnabled = false
    var reminderHours = 0
    var reminderDate: Date? = nil
    var isAllDay: Bool? = nil
    var completed = false
    var sourceIdentifier: String? = nil
    var sourceKind: String? = nil
    var recurrenceGroupID: UUID? = nil
    var recurrenceSeriesID: UUID? = nil
    var recurrenceOriginSeriesIdentifier: String? = nil
    var recurrenceFrequency: String? = nil
    var recurrenceEnd: Date? = nil
    var needsReview: Bool? = nil
    var sourceTitle: String? = nil
    var sourceExternalIdentifier: String? = nil
    var sourceSeriesIdentifier: String? = nil
}


private func normalizedImportedHolidayTitle(_ title: String?) -> String {
    let folded = (title ?? "").folding(
        options: [.diacriticInsensitive, .caseInsensitive],
        locale: Locale(identifier: "it_IT")
    )
    let words = folded.unicodeScalars.map { scalar -> String in
        CharacterSet.alphanumerics.contains(scalar) ? String(scalar) : " "
    }
    return words.joined()
        .split(whereSeparator: \.isWhitespace)
        .joined(separator: " ")
}

private func isFullCivilDayTimeBlock(
    startDate: Date,
    endDate: Date?,
    calendar: Calendar
) -> Bool {
    guard let endDate else { return false }
    let startComponents = calendar.dateComponents([.hour, .minute], from: startDate)
    guard startComponents.hour == 0, startComponents.minute == 0 else { return false }

    let dayStart = calendar.startOfDay(for: startDate)
    guard let followingDay = calendar.date(byAdding: .day, value: 1, to: dayStart) else {
        return false
    }

    let endComponents = calendar.dateComponents([.hour, .minute], from: endDate)
    let endsAtLastMinute = calendar.isDate(endDate, inSameDayAs: dayStart)
        && endComponents.hour == 23
        && (endComponents.minute ?? 0) >= 58
    let endsAtNextMidnight = calendar.isDate(endDate, inSameDayAs: followingDay)
        && endComponents.hour == 0
        && endComponents.minute == 0

    return endsAtLastMinute || endsAtNextMidnight
}

private func isHolidayCategoryName(_ name: String?) -> Bool {
    let normalized = normalizedImportedHolidayTitle(name)
    return normalized.contains("festivita") || normalized.contains("holiday")
}

private func isBirthdayCategoryName(_ name: String?) -> Bool {
    let normalized = normalizedImportedHolidayTitle(name)
    return normalized.contains("compleann") || normalized.contains("birthday")
}

private func isSquareCalendarEventTag(_ entry: CalendarEntry, category: AppCategory) -> Bool {
    isHolidayCategoryName(category.name)
        || isBirthdayCategoryName(category.name)
        || entry.sourceKind == "holiday"
        || entry.sourceKind == "birthday"
}

private func holidayAllDayEndDate(from startDate: Date, sourceEndDate: Date?) -> Date {
    let calendar = Calendar.current
    let startOfDay = calendar.startOfDay(for: startDate)
    guard let sourceEndDate else {
        return calendar.date(byAdding: .day, value: 1, to: startOfDay) ?? startOfDay
    }

    let endOfDay = calendar.startOfDay(for: sourceEndDate)
    let dayDifference = max(0, calendar.dateComponents([.day], from: startOfDay, to: endOfDay).day ?? 0)
    let endTime = calendar.dateComponents([.hour, .minute, .second], from: sourceEndDate)
    let endsAtMidnight = endTime.hour == 0 && endTime.minute == 0 && endTime.second == 0
    let inclusiveDays = max(1, dayDifference + (dayDifference > 0 && !endsAtMidnight ? 1 : 0))

    return calendar.date(byAdding: .day, value: inclusiveDays, to: startOfDay)
        ?? (calendar.date(byAdding: .day, value: 1, to: startOfDay) ?? startOfDay)
}

private func holidayOccurrenceKey(title: String?, date: Date?) -> String? {
    guard let date else { return nil }
    let normalizedTitle = normalizedImportedHolidayTitle(title)
    guard !normalizedTitle.isEmpty else { return nil }
    let components = Calendar.current.dateComponents([.year, .month, .day], from: date)
    guard let year = components.year, let month = components.month, let day = components.day else {
        return nil
    }
    return "\(normalizedTitle)::\(year)-\(month)-\(day)"
}

private func normalizingAndDeduplicatingImportedHolidays(
    _ entries: [CalendarEntry],
    categories: [AppCategory]
) -> [CalendarEntry] {
    let normalizedEntries = entries.map { original -> CalendarEntry in
        var entry = original
        let categoryName = categories.first(where: { $0.id == entry.categoryID })?.name
        let importedHoliday = entry.sourceKind == "holiday"
            || ((entry.sourceKind == "event" || entry.sourceKind == nil)
                && entry.sourceIdentifier != nil
                && isHolidayCategoryName(categoryName))

        guard importedHoliday else { return entry }

        if let originalDate = entry.date {
            let startOfDay = Calendar.current.startOfDay(for: originalDate)
            entry.date = startOfDay
            entry.endDate = holidayAllDayEndDate(from: originalDate, sourceEndDate: entry.endDate)
        }
        entry.isAllDay = true
        entry.sourceKind = "holiday"
        entry.needsReview = false
        return entry
    }

    var seenKeys = Set<String>()
    var result: [CalendarEntry] = []
    result.reserveCapacity(normalizedEntries.count)

    for entry in normalizedEntries {
        guard entry.sourceKind == "holiday",
              let key = holidayOccurrenceKey(title: entry.title, date: entry.date) else {
            result.append(entry)
            continue
        }

        // Una festività identifica un solo impegno per titolo e giorno,
        // anche quando due calendari Apple la forniscono entrambi all-day.
        guard seenKeys.insert(key).inserted else { continue }
        result.append(entry)
    }

    return result
}

private func isHolidayCalendarName(_ name: String) -> Bool {
    let normalized = normalizedImportedHolidayTitle(name)
    return normalized.contains("festivita") || normalized.contains("holiday")
}

private func isSpecialCalendarEntry(
    _ entry: CalendarEntry,
    categories: [AppCategory]
) -> Bool {
    if entry.sourceKind == "holiday" || entry.sourceKind == "birthday" {
        return true
    }
    let categoryName = categories.first(where: { $0.id == entry.categoryID })?.name
    return isHolidayCategoryName(categoryName) || isBirthdayCategoryName(categoryName)
}

private func specialOccurrenceGroupKey(
    for entry: CalendarEntry,
    categories: [AppCategory]
) -> String? {
    guard isSpecialCalendarEntry(entry, categories: categories) else { return nil }

    let categoryName = categories.first(where: { $0.id == entry.categoryID })?.name
    let isBirthday = entry.sourceKind == "birthday" || isBirthdayCategoryName(categoryName)
    let normalizedTitle = normalizedImportedHolidayTitle(entry.title)
    guard !normalizedTitle.isEmpty else { return nil }

    if isBirthday {
        // La sincronizzazione Rubrica salva l'identificativo come contactID-anno.
        // Togliendo l'anno raggruppiamo le occorrenze dello stesso contatto.
        if let sourceID = entry.sourceIdentifier,
           let suffixRange = sourceID.range(of: #"-\d{4}$"#, options: .regularExpression) {
            return "birthday::\(sourceID[..<suffixRange.lowerBound])"
        }
        return "birthday::\(normalizedTitle)"
    }

    return "holiday::\(normalizedTitle)"
}

private func holidayCivilDayKey(_ date: Date, calendar: Calendar = .current) -> String {
    let components = calendar.dateComponents([.year, .month, .day], from: date)
    return "\(components.year ?? 0)-\(components.month ?? 0)-\(components.day ?? 0)"
}

private func easterSundayDate(for year: Int, calendar: Calendar = .current) -> Date? {
    // Computus gregoriano (Meeus/Jones/Butcher).
    let a = year % 19
    let b = year / 100
    let c = year % 100
    let d = b / 4
    let e = b % 4
    let f = (b + 8) / 25
    let g = (b - f + 1) / 3
    let h = (19 * a + b - d - g + 15) % 30
    let i = c / 4
    let k = c % 4
    let l = (32 + 2 * e + 2 * i - h - k) % 7
    let m = (a + 11 * h + 22 * l) / 451
    let value = h + l - 7 * m + 114
    let month = value / 31
    let day = (value % 31) + 1

    return calendar.date(from: DateComponents(year: year, month: month, day: day))
}

private func italianNationalHolidayFallbackEntries(
    years: ClosedRange<Int>,
    categoryID: UUID,
    existingEntries: [CalendarEntry],
    calendar: Calendar = .current
) -> [CalendarEntry] {
    let existingDays = Set(existingEntries.compactMap { entry -> String? in
        guard entry.sourceKind == "holiday", let date = entry.date else { return nil }
        return holidayCivilDayKey(date, calendar: calendar)
    })

    var generated: [CalendarEntry] = []
    for year in years {
        var dates: [(String, Date)] = []
        let fixed: [(String, Int, Int)] = [
            ("Capodanno", 1, 1),
            ("Epifania", 1, 6),
            ("Festa della Liberazione", 4, 25),
            ("Festa dei Lavoratori", 5, 1),
            ("Festa della Repubblica", 6, 2),
            ("Ferragosto", 8, 15),
            ("Tutti i Santi", 11, 1),
            ("Immacolata Concezione", 12, 8),
            ("Natale di Gesù", 12, 25),
            ("Santo Stefano", 12, 26)
        ]

        for (title, month, day) in fixed {
            if let date = calendar.date(from: DateComponents(year: year, month: month, day: day)) {
                dates.append((title, date))
            }
        }

        if let easter = easterSundayDate(for: year, calendar: calendar) {
            dates.append(("Pasqua", easter))
            if let easterMonday = calendar.date(byAdding: .day, value: 1, to: easter) {
                dates.append(("Lunedì dell'Angelo", easterMonday))
            }
        }

        for (title, rawDate) in dates {
            let start = calendar.startOfDay(for: rawDate)
            let dayKey = holidayCivilDayKey(start, calendar: calendar)
            // Se EventKit ha già restituito una festività per quel giorno,
            // non aggiunge una seconda rappresentazione sintetica.
            guard !existingDays.contains(dayKey),
                  let end = calendar.date(byAdding: .day, value: 1, to: start) else {
                continue
            }

            let components = calendar.dateComponents([.year, .month, .day], from: start)
            let identifier = "organizza-italian-holiday-\(components.year ?? year)-\(components.month ?? 0)-\(components.day ?? 0)"
            generated.append(CalendarEntry(
                title: title,
                categoryID: categoryID,
                date: start,
                endDate: end,
                isAllDay: true,
                sourceIdentifier: identifier,
                sourceKind: "holiday",
                needsReview: false,
                sourceTitle: title
            ))
        }
    }

    return generated
}

@MainActor final class CalendarStore: ObservableObject {
    static let shared = CalendarStore()
    @Published var categories: [AppCategory] { didSet { persist() } }
    @Published var entries: [CalendarEntry] { didSet { persist() } }
    private let categoryKey = "organizza.categories"
    private let entryKey = "organizza.entries"
    private let excludedCalendarEventKey = "organizza.excludedCalendarEventIDs"
    private let excludedCalendarSeriesKey = "organizza.excludedCalendarSeriesIDs"
    private let excludedReminderKey = "organizza.excludedReminderIDs"
    private var excludedCalendarEventIDs: Set<String>
    private var excludedCalendarSeriesIDs: Set<String>
    private var excludedReminderIDs: Set<String>
    private var notificationRefreshTask: Task<Void, Never>?
    private let maximumPendingNotifications = 60

    init() {
        let d = UserDefaults.standard
        excludedCalendarEventIDs = Set(d.stringArray(forKey: excludedCalendarEventKey) ?? [])
        excludedCalendarSeriesIDs = Set(d.stringArray(forKey: excludedCalendarSeriesKey) ?? [])
        excludedReminderIDs = Set(d.stringArray(forKey: excludedReminderKey) ?? [])
        let loadedCategories: [AppCategory]
        if let data = d.data(forKey: categoryKey), let value = try? JSONDecoder().decode([AppCategory].self, from: data) {
            loadedCategories = value
        } else {
            loadedCategories = [AppCategory(name: "Predefinito", hex: "8B929B"), AppCategory(name: "Università", hex: "3988DB"), AppCategory(name: "Viaggi", hex: "D6A64B"), AppCategory(name: "Svago", hex: "A875C9"), AppCategory(name: "Lavoro", hex: "42A878"), AppCategory(name: "Promemoria", hex: "E56A63"), AppCategory(name: "Personale", hex: "8B929B"), AppCategory(name: "Compleanni", hex: "D98AA7")]
        }
        categories = loadedCategories
        if let data = d.data(forKey: entryKey), let value = try? JSONDecoder().decode([CalendarEntry].self, from: data) {
            let migratedEntries = value.map { item in
                var migrated = item
                if migrated.recurrenceSeriesID == nil {
                    migrated.recurrenceSeriesID = migrated.recurrenceGroupID
                }
                if migrated.recurrenceOriginSeriesIdentifier == nil {
                    migrated.recurrenceOriginSeriesIdentifier = migrated.sourceSeriesIdentifier
                }
                // The one-week option was removed; migrate saved entries to the closest supported advance.
                if migrated.reminderDate == nil && migrated.reminderHours == 168 {
                    migrated.reminderHours = 24
                }
                // Imported items had a legacy 24-hour default, not an explicit user choice.
                if migrated.sourceKind == "reminder",
                   migrated.reminderDate == nil,
                   migrated.reminderHours == 24 {
                    migrated.reminderHours = 0
                }
                if migrated.sourceKind == "event",
                   !migrated.reminderEnabled,
                   migrated.reminderDate == nil,
                   migrated.reminderHours == 24 {
                    migrated.reminderHours = 0
                }
                if migrated.sourceKind == "birthday", let birthdayDate = migrated.date {
                    let dayStart = Calendar.current.startOfDay(for: birthdayDate)
                    migrated.date = dayStart
                    migrated.endDate = Calendar.current.date(byAdding: .day, value: 1, to: dayStart)
                        ?? dayStart.addingTimeInterval(86400)
                    migrated.isAllDay = true
                }
                return migrated
            }
            // Normalizza tutte le festività importate come giornata intera e
            // conserva un solo evento per titolo e data, anche se entrambe le
            // copie erano già state salvate come all-day.
            let cleanedEntries = normalizingAndDeduplicatingImportedHolidays(
                migratedEntries,
                categories: loadedCategories
            )
            entries = cleanedEntries
            if cleanedEntries != value,
               let cleanedData = try? JSONEncoder().encode(cleanedEntries) {
                d.set(cleanedData, forKey: entryKey)
            }
        } else {
            entries = []
        }
        if !categories.contains(where: { $0.name == "Predefinito" }) {
            categories.insert(AppCategory(name: "Predefinito", hex: "8B929B"), at: 0)
        }
    }
    func ensureDefaultCategory() -> UUID {
        if let existing = categories.first(where: { $0.name == "Predefinito" }) { return existing.id }
        let category = AppCategory(name: "Predefinito", hex: "8B929B")
        categories.insert(category, at: 0)
        return category.id
    }
    func isCalendarEventExcluded(_ identifier: String) -> Bool {
        excludedCalendarEventIDs.contains(identifier)
    }
    func excludeCalendarEvent(_ identifier: String) {
        excludedCalendarEventIDs.insert(identifier)
        UserDefaults.standard.set(Array(excludedCalendarEventIDs), forKey: excludedCalendarEventKey)
    }
    func isCalendarSeriesExcluded(_ identifier: String) -> Bool {
        excludedCalendarSeriesIDs.contains(identifier)
    }
    func excludeCalendarSeries(_ identifier: String) {
        excludedCalendarSeriesIDs.insert(identifier)
        UserDefaults.standard.set(Array(excludedCalendarSeriesIDs), forKey: excludedCalendarSeriesKey)
    }
    func isReminderExcluded(_ identifier: String) -> Bool {
        excludedReminderIDs.contains(identifier)
    }
    func excludeReminder(_ identifier: String) {
        guard !identifier.isEmpty else { return }
        excludedReminderIDs.insert(identifier)
        UserDefaults.standard.set(Array(excludedReminderIDs), forKey: excludedReminderKey)
    }
    func persist() {
        if let data = try? JSONEncoder().encode(categories) { UserDefaults.standard.set(data, forKey: categoryKey) }
        if let data = try? JSONEncoder().encode(entries) { UserDefaults.standard.set(data, forKey: entryKey) }
    }
    func category(_ entry: CalendarEntry) -> AppCategory {
        categories.first(where: { $0.id == entry.categoryID })
            ?? categories.first
            ?? AppCategory(name: "Altro", hex: "999999")
    }

    private func eventStartDescription(for entry: CalendarEntry) -> String {
        guard let eventDate = entry.date else { return "Data da definire." }

        let calendar = Calendar.current
        let dateText: String
        if calendar.isDateInToday(eventDate) {
            dateText = "oggi"
        } else if calendar.isDateInTomorrow(eventDate) {
            dateText = "domani"
        } else {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "it_IT")
            formatter.dateFormat = "EEEE d MMMM"
            dateText = formatter.string(from: eventDate)
        }

        if entry.isAllDay == true {
            return "Inizia \(dateText), tutto il giorno."
        }

        let timeFormatter = DateFormatter()
        timeFormatter.locale = Locale(identifier: "it_IT")
        timeFormatter.timeStyle = .short
        return "Inizia \(dateText) alle \(timeFormatter.string(from: eventDate))."
    }

    private func notificationContent(for entry: CalendarEntry) -> UNMutableNotificationContent {
        let category = category(entry)
        let content = UNMutableNotificationContent()
        content.title = "\(category.notificationEmoji) \(entry.title)"
        // La seconda riga (sottotitolo) viene intenzionalmente eliminata.
        // Il corpo mostra sempre l'inizio reale dell'evento, anche con anticipo personalizzato.
        content.body = eventStartDescription(for: entry)
        content.sound = .default
        content.interruptionLevel = .timeSensitive
        content.relevanceScore = 1.0
        content.threadIdentifier = "organizza-category-\(category.id.uuidString)"
        content.summaryArgument = category.name
        content.userInfo = ["entryID": entry.id.uuidString]
        return content
    }

    private func birthdayRequest(
        for groupID: UUID,
        entries groupEntries: [CalendarEntry]
    ) -> (fireDate: Date, request: UNNotificationRequest)? {
        let birthdays = groupEntries.filter { $0.sourceKind == "birthday" }
            .sorted { ($0.date ?? .distantFuture) < ($1.date ?? .distantFuture) }
        guard let first = birthdays.first, let birthdayDate = first.date else { return nil }

        let calendar = Calendar.current
        let monthDay = calendar.dateComponents([.month, .day], from: birthdayDate)
        guard let month = monthDay.month, let day = monthDay.day,
              birthdays.allSatisfy({
                  guard let date = $0.date else { return false }
                  let components = calendar.dateComponents([.month, .day], from: date)
                  return components.month == month && components.day == day
              }) else { return nil }

        var triggerComponents = DateComponents()
        triggerComponents.calendar = calendar
        triggerComponents.month = month
        triggerComponents.day = day
        triggerComponents.hour = 0
        triggerComponents.minute = 0
        triggerComponents.second = 0

        let trigger = UNCalendarNotificationTrigger(dateMatching: triggerComponents, repeats: true)
        guard let nextFireDate = trigger.nextTriggerDate(), nextFireDate > Date() else { return nil }

        let category = category(first)
        let personName = first.title.replacingOccurrences(of: "Compleanno di ", with: "")
        let content = UNMutableNotificationContent()
        content.title = "🎂 Compleanno di \(personName)"
        content.body = "Oggi è il compleanno di \(personName)!"
        content.sound = .default
        content.interruptionLevel = .timeSensitive
        content.relevanceScore = 1.0
        content.threadIdentifier = "organizza-birthdays"
        content.summaryArgument = category.name
        content.userInfo = ["entryID": first.id.uuidString, "sourceKind": "birthday"]

        let request = UNNotificationRequest(
            identifier: "organizza-birthday-\(groupID.uuidString)",
            content: content,
            trigger: trigger
        )
        return (nextFireDate, request)
    }

    func add(_ entry: CalendarEntry) {
        entries.append(entry)
        refreshNotifications()
    }
    func update(_ entry: CalendarEntry) {
        if let i = entries.firstIndex(where: { $0.id == entry.id }) { entries[i] = entry }
        refreshNotifications()
    }
    func applyChanges(replacing replacements: [CalendarEntry], deleting idsToDelete: Set<UUID> = []) {
        let replacementIDs = Set(replacements.map(\.id))
        let affectedIDs = replacementIDs.union(idsToDelete)
        entries.removeAll { affectedIDs.contains($0.id) }
        entries.append(contentsOf: replacements)
        refreshNotifications()
    }
    func delete(
        _ entry: CalendarEntry,
        scope: RecurrenceDeleteScope,
        excludeReminderFromFutureImports: Bool = true
    ) {
        let targets: [CalendarEntry]
        switch scope {
        case .occurrence:
            targets = [entry]
        case .segment:
            guard let groupID = entry.recurrenceGroupID else {
                targets = [entry]
                break
            }
            targets = entries.filter {
                $0.recurrenceGroupID == groupID &&
                ($0.sourceKind == nil || $0.sourceKind == "event")
            }
        case .series:
            let seriesID = entry.recurrenceSeriesID ?? entry.recurrenceGroupID
            guard let seriesID else {
                targets = [entry]
                break
            }
            targets = entries.filter {
                ($0.recurrenceSeriesID ?? $0.recurrenceGroupID) == seriesID &&
                ($0.sourceKind == nil || $0.sourceKind == "event")
            }
        }

        let importedSeriesIDs = Set(targets.flatMap {
            [$0.sourceSeriesIdentifier, $0.recurrenceOriginSeriesIdentifier].compactMap { $0 }
        })
        for identifier in importedSeriesIDs {
            excludeCalendarSeries(identifier)
        }
        for target in targets where target.sourceKind == "event" {
            if let sourceIdentifier = target.sourceIdentifier {
                excludeCalendarEvent(sourceIdentifier)
            }
        }
        for target in targets where target.sourceKind == "reminder" && excludeReminderFromFutureImports {
            if let sourceIdentifier = target.sourceIdentifier {
                excludeReminder(sourceIdentifier)
            }
            if let externalIdentifier = target.sourceExternalIdentifier {
                excludeReminder(externalIdentifier)
            }
        }

        let idsToDelete = Set(targets.map(\.id))
        entries.removeAll { idsToDelete.contains($0.id) }
        refreshNotifications()
    }

    /// Ricostruisce la coda delle notifiche dopo ogni modifica, mantenendo
    /// solo le richieste più vicine per non superare il limite pratico di iOS.
    func refreshNotifications() {
        notificationRefreshTask?.cancel()
        notificationRefreshTask = Task { [weak self] in
            do {
                try await Task.sleep(nanoseconds: 250_000_000)
            } catch {
                return
            }
            guard let self else { return }
            self.rebuildScheduledNotifications()
        }
    }

    func refreshNotificationsImmediately() {
        notificationRefreshTask?.cancel()
        notificationRefreshTask = nil
        rebuildScheduledNotifications()
    }

    private func rebuildScheduledNotifications() {
        let center = UNUserNotificationCenter.current()
        center.removeAllPendingNotificationRequests()

        let now = Date()
        var scheduled: [(fireDate: Date, request: UNNotificationRequest)] = []
        var handledEntryIDs = Set<UUID>()

        // Le serie giornaliere o settimanali senza una data finale possono
        // usare un trigger ripetuto: una sola richiesta copre tutte le occorrenze.
        let recurringGroups = Dictionary(
            grouping: entries.filter { $0.recurrenceGroupID != nil && $0.recurrenceFrequency != nil },
            by: { $0.recurrenceGroupID! }
        )

        // I compleanni sono ricorrenze annuali automatiche: una sola richiesta
        // ripetuta a mezzanotte copre tutti gli anni senza dipendere dagli anticipi.
        for (groupID, groupEntries) in recurringGroups where groupEntries.contains(where: { $0.sourceKind == "birthday" }) {
            if let birthday = birthdayRequest(for: groupID, entries: groupEntries) {
                scheduled.append(birthday)
                handledEntryIDs.formUnion(groupEntries.map(\.id))
            }
        }

        // Le altre serie semplici possono usare un singolo trigger ripetuto.
        for (groupID, groupEntries) in recurringGroups where !groupEntries.contains(where: { $0.sourceKind == "birthday" }) {
            guard let repeating = repeatingRequest(for: groupID, entries: groupEntries) else { continue }
            scheduled.append(repeating)
            handledEntryIDs.formUnion(groupEntries.map(\.id))
        }

        // Per le occorrenze singole e le serie finite programma le prossime
        // notifiche in ordine cronologico, entro il margine del sistema iOS.
        for entry in entries where entry.reminderEnabled && !handledEntryIDs.contains(entry.id) {
            guard let eventDate = entry.date else { continue }
            let fireDate = entry.reminderDate
                ?? eventDate.addingTimeInterval(-Double(entry.reminderHours * 3600))
            guard fireDate > now else { continue }

            let content = notificationContent(for: entry)
            let components = Calendar.current.dateComponents(
                [.year, .month, .day, .hour, .minute],
                from: fireDate
            )
            let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: false)
            let request = UNNotificationRequest(
                identifier: entry.id.uuidString,
                content: content,
                trigger: trigger
            )
            scheduled.append((fireDate, request))
        }

        scheduled.sort { $0.fireDate < $1.fireDate }
        for item in scheduled.prefix(maximumPendingNotifications) {
            center.add(item.request)
        }
        notificationRefreshTask = nil
    }

    private func repeatingRequest(
        for groupID: UUID,
        entries groupEntries: [CalendarEntry]
    ) -> (fireDate: Date, request: UNNotificationRequest)? {
        let ordered = groupEntries.sorted { ($0.date ?? .distantFuture) < ($1.date ?? .distantFuture) }
        guard ordered.count >= 2,
              let first = ordered.first,
              let firstDate = first.date,
              let frequency = first.recurrenceFrequency,
              frequency == "Giornaliera" || frequency == "Settimanale",
              first.recurrenceEnd == nil,
              groupEntries.allSatisfy({
                  $0.reminderEnabled &&
                  $0.reminderDate == nil &&
                  $0.reminderHours == first.reminderHours &&
                  $0.recurrenceFrequency == frequency &&
                  $0.recurrenceEnd == nil &&
                  $0.isAllDay != true &&
                  $0.date != nil
              }) else {
            return nil
        }

        let calendar = Calendar.current
        let dates = ordered.compactMap(\.date)
        let firstComponents = calendar.dateComponents([.hour, .minute], from: firstDate)
        guard dates.allSatisfy({
            let value = calendar.dateComponents([.hour, .minute], from: $0)
            return value.hour == firstComponents.hour && value.minute == firstComponents.minute
        }) else { return nil }

        if frequency == "Giornaliera" {
            for pair in zip(dates, dates.dropFirst()) {
                guard let expected = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: pair.0)),
                      calendar.isDate(expected, inSameDayAs: pair.1) else {
                    return nil
                }
            }
        } else {
            let weekday = calendar.component(.weekday, from: firstDate)
            guard dates.allSatisfy({ calendar.component(.weekday, from: $0) == weekday }) else {
                return nil
            }
            for pair in zip(dates, dates.dropFirst()) {
                guard let expected = calendar.date(byAdding: .day, value: 7, to: calendar.startOfDay(for: pair.0)),
                      calendar.isDate(expected, inSameDayAs: pair.1) else {
                    return nil
                }
            }
        }

        let firstFireDate = firstDate.addingTimeInterval(-Double(first.reminderHours * 3600))
        let repeatWindow: TimeInterval = frequency == "Giornaliera" ? 86_400 : 604_800
        let now = Date()
        // Non iniziare una ripetizione molto prima della prima occorrenza.
        // In quel caso si usano temporaneamente richieste singole.
        guard firstFireDate <= now.addingTimeInterval(repeatWindow) else { return nil }

        var components = calendar.dateComponents([.hour, .minute], from: firstFireDate)
        if frequency == "Settimanale" {
            components.weekday = calendar.component(.weekday, from: firstFireDate)
        }
        let trigger = UNCalendarNotificationTrigger(dateMatching: components, repeats: true)
        guard let nextFireDate = trigger.nextTriggerDate(), nextFireDate > now else { return nil }
        if firstFireDate > now && nextFireDate < firstFireDate.addingTimeInterval(-60) {
            return nil
        }

        let category = category(first)
        let content = UNMutableNotificationContent()
        content.title = "\(category.notificationEmoji) \(first.title)"
        let weekdayFormatter = DateFormatter()
        weekdayFormatter.locale = Locale(identifier: "it_IT")
        weekdayFormatter.dateFormat = "EEEE"
        let weekdayText = weekdayFormatter.string(from: firstDate)
        let timeFormatter = DateFormatter()
        timeFormatter.locale = Locale(identifier: "it_IT")
        timeFormatter.timeStyle = .short
        let eventTime = timeFormatter.string(from: firstDate)
        let recurringDescription = frequency == "Giornaliera"
            ? "Inizia ogni giorno alle \(eventTime)."
            : "Inizia ogni \(weekdayText) alle \(eventTime)."
        content.body = recurringDescription
        content.sound = .default
        content.interruptionLevel = .timeSensitive
        content.relevanceScore = 1.0
        content.threadIdentifier = "organizza-category-\(category.id.uuidString)"
        content.summaryArgument = category.name
        content.userInfo = ["entryID": first.id.uuidString]
        let request = UNNotificationRequest(
            identifier: "organizza-series-\(groupID.uuidString)",
            content: content,
            trigger: trigger
        )
        return (nextFireDate, request)
    }
}

enum RecurrenceEditScope {
    case single
    case entireSeries
    case fromThisOccurrence
    case customRange(start: Date, end: Date)
}

enum RecurrenceDeleteScope {
    case occurrence
    case segment
    case series
}

private struct EntryEditorRequest: Identifiable {
    let id = UUID()
    let entry: CalendarEntry?
    let defaultDate: Date
    let editScope: RecurrenceEditScope
}

private struct CategoryEditorRequest: Identifiable {
    let id = UUID()
    let category: AppCategory?
}

struct ContentView: View {
    @StateObject private var store = CalendarStore.shared
    @Environment(\.colorScheme) private var scheme
    @State private var isHome = true
    @State private var month = Calendar.current.dateInterval(of: .month, for: Date())?.start ?? Date()
    @State private var selectedDate = Calendar.current.startOfDay(for: Date())
    @State private var mode = "Mese"
    @State private var selectedCategories: Set<UUID> = []
    @State private var entryEditorRequest: EntryEditorRequest?
    @State private var pendingEntryEditorRequest: EntryEditorRequest?
    @State private var detail: CalendarEntry?
    @State private var categoryEditorRequest: CategoryEditorRequest?
    @State private var showExpired = false
    @State private var showSearch = false
    @State private var importingAppleData = false
    @State private var hasStartedInitialAppleSync = false
    @State private var showImportReview = false
    @State private var presentReviewAfterCalendarRefresh = false
    @State private var showCalendarImportAlert = false
    @State private var calendarImportAlert = ""
    @Environment(\.scenePhase) private var scenePhase
    private var p: Palette { Palette(dark: scheme == .dark) }
    private var visible: [CalendarEntry] {
        // Gli eventi Apple restano fuori dal calendario finché non vengono
        // classificati oppure esplicitamente archiviati dalla schermata di revisione.
        let organizedEntries = store.entries.filter { $0.needsReview != true }
        return selectedCategories.isEmpty
            ? organizedEntries
            : organizedEntries.filter { selectedCategories.contains($0.categoryID) }
    }

    var body: some View {
        Group { isHome ? AnyView(home) : AnyView(calendarScreen) }
            .tint(p.gold)
            .onAppear {
                UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
                store.refreshNotifications()
                if !hasStartedInitialAppleSync {
                    hasStartedInitialAppleSync = true
                    Task { await importAppleData() }
                }
            }
            .onChange(of: scenePhase) { _, newPhase in
                if newPhase == .active {
                    store.refreshNotifications()
                    Task { await importAppleData() }
                }
            }
            .onChange(of: selectedDate) { _, newValue in
                month = Calendar.current.dateInterval(of: .month, for: newValue)?.start ?? newValue
            }
            .sheet(item: $entryEditorRequest) { request in
                EntryEditor(
                    store: store,
                    entry: request.entry,
                    defaultDate: request.defaultDate,
                    editScope: request.editScope,
                    palette: p
                )
                .id(request.id)
            }
            .sheet(item: $detail, onDismiss: {
                if let pending = pendingEntryEditorRequest {
                    entryEditorRequest = pending
                    pendingEntryEditorRequest = nil
                }
            }) { item in
                EntryDetail(
                    entry: item,
                    category: store.category(item),
                    palette: p,
                    recurrenceRangeEnd: store.entries
                        .filter { $0.recurrenceGroupID == item.recurrenceGroupID }
                        .compactMap(\.date).max(),
                    edit: { editScope in
                        pendingEntryEditorRequest = EntryEditorRequest(
                            entry: item,
                            defaultDate: item.date ?? selectedDate,
                            editScope: editScope
                        )
                        detail = nil
                    },
                    delete: { scope in
                        store.delete(item, scope: scope)
                        detail = nil
                    }
                )
            }
            .sheet(item: $categoryEditorRequest) { request in
                CategoryEditor(store: store, category: request.category, palette: p)
                    .id(request.id)
            }
            .sheet(isPresented: $showExpired) {
                ExpiredView(store: store, selectedCategories: $selectedCategories, palette: p) { detail = $0 }
            }
            .sheet(isPresented: $showSearch) { SearchView(store: store, palette: p) { detail = $0 } }
            .sheet(isPresented: $showImportReview) { ImportReviewView(store: store, palette: p) }
            .alert("Sincronizzazione Apple Calendar", isPresented: $showCalendarImportAlert) {
                Button("OK", role: .cancel) { }
            } message: {
                Text(calendarImportAlert)
            }

    }

    private var home: some View {
        ZStack { p.background.ignoresSafeArea(); VStack(alignment: .leading, spacing: 22) {
            Text("La mia organizzazione").font(.system(size: 29, weight: .bold, design: .rounded)).foregroundStyle(p.primary)
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 14) {
                Button { enterCalendar() } label: { Tile(title: "Calendario", subtitle: "Eventi e promemoria", icon: "calendar", p: p) }
                Tile(title: "Funzione 2", subtitle: "Da progettare", icon: "square.grid.2x2", p: p, muted: true)
                Tile(title: "Funzione 3", subtitle: "Da progettare", icon: "sparkles", p: p, muted: true)
                Tile(title: "Funzione 4", subtitle: "Da progettare", icon: "plus", p: p, muted: true)
            }
            Spacer(); Text("Le altre funzioni verranno aggiunte in seguito.").font(.footnote).foregroundStyle(p.secondary)
        }.padding(22) }
    }

    private var calendarScreen: some View {
        ZStack { p.background.ignoresSafeArea(); ScrollView(showsIndicators: false) {
            VStack(spacing: 13) {
                ZStack {
                    HStack {
                        Button { isHome = true } label: {
                            Label("Funzioni", systemImage: "chevron.left")
                                .font(.subheadline.bold())
                                .padding(.horizontal, 12)
                                .padding(.vertical, 9)
                                .background(p.control, in: Capsule())
                        }
                        .buttonStyle(.plain)

                        Spacer(minLength: 6)

                        HStack(spacing: 8) {
                            Button { showSearch = true } label: {
                                Image(systemName: "magnifyingglass")
                                    .font(.system(size: 20, weight: .medium))
                                    .frame(width: 48, height: 48)
                                    .background(p.control, in: RoundedRectangle(cornerRadius: 14))
                            }
                            .buttonStyle(.plain)

                            Button {
                                entryEditorRequest = EntryEditorRequest(entry: nil, defaultDate: selectedDate, editScope: .entireSeries)
                            } label: {
                                Image(systemName: "plus")
                                    .font(.system(size: 22, weight: .medium))
                                    .frame(width: 48, height: 48)
                                    .background(p.control, in: RoundedRectangle(cornerRadius: 14))
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    Button { resetCalendar(); refreshCalendarAndReview() } label: {
                        VStack(spacing: 2) {
                            Image(systemName: "calendar").font(.title2)
                            Text("Calendario").font(.headline.bold())
                        }
                    }
                    .buttonStyle(.plain)
                }
                .foregroundStyle(p.gold)
                .frame(height: 56)
                .padding(.top, 8)
                if mode != "Totale" {
                    HStack {
                        Button { movePeriod(-1) } label: { Image(systemName: "chevron.left") }
                        Spacer()
                        Text(periodTitle).font(.system(size: 24, weight: .bold, design: .rounded))
                        Spacer()
                        Button { movePeriod(1) } label: { Image(systemName: "chevron.right") }
                    }.foregroundStyle(p.primary).padding(.horizontal, 8)
                }
                if mode == "Mese" { monthGrid }
            else if mode == "Settimana" { weekView }
            else if mode == "Giorno" { dayView }
            else { totalView }
                modePicker
                categoryStrip
                lowerPanels
            }.padding(.horizontal, 12).padding(.bottom, 24)
        } }
    }

    private var monthGrid: some View {
        VStack(spacing: 5) {
            HStack { ForEach(0..<7, id: \.self) { index in Text(["L","M","M","G","V","S","D"][index]).font(.caption.bold()).foregroundStyle(p.secondary).frame(maxWidth: .infinity) } }.padding(.vertical, 8)
            let dates = monthDates(month)
            VStack(spacing: 5) {
                ForEach(0..<((dates.count + 6) / 7), id: \.self) { weekIndex in
                    let lower = weekIndex * 7
                    let upper = min(lower + 7, dates.count)
                    let week = Array(dates[lower..<upper])
                    MonthWeekRow(dates: week, selected: $selectedDate, entries: visible.filter { $0.date != nil }, store: store, p: p, onEntry: { detail = $0 })
                }
            }
            HStack {
                Button("Oggi") { selectedDate = Calendar.current.startOfDay(for: Date()); month = Calendar.current.dateInterval(of: .month, for: Date())?.start ?? Date() }
                Spacer()
            }.font(.subheadline.bold()).foregroundStyle(p.primary).padding(.horizontal, 8).padding(.vertical, 8)
        }.padding(10).background(p.card, in: RoundedRectangle(cornerRadius: 21)).overlay(RoundedRectangle(cornerRadius: 21).stroke(p.border, lineWidth: 0.8))
    }

    private var modePicker: some View {
        Menu {
            Picker("Visualizzazione", selection: $mode) {
                Text("Mese").tag("Mese")
                Text("Settimana").tag("Settimana")
                Text("Giorno").tag("Giorno")
                Text("Totale").tag("Totale")
            }
        } label: {
            HStack(spacing: 9) {
                Image(systemName: mode == "Mese" ? "calendar" : mode == "Settimana" ? "rectangle.split.3x1" : mode == "Giorno" ? "list.bullet" : "tray.full")
                Text(mode)
                Image(systemName: "chevron.down").font(.caption)
            }
            .font(.subheadline.bold())
            .foregroundStyle(p.primary)
            .padding(.horizontal, 16).padding(.vertical, 10)
            .background(p.control, in: Capsule())
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .padding(.horizontal, 8)
    }

    private var weekView: some View {
        let calendar = Calendar.current
        let start = calendar.dateInterval(of: .weekOfYear, for: selectedDate)?.start ?? selectedDate
        let dates = (0..<7).compactMap { calendar.date(byAdding: .day, value: $0, to: start) }
        return WeeklyHorizontalCalendarGrid(
            dates: dates,
            entries: visible.filter { $0.date != nil },
            categories: store.categories,
            selectedDate: selectedDate,
            palette: p,
            onEntry: { detail = $0 },
            onSelectDate: { selectedDate = $0; mode = "Giorno" }
        )
    }

    private var dayView: some View {
        HourlyCalendarGrid(
            dates: [selectedDate],
            entries: visible.filter { $0.date != nil },
            categories: store.categories,
            selectedDate: selectedDate,
            palette: p,
            isWeekly: false,
            onEntry: { detail = $0 },
            onSelectDate: { selectedDate = $0 }
        )
    }

    private var totalView: some View {
        let now = Date()
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: now)

        let validEntries = visible.filter { entry in
            guard let start = entry.date else { return true }
            if specialOccurrenceGroupKey(for: entry, categories: store.categories) != nil {
                // Compleanni e festività sono ricorrenze di calendario:
                // la data odierna resta valida per tutta la giornata.
                return start >= today
            }
            return (entry.endDate ?? start) >= now
        }

        let specialEntries = validEntries.filter {
            specialOccurrenceGroupKey(for: $0, categories: store.categories) != nil
        }
        let groupedSpecialEntries = Dictionary(grouping: specialEntries) {
            specialOccurrenceGroupKey(for: $0, categories: store.categories) ?? $0.id.uuidString
        }
        let nextSpecialOccurrences = groupedSpecialEntries.values.compactMap { group in
            group.min { ($0.date ?? .distantFuture) < ($1.date ?? .distantFuture) }
        }

        let ordinaryEntries = validEntries.filter {
            specialOccurrenceGroupKey(for: $0, categories: store.categories) == nil
        }
        let items = (ordinaryEntries + nextSpecialOccurrences).sorted {
            switch ($0.date, $1.date) {
            case let (left?, right?):
                if left != right { return left < right }
                return $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending
            case (_?, nil): return true
            case (nil, _?): return false
            case (nil, nil): return $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending
            }
        }

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Tutti gli impegni")
                    .font(.headline.bold())
                    .foregroundStyle(p.primary)
                Spacer()
                Text("\(items.count)")
                    .font(.caption.bold())
                    .foregroundStyle(p.secondary)
            }
            if items.isEmpty {
                ContentUnavailableView(
                    selectedCategories.isEmpty ? "Nessun impegno" : "Nessun impegno per questi tag",
                    systemImage: "calendar",
                    description: Text("Gli eventi e i promemoria appariranno qui.")
                )
                .frame(minHeight: 180)
            } else {
                LazyVStack(spacing: 0) {
                    ForEach(items) { entry in
                        VStack(alignment: .leading, spacing: 5) {
                            if entry.isReadOnly {
                                totalEntryRow(entry)
                            } else {
                                Button { detail = entry } label: { totalEntryRow(entry) }
                                    .buttonStyle(.plain)
                            }
                            Divider().overlay(p.border)
                        }
                    }
                }
            }
        }
        .padding(12)
        .background(p.card, in: RoundedRectangle(cornerRadius: 18))
        .overlay(RoundedRectangle(cornerRadius: 18).stroke(p.border, lineWidth: 0.8))
    }

    private func totalEntryRow(_ entry: CalendarEntry) -> some View {
        let dateText: String = {
            guard let date = entry.date else { return "Senza data" }
            return entry.isAllDay == true
                ? date.formatted(date: .abbreviated, time: .omitted)
                : date.formatted(date: .abbreviated, time: .shortened)
        }()
        return HStack(alignment: .center, spacing: 10) {
            RoundedRectangle(cornerRadius: 3)
                .fill(Color(hex: store.category(entry).hex))
                .frame(width: 4, height: 38)
            VStack(alignment: .leading, spacing: 4) {
                Text(entry.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(p.primary)
                    .multilineTextAlignment(.leading)
                HStack(spacing: 7) {
                    Text(dateText)
                    Text("·")
                    Text(store.category(entry).name)
                    if entry.completed { Text("· Completato") }
                }
                .font(.caption)
                .foregroundStyle(p.secondary)
            }
            Spacer(minLength: 0)
            if entry.isReadOnly { Image(systemName: "lock.fill").font(.caption).foregroundStyle(p.secondary) }
            else { Image(systemName: "chevron.right").font(.caption).foregroundStyle(p.secondary) }
        }
        .padding(.vertical, 9)
        .contentShape(Rectangle())
    }

    private var categoryStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) { HStack(spacing: 8) {
            ForEach(store.categories) { c in
                let active = selectedCategories.contains(c.id)
                HStack(spacing: 5) {
                    Button { if active { selectedCategories.remove(c.id) } else { selectedCategories.insert(c.id) } } label: {
                        HStack(spacing: 6) { Text(c.notificationEmoji).font(.caption); Text(c.name).font(.caption.bold()) }
                            .padding(.leading, 11).padding(.vertical, 9)
                    }.buttonStyle(.plain).foregroundStyle(p.primary)
                    Button {
                        categoryEditorRequest = CategoryEditorRequest(category: c)
                    } label: {
                        Image(systemName: "pencil").font(.system(size: 10, weight: .bold)).padding(.trailing, 9).padding(.vertical, 9)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(p.primary.opacity(0.8))
                }
                .background(Color(hex: c.hex).opacity(active ? 0.27 : 0.12), in: Capsule())
                .overlay(Capsule().stroke(Color(hex: c.hex).opacity(0.65), lineWidth: 1))
                .contextMenu {
                    Button("Modifica") { categoryEditorRequest = CategoryEditorRequest(category: c) }
                    Button("Elimina", role: .destructive) {
                        let fallback = store.ensureDefaultCategory()
                        for index in store.entries.indices where store.entries[index].categoryID == c.id {
                            store.entries[index].categoryID = fallback
                        }
                        store.categories.removeAll { $0.id == c.id }
                        selectedCategories.remove(c.id)
                        store.refreshNotifications()
                    }.disabled(c.name == "Predefinito")
                }
            }
            Button { categoryEditorRequest = CategoryEditorRequest(category: nil) } label: {
                Image(systemName: "plus")
                    .font(.system(size: 13, weight: .semibold))
                    .frame(width: 34, height: 34)
                    .background(p.card, in: Circle())
                    .overlay(Circle().stroke(p.gold, lineWidth: 1))
            }
            .buttonStyle(.plain)
        } }.foregroundStyle(p.gold)
    }

    private var lowerPanels: some View {
        HStack(alignment: .top, spacing: 9) {
            VStack(alignment: .leading, spacing: 8) {
                Label("In scadenza", systemImage: "calendar.badge.clock")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(p.gold)
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(upcoming.prefix(10)) { e in
                            Button { detail = e } label: {
                                CompactRow(entry: e, category: store.category(e), p: p)
                            }
                            .buttonStyle(.plain)
                            .disabled(e.isReadOnly)
                            Divider().overlay(p.border)
                        }
                    }
                }
                .frame(maxHeight: .infinity)
                Button {
                    showExpired = true
                } label: {
                    Label("Eventi scaduti", systemImage: "clock.arrow.circlepath")
                        .font(.system(size: 11, weight: .bold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(p.gold.opacity(0.17), in: Capsule())
                }
                .foregroundStyle(p.gold)
            }
            .padding(10)
            .frame(maxWidth: .infinity)
            .frame(height: 340, alignment: .top)
            .background(p.card, in: RoundedRectangle(cornerRadius: 18))
            .overlay(RoundedRectangle(cornerRadius: 18).stroke(p.border, lineWidth: 0.8))

            VStack(alignment: .leading, spacing: 8) {
                Label("Senza data", systemImage: "pin.fill")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(p.gold)
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(visible.filter { $0.date == nil }) { e in
                            HStack(alignment: .top, spacing: 6) {
                                Button {
                                    var copy = e
                                    copy.completed.toggle()
                                    store.update(copy)
                                } label: {
                                    Image(systemName: e.completed ? "checkmark.circle.fill" : "circle")
                                        .foregroundStyle(e.completed ? p.gold : p.secondary)
                                }
                                .buttonStyle(.plain)
                                .disabled(e.isReadOnly)
                                Button { detail = e } label: {
                                    VStack(alignment: .leading, spacing: 5) {
                                        Text(e.title)
                                            .font(.system(size: 11, weight: .medium))
                                            .foregroundStyle(p.primary)
                                            .multilineTextAlignment(.leading)
                                        CategoryPill(category: store.category(e))
                                    }
                                }
                                .buttonStyle(.plain)
                                .disabled(e.isReadOnly)
                                Spacer(minLength: 0)
                            }
                            .padding(.vertical, 9)
                            Divider().overlay(p.border)
                        }
                    }
                }
                .frame(maxHeight: .infinity)
            }
            .padding(10)
            .frame(maxWidth: .infinity)
            .frame(height: 340, alignment: .top)
            .background(p.card, in: RoundedRectangle(cornerRadius: 18))
            .overlay(RoundedRectangle(cornerRadius: 18).stroke(p.border, lineWidth: 0.8))
        }
    }

    private var upcoming: [CalendarEntry] {
        let cal = Calendar.current
        let now = Date()
        let sevenDaysAhead = cal.date(byAdding: .day, value: 7, to: now) ?? now
        return visible.filter { item in
            guard let startDate = item.date,
                  !isSpecialCalendarEntry(item, categories: store.categories) else {
                return false
            }
            let deadline = item.endDate ?? startDate
            // Entra sette giorni prima dell'inizio e resta visibile fino alla fine effettiva.
            return startDate <= sevenDaysAhead && deadline >= now && !item.completed
        }.sorted { ($0.endDate ?? $0.date ?? .distantFuture) < ($1.endDate ?? $1.date ?? .distantFuture) }
    }
    private func entries(on date: Date) -> [CalendarEntry] {
        let cal = Calendar.current
        return visible.filter { item in
            guard let start = item.date else { return false }
            let finish = item.endDate ?? start
            return cal.startOfDay(for: start) <= cal.startOfDay(for: date) && cal.startOfDay(for: finish) >= cal.startOfDay(for: date)
        }.sorted { ($0.date ?? .distantFuture) < ($1.date ?? .distantFuture) }
    }
    private var periodTitle: String {
        switch mode {
        case "Settimana":
            let start = Calendar.current.dateInterval(of: .weekOfYear, for: selectedDate)?.start ?? selectedDate
            let end = Calendar.current.date(byAdding: .day, value: 6, to: start) ?? start
            return "\(start.formatted(.dateTime.day().month(.abbreviated))) – \(end.formatted(.dateTime.day().month(.abbreviated).year()))"
        case "Giorno": return selectedDate.formatted(.dateTime.day().month(.wide).year()).capitalized
        case "Totale": return "Tutti gli impegni"
        default: return monthTitle(month)
        }
    }
    private func movePeriod(_ amount: Int) {
        guard mode != "Totale" else { return }
        let component: Calendar.Component = mode == "Mese" ? .month : mode == "Settimana" ? .weekOfYear : .day
        selectedDate = Calendar.current.date(byAdding: component, value: amount, to: selectedDate) ?? selectedDate
        month = Calendar.current.dateInterval(of: .month, for: selectedDate)?.start ?? selectedDate
    }
    private func importAppleData() async {
        guard !importingAppleData else { return }
        importingAppleData = true
        defer { importingAppleData = false }

        // Come nella build #62: un EKEventStore nuovo per ogni sincronizzazione.
        let eventStore = EKEventStore()

        // Apple Calendar: import recent and upcoming events, preserving Organizza IDs,
        // categories and review state across synchronizations.
        do {
            try await eventStore.requestFullAccessToEvents()
            let now = Date()
            // Stesso intervallo della build #62, che importava correttamente gli eventi.
            let startDate = Calendar.current.date(byAdding: .day, value: -90, to: now) ?? now
            let regularEndDate = Calendar.current.date(byAdding: .year, value: 2, to: now) ?? now
            let holidayEndDate = Calendar.current.date(byAdding: .year, value: 10, to: now) ?? regularEndDate
            let regularPredicate = eventStore.predicateForEvents(
                withStart: startDate,
                end: regularEndDate,
                calendars: nil
            )

            func seriesKey(for event: EKEvent) -> String {
                let externalID = event.calendarItemExternalIdentifier ?? ""
                let stableID = externalID.isEmpty ? event.calendarItemIdentifier : externalID
                return "\(event.calendar.calendarIdentifier)::\(stableID)"
            }

            // Gli eventi normali mantengono la finestra originale di due anni.
            // Solo i calendari Festività vengono letti su un orizzonte più ampio,
            // così le festività annuali restano disponibili anche oltre il 2028.
            let holidayCalendars = eventStore.calendars(for: .event)
                .filter { isHolidayCalendarName($0.title) }
            var queriedEvents = eventStore.events(matching: regularPredicate)
            if !holidayCalendars.isEmpty {
                var windowStart = startDate
                while windowStart < holidayEndDate {
                    // EventKit tronca ogni predicate oltre quattro anni.
                    // Finestre da tre anni garantiscono che l'intero orizzonte
                    // delle festività venga effettivamente letto.
                    let proposedEnd = Calendar.current.date(
                        byAdding: .year,
                        value: 3,
                        to: windowStart
                    ) ?? holidayEndDate
                    let windowEnd = min(proposedEnd, holidayEndDate)
                    guard windowEnd > windowStart else { break }

                    let holidayPredicate = eventStore.predicateForEvents(
                        withStart: windowStart,
                        end: windowEnd,
                        calendars: holidayCalendars
                    )
                    queriedEvents.append(contentsOf: eventStore.events(matching: holidayPredicate))
                    windowStart = windowEnd
                }
            }

            // La query ordinaria e quella estesa delle festività si sovrappongono
            // nei primi due anni: rimuove la doppia restituzione dello stesso
            // elemento EventKit, preservando occorrenze diverse della stessa serie.
            var fetchedEventKeys = Set<String>()
            let fetchedEvents = queriedEvents.filter { event in
                let calendarName = normalizedImportedHolidayTitle(event.calendar.title)
                guard !calendarName.contains("compleann") &&
                      !calendarName.contains("birthday") else {
                    return false
                }
                let itemIdentifier = event.calendarItemExternalIdentifier
                    ?? event.calendarItemIdentifier
                let occurrenceDate = event.occurrenceDate ?? event.startDate ?? .distantPast
                let occurrenceTimestamp = Int64(occurrenceDate.timeIntervalSince1970.rounded())
                let key = "\(event.calendar.calendarIdentifier)::\(itemIdentifier)::\(occurrenceTimestamp)"
                return fetchedEventKeys.insert(key).inserted
            }.sorted {
                ($0.startDate ?? .distantPast) < ($1.startDate ?? .distantPast)
            }

            func eventHolidayKey(_ event: EKEvent) -> String? {
                guard isHolidayCalendarName(event.calendar.title) else { return nil }
                return holidayOccurrenceKey(title: event.title, date: event.startDate)
            }

            let sourceHolidayEvents = fetchedEvents
                .filter { isHolidayCalendarName($0.calendar.title) }
                .sorted { first, second in
                    if first.isAllDay != second.isAllDay { return first.isAllDay }
                    let firstKey = "\(first.calendar.calendarIdentifier)::\(first.eventIdentifier ?? first.calendarItemIdentifier)"
                    let secondKey = "\(second.calendar.calendarIdentifier)::\(second.eventIdentifier ?? second.calendarItemIdentifier)"
                    return firstKey < secondKey
                }

            var seenHolidayKeys = Set<String>()
            var canonicalHolidayEvents: [EKEvent] = []
            for event in sourceHolidayEvents {
                guard let key = eventHolidayKey(event) else {
                    canonicalHolidayEvents.append(event)
                    continue
                }
                if seenHolidayKeys.insert(key).inserted {
                    canonicalHolidayEvents.append(event)
                }
            }

            let holidayKeys = Set(canonicalHolidayEvents.compactMap { eventHolidayKey($0) })
            let equivalentCopiesFromOtherCalendars = fetchedEvents.filter { event in
                guard !isHolidayCalendarName(event.calendar.title),
                      let key = holidayOccurrenceKey(title: event.title, date: event.startDate),
                      holidayKeys.contains(key) else {
                    return false
                }
                return event.isAllDay || isFullCivilDayTimeBlock(
                    startDate: event.startDate,
                    endDate: event.endDate,
                    calendar: .current
                )
            }

            let removedCopyIDs = Set(equivalentCopiesFromOtherCalendars.map {
                $0.eventIdentifier ?? $0.calendarItemIdentifier
            })
            let canonicalEvents = canonicalHolidayEvents + fetchedEvents.filter { event in
                if isHolidayCalendarName(event.calendar.title) { return false }
                let identifier = event.eventIdentifier ?? event.calendarItemIdentifier
                return !removedCopyIDs.contains(identifier)
            }

            // Normalizza e deduplica le festività prima di applicare le esclusioni.
            // Se una copia è stata eliminata dall'utente, la copia equivalente non
            // rientra importata da un secondo calendario Apple.
            let events = canonicalEvents.filter { event in
                let identifier = event.eventIdentifier ?? event.calendarItemIdentifier
                return !store.isCalendarEventExcluded(identifier) &&
                    !store.isCalendarSeriesExcluded(seriesKey(for: event))
            }
            let eventCategory = store.ensureDefaultCategory()
            let holidayCategory = ensureCategory("Festività", in: &store.categories, color: "78909C")
            let previous = store.entries.filter {
                $0.sourceKind == "event" || $0.sourceKind == "holiday"
            }

            func legacyOccurrenceIdentifier(for event: EKEvent) -> String {
                let originalOccurrence = event.occurrenceDate ?? event.startDate ?? .distantPast
                let timestamp = Int64(originalOccurrence.timeIntervalSince1970.rounded())
                return "\(seriesKey(for: event))::occurrence::\(timestamp)"
            }

            func occurrenceIdentifier(for event: EKEvent) -> String {
                // Gli eventi singoli usano un ID stabile anche se su Apple
                // vengono spostati o modificati; le serie distinguono le date.
                guard event.hasRecurrenceRules || event.occurrenceDate != nil else {
                    return "\(seriesKey(for: event))::single"
                }
                return legacyOccurrenceIdentifier(for: event)
            }

            func previousEntry(for event: EKEvent) -> CalendarEntry? {
                let occurrenceID = occurrenceIdentifier(for: event)
                if let exact = previous.first(where: { $0.sourceIdentifier == occurrenceID }) {
                    return exact
                }
                // Migra gli ID della versione precedente, che usava la data anche
                // per gli eventi singoli.
                let oldOccurrenceID = legacyOccurrenceIdentifier(for: event)
                if oldOccurrenceID != occurrenceID,
                   let old = previous.first(where: { $0.sourceIdentifier == oldOccurrenceID }) {
                    return old
                }

                // Migra gli eventi salvati dalle versioni più vecchie, che usavano
                // un unico eventIdentifier anche per più occorrenze ricorrenti.
                let legacyID = event.eventIdentifier ?? event.calendarItemIdentifier
                return previous.first(where: {
                    guard $0.sourceIdentifier == legacyID, let savedDate = $0.date else { return false }
                    return abs(savedDate.timeIntervalSince(event.startDate)) < 1
                })
            }

            func frequencyName(for event: EKEvent) -> String? {
                guard let rule = event.recurrenceRules?.first else { return nil }
                switch rule.frequency {
                case .daily: return "Giornaliera"
                case .weekly: return "Settimanale"
                case .monthly: return "Mensile"
                case .yearly: return "Annuale"
                @unknown default: return nil
                }
            }

            let eventsBySeries = Dictionary(grouping: events, by: { seriesKey(for: $0) })
            let eventIDsBySeries = Dictionary(grouping: events, by: { seriesKey(for: $0) }).mapValues {
                Set($0.flatMap { [occurrenceIdentifier(for: $0), legacyOccurrenceIdentifier(for: $0), $0.eventIdentifier ?? $0.calendarItemIdentifier] })
            }

            var seriesGroupIDs: [String: UUID] = [:]
            var previouslyImportedSeriesIDs = Set<String>()
            for (seriesIdentifier, occurrences) in eventsBySeries {
                let isRecurringSeries = occurrences.count > 1 || occurrences.contains { $0.hasRecurrenceRules }
                guard isRecurringSeries else { continue }

                let occurrenceIDs = eventIDsBySeries[seriesIdentifier] ?? []
                let existingGroup = store.entries.first {
                    $0.recurrenceGroupID != nil &&
                    ($0.sourceSeriesIdentifier == seriesIdentifier ||
                     ($0.sourceIdentifier.map { occurrenceIDs.contains($0) } ?? false))
                }?.recurrenceGroupID
                if let existingGroup {
                    seriesGroupIDs[seriesIdentifier] = existingGroup
                    previouslyImportedSeriesIDs.insert(seriesIdentifier)
                } else {
                    seriesGroupIDs[seriesIdentifier] = UUID()
                }
            }

            var insertedEvents: [CalendarEntry] = []
            var repairedOccurrences: [CalendarEntry] = []
            var seenIdentifiers = Set<String>()

            for event in events {
                let legacyIdentifier = event.eventIdentifier ?? event.calendarItemIdentifier
                let identifier = occurrenceIdentifier(for: event)
                guard !identifier.isEmpty,
                      seenIdentifiers.insert(identifier).inserted,
                      !store.isCalendarEventExcluded(identifier),
                      !store.isCalendarEventExcluded(legacyOccurrenceIdentifier(for: event)),
                      !store.isCalendarEventExcluded(legacyIdentifier) else { continue }

                let seriesIdentifier = seriesKey(for: event)
                let groupID = seriesGroupIDs[seriesIdentifier]
                let rule = event.recurrenceRules?.first
                let recurrenceEnd = rule?.recurrenceEnd?.endDate
                let recurrenceFrequency = frequencyName(for: event)

                // Gli eventi già importati non vengono mai cancellati o sovrascritti:
                // modifiche e cancellazioni in Apple Calendar non modificano Organizza.
                if let old = previousEntry(for: event) {
                    // Un evento già acquisito è di proprietà di Organizza: Apple
                    // non può aggiornarne titolo, data, orario, note o ripetizione.
                    // Qui si esegue soltanto la migrazione degli identificativi e
                    // il collegamento iniziale delle vecchie serie importate.
                    var repaired = old
                    repaired.sourceIdentifier = identifier
                    if old.isAllDay == nil {
                        repaired.isAllDay = event.isAllDay
                    }
                    if old.recurrenceGroupID == nil, let groupID {
                        repaired.recurrenceGroupID = groupID
                        repaired.recurrenceSeriesID = groupID
                        repaired.recurrenceOriginSeriesIdentifier = seriesIdentifier
                        repaired.sourceSeriesIdentifier = seriesIdentifier
                        repaired.recurrenceFrequency = recurrenceFrequency
                        repaired.recurrenceEnd = recurrenceEnd
                    } else if old.recurrenceGroupID != nil {
                        if repaired.recurrenceSeriesID == nil {
                            repaired.recurrenceSeriesID = old.recurrenceGroupID
                        }
                        if repaired.recurrenceOriginSeriesIdentifier == nil {
                            repaired.recurrenceOriginSeriesIdentifier = seriesIdentifier
                        }
                        if repaired.sourceSeriesIdentifier == nil {
                            repaired.sourceSeriesIdentifier = seriesIdentifier
                        }
                    }
                    let previousCategoryName = store.categories.first(where: { $0.id == old.categoryID })?.name
                    let importedHoliday = isHolidayCalendarName(event.calendar.title)
                        || old.sourceKind == "holiday"
                        || (old.sourceIdentifier != nil && isHolidayCategoryName(previousCategoryName))
                    if importedHoliday {
                        let holidayStart = Calendar.current.startOfDay(for: event.startDate)
                        repaired.categoryID = holidayCategory
                        repaired.date = holidayStart
                        repaired.endDate = holidayAllDayEndDate(
                            from: event.startDate,
                            sourceEndDate: event.endDate
                        )
                        repaired.isAllDay = true
                        repaired.sourceKind = "holiday"
                        repaired.needsReview = false
                    }
                    if repaired != old { repairedOccurrences.append(repaired) }
                    continue
                }

                // La serie è già stata acquisita: non importare occorrenze nuove
                // create successivamente o rese visibili da modifiche su Apple.
                // Le serie ordinarie restano immutate dopo la prima importazione.
                // Le serie Festività, invece, devono poter aggiungere le nuove
                // occorrenze annuali che emergono nell'intervallo esteso.
                if previouslyImportedSeriesIDs.contains(seriesIdentifier),
                   !isHolidayCalendarName(event.calendar.title) {
                    continue
                }

                let incomingTitle = event.title?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
                    ? event.title!
                    : "Evento senza titolo"
                let isHoliday = isHolidayCalendarName(event.calendar.title)
                let importedStartDate = isHoliday
                    ? Calendar.current.startOfDay(for: event.startDate)
                    : event.startDate
                let importedEndDate = isHoliday
                    ? holidayAllDayEndDate(from: event.startDate, sourceEndDate: event.endDate)
                    : event.endDate

                insertedEvents.append(CalendarEntry(
                    title: incomingTitle,
                    categoryID: isHoliday ? holidayCategory : eventCategory,
                    date: importedStartDate,
                    endDate: importedEndDate,
                    notes: event.notes ?? "",
                    reminderEnabled: false,
                    reminderHours: 0,
                    isAllDay: isHoliday || event.isAllDay,
                    completed: false,
                    sourceIdentifier: identifier,
                    sourceKind: isHoliday ? "holiday" : "event",
                    recurrenceGroupID: groupID,
                    recurrenceSeriesID: groupID,
                    recurrenceOriginSeriesIdentifier: groupID == nil ? nil : seriesIdentifier,
                    recurrenceFrequency: recurrenceFrequency,
                    recurrenceEnd: recurrenceEnd,
                    needsReview: !isHoliday,
                    sourceTitle: incomingTitle,
                    sourceSeriesIdentifier: groupID == nil ? nil : seriesIdentifier
                ))
            }

            for occurrence in repairedOccurrences { store.update(occurrence) }
            let currentYear = Calendar.current.component(.year, from: now)
            let fallbackHolidays = italianNationalHolidayFallbackEntries(
                years: currentYear...(currentYear + 10),
                categoryID: holidayCategory,
                existingEntries: store.entries + insertedEvents
            )
            let mergedEntries = normalizingAndDeduplicatingImportedHolidays(
                store.entries + insertedEvents + fallbackHolidays,
                categories: store.categories
            )
            if mergedEntries != store.entries {
                store.entries = mergedEntries
            }
        } catch {
            let status = EKEventStore.authorizationStatus(for: .event)
            if status == .denied || status == .restricted || status == .writeOnly {
                calendarImportAlert = "Organizza non ha l'accesso completo al Calendario. Su iPhone apri Impostazioni → Privacy e sicurezza → Calendari → Organizza e abilita l'accesso completo."
            } else {
                calendarImportAlert = "Non riesco a leggere Apple Calendar: \(error.localizedDescription)"
            }
            showCalendarImportAlert = true
            print("Organizza: sincronizzazione Apple Calendar non riuscita: \(error)")
        }

        // Apple Reminders: importa soltanto gli elementi mai acquisiti.
        // Dopo la prima acquisizione, la copia locale non viene più aggiornata
        // né rimossa in base alle modifiche effettuate nell'app Promemoria.
        do {
            try await eventStore.requestFullAccessToReminders()
            let reminders: [EKReminder] = await withCheckedContinuation { continuation in
                eventStore.fetchReminders(matching: eventStore.predicateForReminders(in: nil)) { values in
                    continuation.resume(returning: values ?? [])
                }
            }

            let reminderCategory = ensureCategory("Promemoria", in: &store.categories, color: "E39A45")
            var knownIdentifiers = Set<String>()
            for item in store.entries where item.sourceKind == "reminder" {
                if let identifier = item.sourceIdentifier { knownIdentifiers.insert(identifier) }
                if let externalIdentifier = item.sourceExternalIdentifier { knownIdentifiers.insert(externalIdentifier) }
            }
            var seenIdentifiers = Set<String>()
            var newReminders: [CalendarEntry] = []

            for reminder in reminders {
                let localIdentifier = reminder.calendarItemIdentifier
                let externalIdentifier = reminder.calendarItemExternalIdentifier ?? ""
                let identifiers = [localIdentifier, externalIdentifier].filter { !$0.isEmpty }

                guard !identifiers.isEmpty,
                      identifiers.allSatisfy({ !store.isReminderExcluded($0) }),
                      identifiers.allSatisfy({ !knownIdentifiers.contains($0) }),
                      identifiers.allSatisfy({ !seenIdentifiers.contains($0) }) else {
                    continue
                }
                for identifier in identifiers { seenIdentifiers.insert(identifier) }

                let dueDate = reminder.dueDateComponents.flatMap { Calendar.current.date(from: $0) }
                let rawTitle = reminder.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let incomingTitle = rawTitle.isEmpty ? "Promemoria senza titolo" : rawTitle

                newReminders.append(CalendarEntry(
                    title: incomingTitle,
                    categoryID: reminderCategory,
                    date: dueDate,
                    endDate: dueDate,
                    notes: reminder.notes ?? "",
                    reminderEnabled: dueDate != nil,
                    reminderHours: 0,
                    completed: reminder.isCompleted,
                    sourceIdentifier: localIdentifier,
                    sourceKind: "reminder",
                    needsReview: false,
                    sourceTitle: incomingTitle,
                    sourceExternalIdentifier: externalIdentifier.isEmpty ? nil : externalIdentifier
                ))
            }

            // store.add salva la copia localmente e pianifica l'eventuale notifica.
            // Non tocchiamo mai i promemoria già presenti in Organizza.
            for item in newReminders {
                store.add(item)
            }
        } catch {
            print("Organizza: sincronizzazione Promemoria non riuscita: \(error)")
        }

        do {
            let contactsStore = CNContactStore()
            try await contactsStore.requestAccess(for: .contacts)

            let keys: [CNKeyDescriptor] = [
                CNContactIdentifierKey as CNKeyDescriptor,
                CNContactGivenNameKey as CNKeyDescriptor,
                CNContactFamilyNameKey as CNKeyDescriptor,
                CNContactBirthdayKey as CNKeyDescriptor
            ]
            let request = CNContactFetchRequest(keysToFetch: keys)
            let birthdayCategory = ensureCategory("Compleanni", in: &store.categories, color: "D98AA7")
            let currentYear = Calendar.current.component(.year, from: Date())

            var previousBySourceID: [String: CalendarEntry] = [:]
            for item in store.entries where item.sourceKind == "birthday" {
                if let identifier = item.sourceIdentifier {
                    previousBySourceID[identifier] = item
                }
            }

            var synchronizedBirthdays: [CalendarEntry] = []
            try contactsStore.enumerateContacts(with: request) { contact, _ in
                guard let birthday = contact.birthday,
                      let month = birthday.month,
                      let day = birthday.day else { return }
                let name = [contact.givenName, contact.familyName]
                    .filter { !$0.isEmpty }
                    .joined(separator: " ")
                guard !name.isEmpty else { return }

                let contactID = contact.identifier
                let matchingOld = previousBySourceID.first {
                    $0.key.hasPrefix("\(contactID)-")
                }?.value
                let groupID = matchingOld?.recurrenceGroupID ?? UUID()

                for year in currentYear...(currentYear + 9) {
                    var components = DateComponents()
                    components.year = year
                    components.month = month
                    components.day = day
                    guard let birthdayDate = Calendar.current.date(from: components) else { continue }

                    let sourceID = "\(contactID)-\(year)"
                    let previous = previousBySourceID[sourceID]
                    let birthdayStart = Calendar.current.startOfDay(for: birthdayDate)
                    let birthdayEnd = Calendar.current.date(byAdding: .day, value: 1, to: birthdayStart)
                        ?? birthdayStart.addingTimeInterval(86400)
                    synchronizedBirthdays.append(CalendarEntry(
                        id: previous?.id ?? UUID(),
                        title: "Compleanno di \(name)",
                        categoryID: birthdayCategory,
                        date: birthdayStart,
                        endDate: birthdayEnd,
                        isAllDay: true,
                        sourceIdentifier: sourceID,
                        sourceKind: "birthday",
                        recurrenceGroupID: groupID,
                        recurrenceFrequency: "Annuale"
                    ))
                }
            }

            // Aggiorna anche nomi, date e contatti eliminati dalla Rubrica.
            store.entries.removeAll { $0.sourceKind == "birthday" }
            store.entries.append(contentsOf: synchronizedBirthdays)
        } catch {
            // Se la Rubrica non è accessibile, mantiene i compleanni già importati.
            print("Organizza: sincronizzazione compleanni non riuscita: \(error)")
        }

        store.persist()
        store.refreshNotifications()
        if presentReviewAfterCalendarRefresh {
            presentReviewAfterCalendarRefresh = false
            if !isHome && !showImportReview &&
                store.entries.contains(where: { $0.needsReview == true }) {
                showImportReview = true
            }
        }
    }

    private func enterCalendar() {
        isHome = false
        refreshCalendarAndReview()
    }

    private func refreshCalendarAndReview() {
        presentReviewAfterCalendarRefresh = true
        Task { await importAppleData() }
    }

    private func ensureCategory(_ name: String, in categories: inout [AppCategory], color: String) -> UUID {
        if let existing = categories.first(where: { $0.name == name }) { return existing.id }
        let category = AppCategory(name: name, hex: color)
        categories.append(category)
        return category.id
    }

    private func resetCalendar() {
        selectedDate = Calendar.current.startOfDay(for: Date())
        month = Calendar.current.dateInterval(of: .month, for: Date())?.start ?? Date()
        mode = "Mese"
        selectedCategories.removeAll()
    }
}

private struct RawWeeklyTimelineItem: Identifiable {
    let entry: CalendarEntry
    let startMinute: Double
    let endMinute: Double
    let overlapEndMinute: Double
    let isPoint: Bool
    var id: UUID { entry.id }
}

private struct WeeklyTimelineSegment: Identifiable {
    let entry: CalendarEntry
    let startMinute: Double
    let endMinute: Double
    let isPoint: Bool
    let lane: Int
    var id: UUID { entry.id }
}

private struct WeeklyTimelineDay: Identifiable {
    let date: Date
    let segments: [WeeklyTimelineSegment]
    let laneCount: Int
    let rowHeight: CGFloat
    let allDayEntries: [CalendarEntry]
    let allDayHeight: CGFloat
    var id: Date { date }
}

private struct WeeklyHorizontalCalendarGrid: View {
    let dates: [Date]
    let entries: [CalendarEntry]
    let categories: [AppCategory]
    let selectedDate: Date
    let palette: Palette
    let onEntry: (CalendarEntry) -> Void
    let onSelectDate: (Date) -> Void

    private let hourWidth: CGFloat = 30
    private let dateColumnWidth: CGFloat = 52
    private let headerHeight: CGFloat = 38
    private let eventHeight: CGFloat = 22
    private let laneSpacing: CGFloat = 4

    private var timelineWidth: CGFloat { hourWidth * 24 }
    private var dayLayouts: [WeeklyTimelineDay] {
        dates.map { makeDayLayout(for: $0) }
    }
    private var totalHeight: CGFloat {
        headerHeight + dayLayouts.reduce(0) { $0 + $1.rowHeight + $1.allDayHeight }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            dayLabels
            ScrollView(.horizontal, showsIndicators: true) {
                VStack(spacing: 0) {
                    timeRuler
                    ForEach(dayLayouts) { day in
                        dayTrack(day)
                    }
                }
                .frame(width: timelineWidth, alignment: .leading)
            }
        }
        .frame(height: totalHeight)
        .background(palette.card, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(palette.border, lineWidth: 0.8))
        .clipShape(RoundedRectangle(cornerRadius: 16))
    }

    private var dayLabels: some View {
        VStack(spacing: 0) {
            Text("GIORNO")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(palette.secondary)
                .frame(width: dateColumnWidth, height: headerHeight)
            ForEach(dayLayouts) { day in
                Button { onSelectDate(day.date) } label: {
                    VStack(spacing: 3) {
                        Text(day.date.formatted(.dateTime.weekday(.abbreviated)).uppercased())
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(Calendar.current.isDate(day.date, inSameDayAs: selectedDate) ? palette.gold : palette.secondary)
                        Text(day.date.formatted(.dateTime.day()))
                            .font(.system(size: 16, weight: .semibold, design: .rounded))
                            .foregroundStyle(Calendar.current.isDate(day.date, inSameDayAs: selectedDate) ? palette.gold : palette.primary)
                    }
                    .frame(width: dateColumnWidth, height: day.rowHeight + day.allDayHeight)
                    .background(Calendar.current.isDateInToday(day.date) ? palette.gold.opacity(0.10) : .clear)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .overlay(alignment: .bottom) {
                    Rectangle().fill(palette.border).frame(height: 0.7)
                }
            }
        }
        .frame(width: dateColumnWidth, height: totalHeight)
        .overlay(alignment: .trailing) {
            Rectangle().fill(palette.border).frame(width: 0.8)
        }
    }

    private var timeRuler: some View {
        HStack(spacing: 0) {
            ForEach(0..<24, id: \.self) { hour in
                ZStack {
                    Rectangle()
                        .fill(palette.border.opacity(hour.isMultiple(of: 3) ? 0.9 : 0.45))
                    if hour.isMultiple(of: 3) {
                        Text(String(format: "%02d:00", hour))
                            .font(.system(size: 9, weight: .medium, design: .rounded))
                            .foregroundStyle(palette.secondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.65)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                    }
                }
                .frame(width: hourWidth, height: headerHeight)
            }
        }
        .frame(width: timelineWidth, height: headerHeight, alignment: .leading)
        .overlay(alignment: .bottom) {
            Rectangle().fill(palette.border).frame(height: 0.9)
        }
    }

    private func allDayTrack(_ day: WeeklyTimelineDay) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            ForEach(day.allDayEntries) { entry in
                AllDayEventChip(
                    entry: entry,
                    category: categories.first(where: { $0.id == entry.categoryID }) ?? AppCategory(name: "Altro", hex: "8B929B"),
                    palette: palette
                ) {
                    onEntry(entry)
                }
                .frame(height: 20)
            }
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 4)
        .frame(width: timelineWidth, height: day.allDayHeight, alignment: .topLeading)
        .background(palette.card)
        .overlay(alignment: .bottom) {
            Rectangle().fill(palette.border).frame(height: 0.6)
        }
    }

    private func dayTrack(_ day: WeeklyTimelineDay) -> some View {
        VStack(spacing: 0) {
            if !day.allDayEntries.isEmpty {
                allDayTrack(day)
            }
            ZStack(alignment: .topLeading) {
                HStack(spacing: 0) {
                    ForEach(0..<24, id: \.self) { hour in
                        Rectangle()
                            .fill(palette.border.opacity(hour.isMultiple(of: 3) ? 0.65 : 0.30))
                            .frame(width: hourWidth, height: day.rowHeight)
                    }
                }

                ForEach(day.segments) { segment in
                    timelineCard(segment)
                        .frame(width: segmentWidth(segment), height: eventHeight)
                        .offset(
                            x: segmentX(segment),
                            y: 5 + CGFloat(segment.lane) * (eventHeight + laneSpacing)
                        )
                }
            }
            .frame(width: timelineWidth, height: day.rowHeight, alignment: .topLeading)
            .overlay(alignment: .bottom) {
                Rectangle().fill(palette.border).frame(height: 0.7)
            }
            .clipped()
        }
        .frame(width: timelineWidth, height: day.rowHeight + day.allDayHeight, alignment: .topLeading)
    }

    private func minuteOfDay(_ date: Date) -> Double {
        let components = Calendar.current.dateComponents([.hour, .minute, .second], from: date)
        return Double((components.hour ?? 0) * 60 + (components.minute ?? 0))
            + Double(components.second ?? 0) / 60
    }

    private func makeDayLayout(for date: Date) -> WeeklyTimelineDay {
        let calendar = Calendar.current
        let dayStart = calendar.startOfDay(for: date)
        guard let dayEnd = calendar.date(byAdding: .day, value: 1, to: dayStart) else {
            return WeeklyTimelineDay(date: date, segments: [], laneCount: 1, rowHeight: 52, allDayEntries: [], allDayHeight: 0)
        }

        let allDayEntries = entries.filter { entry in
            guard entry.isAllDay == true, let start = entry.date else { return false }
            let startOfEvent = calendar.startOfDay(for: start)
            let fallbackEnd = calendar.date(byAdding: .day, value: 1, to: startOfEvent) ?? startOfEvent
            let endOfEvent = (entry.endDate ?? fallbackEnd) > startOfEvent
                ? (entry.endDate ?? fallbackEnd)
                : fallbackEnd
            return startOfEvent < dayEnd && endOfEvent > dayStart
        }.sorted { ($0.date ?? .distantFuture) < ($1.date ?? .distantFuture) }

        var raw: [RawWeeklyTimelineItem] = []
        for entry in entries {
            guard entry.isAllDay != true, let start = entry.date else { continue }
            let savedEnd = entry.endDate ?? start
            let categoryName = categories.first(where: { $0.id == entry.categoryID })?.name ?? ""
            let categoryIsReminder = categoryName.localizedCaseInsensitiveCompare("Promemoria") == .orderedSame
            let isPoint = entry.sourceKind == "reminder" || categoryIsReminder || savedEnd <= start

            if isPoint {
                guard start >= dayStart && start < dayEnd else { continue }
                let minute = minuteOfDay(start)
                raw.append(RawWeeklyTimelineItem(
                    entry: entry,
                    startMinute: minute,
                    endMinute: minute,
                    overlapEndMinute: min(1440, minute + 120),
                    isPoint: true
                ))
            } else {
                guard start < dayEnd && savedEnd > dayStart else { continue }
                let clippedStart = max(start, dayStart)
                let clippedEnd = min(savedEnd, dayEnd)
                let startMinute = clippedStart <= dayStart ? 0 : minuteOfDay(clippedStart)
                let endMinute = clippedEnd >= dayEnd ? 1440 : max(startMinute, minuteOfDay(clippedEnd))
                raw.append(RawWeeklyTimelineItem(
                    entry: entry,
                    startMinute: startMinute,
                    endMinute: endMinute,
                    overlapEndMinute: max(startMinute + 3, endMinute),
                    isPoint: false
                ))
            }
        }

        let sorted = raw.sorted {
            if $0.startMinute == $1.startMinute { return $0.endMinute > $1.endMinute }
            return $0.startMinute < $1.startMinute
        }
        var groups: [[RawWeeklyTimelineItem]] = []
        var currentGroup: [RawWeeklyTimelineItem] = []
        var groupEnd = -1.0

        for item in sorted {
            if currentGroup.isEmpty || item.startMinute >= groupEnd {
                if !currentGroup.isEmpty { groups.append(currentGroup) }
                currentGroup = [item]
                groupEnd = item.overlapEndMinute
            } else {
                currentGroup.append(item)
                groupEnd = max(groupEnd, item.overlapEndMinute)
            }
        }
        if !currentGroup.isEmpty { groups.append(currentGroup) }

        var segments: [WeeklyTimelineSegment] = []
        var maximumLaneCount = 1

        for group in groups {
            var laneEnds: [Double] = []
            var assignments: [(RawWeeklyTimelineItem, Int)] = []
            for item in group {
                if let lane = laneEnds.firstIndex(where: { $0 <= item.startMinute }) {
                    laneEnds[lane] = item.overlapEndMinute
                    assignments.append((item, lane))
                } else {
                    let lane = laneEnds.count
                    laneEnds.append(item.overlapEndMinute)
                    assignments.append((item, lane))
                }
            }
            maximumLaneCount = max(maximumLaneCount, laneEnds.count)
            for (item, lane) in assignments {
                segments.append(WeeklyTimelineSegment(
                    entry: item.entry,
                    startMinute: item.startMinute,
                    endMinute: item.endMinute,
                    isPoint: item.isPoint,
                    lane: lane
                ))
            }
        }

        let rowHeight = max(
            52,
            10 + CGFloat(maximumLaneCount) * eventHeight +
                CGFloat(maximumLaneCount - 1) * laneSpacing + 8
        )
        let allDayHeight = allDayEntries.isEmpty ? 0 : CGFloat(allDayEntries.count) * 23 + 8
        return WeeklyTimelineDay(
            date: date,
            segments: segments,
            laneCount: maximumLaneCount,
            rowHeight: rowHeight,
            allDayEntries: allDayEntries,
            allDayHeight: allDayHeight
        )
    }

    private func segmentX(_ segment: WeeklyTimelineSegment) -> CGFloat {
        let x = CGFloat(segment.startMinute / 1440) * timelineWidth
        if segment.isPoint {
            // Centra il blocco puntuale sul momento, evitando di spostarlo di ore
            // quando si trova verso la fine della giornata.
            return max(0, min(x - segmentWidth(segment) / 2, timelineWidth - segmentWidth(segment)))
        }
        return x
    }

    private func segmentWidth(_ segment: WeeklyTimelineSegment) -> CGFloat {
        if segment.isPoint { return 58 }
        return max(4, CGFloat((segment.endMinute - segment.startMinute) / 1440) * timelineWidth)
    }

    private func timelineCard(_ segment: WeeklyTimelineSegment) -> some View {
        let category = categories.first(where: { $0.id == segment.entry.categoryID })
            ?? AppCategory(name: "Predefinito", hex: "8B929B")
        let color = Color(hex: category.hex)
        let cornerRadius: CGFloat = isSquareCalendarEventTag(segment.entry, category: category) ? 0 : 5
        let width = segmentWidth(segment)
        return HStack(spacing: 3) {
            Text(segment.entry.title)
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(palette.primary)
                .lineLimit(1)
                .truncationMode(.tail)
            if width >= 88 && !segment.isPoint {
                Text(segmentTimeText(segment))
                    .font(.system(size: 8, weight: .medium, design: .rounded))
                    .foregroundStyle(palette.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 4)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(color.opacity(palette.dark ? 0.40 : 0.22), in: RoundedRectangle(cornerRadius: cornerRadius))
        .overlay(RoundedRectangle(cornerRadius: cornerRadius).stroke(color.opacity(0.80), lineWidth: 0.7))
        .opacity(segment.entry.completed ? 0.58 : 1)
        .contentShape(Rectangle())
        .onTapGesture {
            if !segment.entry.isReadOnly { onEntry(segment.entry) }
        }
    }

    private func segmentTimeText(_ segment: WeeklyTimelineSegment) -> String {
        "\(formattedTime(segment.startMinute))–\(formattedTime(segment.endMinute))"
    }

    private func formattedTime(_ minute: Double) -> String {
        let value = Int(minute.rounded())
        return String(format: "%02d:%02d", value / 60, value % 60)
    }
}

private struct AllDayEventChip: View {
    let entry: CalendarEntry
    let category: AppCategory
    let palette: Palette
    let action: () -> Void

    var body: some View {
        let color = Color(hex: category.hex)
        let cornerRadius: CGFloat = isSquareCalendarEventTag(entry, category: category) ? 0 : 5
        Button(action: action) {
            HStack(spacing: 5) {
                Text(entry.title)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(palette.primary)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 7)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .background(color.opacity(palette.dark ? 0.40 : 0.22), in: RoundedRectangle(cornerRadius: cornerRadius))
            .overlay(RoundedRectangle(cornerRadius: cornerRadius).stroke(color.opacity(0.80), lineWidth: 0.7))
        }
        .buttonStyle(.plain)
        .disabled(entry.isReadOnly)
    }
}

private struct RawTimeGridItem: Identifiable {
    let entry: CalendarEntry
    let startMinute: Double
    let endMinute: Double
    let overlapEndMinute: Double
    let isPoint: Bool
    var id: UUID { entry.id }
}

private struct TimeGridSegment: Identifiable {
    let entry: CalendarEntry
    let startMinute: Double
    let endMinute: Double
    let isPoint: Bool
    let laneIndex: Int
    let laneCount: Int
    var id: String { "\(entry.id.uuidString)-\(Int(startMinute.rounded()))" }
}

private struct HourlyCalendarGrid: View {
    let dates: [Date]
    let entries: [CalendarEntry]
    let categories: [AppCategory]
    let selectedDate: Date
    let palette: Palette
    let isWeekly: Bool
    let onEntry: (CalendarEntry) -> Void
    let onSelectDate: (Date) -> Void

    private let hourHeight: CGFloat = 26
    private let gutterWidth: CGFloat = 43
    private let headerHeight: CGFloat = 48
    private let weekColumnWidth: CGFloat = 112

    private var timelineHeight: CGFloat { hourHeight * 24 }
    private var allDayRowCount: Int {
        dates.map { allDayEntries(for: $0).count }.max() ?? 0
    }
    private var allDaySectionHeight: CGFloat {
        allDayRowCount == 0 ? 0 : CGFloat(allDayRowCount) * 23 + 8
    }
    private var gridHeight: CGFloat { headerHeight + allDaySectionHeight + timelineHeight }
    private var hourLabelInterval: Int { isWeekly ? 3 : 1 }

    var body: some View {
        Group {
            if isWeekly {
                ScrollView(.horizontal, showsIndicators: false) {
                    gridContent(columnWidth: weekColumnWidth)
                        .frame(
                            width: gutterWidth + weekColumnWidth * CGFloat(dates.count),
                            height: gridHeight,
                            alignment: .leading
                        )
                }
            } else {
                GeometryReader { proxy in
                    gridContent(columnWidth: max(180, proxy.size.width - gutterWidth))
                        .frame(width: proxy.size.width, height: gridHeight, alignment: .leading)
                }
            }
        }
        .frame(height: gridHeight)
        .background(palette.card, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(palette.border, lineWidth: 0.8))
        .clipShape(RoundedRectangle(cornerRadius: 16))
    }

    private func gridContent(columnWidth: CGFloat) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                Color.clear.frame(width: gutterWidth, height: headerHeight)
                ForEach(dates, id: \.self) { date in
                    Button { onSelectDate(date) } label: {
                        VStack(spacing: 2) {
                            Text(date.formatted(.dateTime.weekday(.abbreviated)).uppercased())
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(Calendar.current.isDateInToday(date) ? palette.gold : palette.secondary)
                            Text(date.formatted(.dateTime.day()))
                                .font(.system(size: 17, weight: .semibold, design: .rounded))
                                .foregroundStyle(Calendar.current.isDate(date, inSameDayAs: selectedDate) ? palette.gold : palette.primary)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Calendar.current.isDateInToday(date) ? palette.gold.opacity(0.10) : .clear)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .frame(width: columnWidth, height: headerHeight)
                    .overlay(alignment: .trailing) {
                        Rectangle().fill(palette.border).frame(width: 0.7)
                    }
                }
            }
            if allDayRowCount > 0 {
                HStack(spacing: 0) {
                    Text("TUTTO IL GIORNO")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(palette.secondary)
                        .multilineTextAlignment(.center)
                        .frame(width: gutterWidth, height: allDaySectionHeight)
                    ForEach(dates, id: \.self) { date in
                        VStack(alignment: .leading, spacing: 3) {
                            ForEach(allDayEntries(for: date)) { entry in
                                AllDayEventChip(
                                    entry: entry,
                                    category: categories.first(where: { $0.id == entry.categoryID }) ?? AppCategory(name: "Altro", hex: "8B929B"),
                                    palette: palette
                                ) {
                                    onEntry(entry)
                                }
                                .frame(height: 20)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(4)
                        .frame(width: columnWidth, height: allDaySectionHeight, alignment: .topLeading)
                        .overlay(alignment: .trailing) {
                            Rectangle().fill(palette.border).frame(width: 0.7)
                        }
                    }
                }
                .overlay(alignment: .bottom) {
                    Rectangle().fill(palette.border).frame(height: 0.7)
                }
            }
            HStack(alignment: .top, spacing: 0) {
                hourLabels
                ForEach(dates, id: \.self) { date in
                    dayColumn(for: date, width: columnWidth)
                }
            }
            .frame(height: timelineHeight)
        }
        .frame(height: gridHeight, alignment: .top)
    }

    private var hourLabels: some View {
        VStack(spacing: 0) {
            ForEach(0..<24, id: \.self) { hour in
                ZStack(alignment: .topTrailing) {
                    if hour.isMultiple(of: hourLabelInterval) {
                        Text(String(format: "%02d:00", hour))
                            .font(.system(size: 9, weight: .medium, design: .rounded))
                            .foregroundStyle(palette.secondary)
                            .padding(.trailing, 5)
                            .padding(.top, 1)
                    }
                }
                .frame(width: gutterWidth, height: hourHeight, alignment: .topTrailing)
            }
        }
        .frame(width: gutterWidth, height: timelineHeight, alignment: .top)
    }

    private func allDayEntries(for date: Date) -> [CalendarEntry] {
        let calendar = Calendar.current
        let dayStart = calendar.startOfDay(for: date)
        guard let dayEnd = calendar.date(byAdding: .day, value: 1, to: dayStart) else { return [] }
        return entries.filter { entry in
            guard entry.isAllDay == true, let start = entry.date else { return false }
            let startOfEvent = calendar.startOfDay(for: start)
            let fallbackEnd = calendar.date(byAdding: .day, value: 1, to: startOfEvent) ?? startOfEvent
            let endOfEvent = (entry.endDate ?? fallbackEnd) > startOfEvent
                ? (entry.endDate ?? fallbackEnd)
                : fallbackEnd
            return startOfEvent < dayEnd && endOfEvent > dayStart
        }.sorted { ($0.date ?? .distantFuture) < ($1.date ?? .distantFuture) }
    }

    private func dayColumn(for date: Date, width: CGFloat) -> some View {
        let segments = makeSegments(for: date)
        return ZStack(alignment: .topLeading) {
            VStack(spacing: 0) {
                ForEach(0..<24, id: \.self) { hour in
                    Rectangle()
                        .fill(palette.border.opacity(hour.isMultiple(of: 3) ? 0.95 : 0.48))
                        .frame(height: hour.isMultiple(of: 3) ? 0.9 : 0.55)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .frame(height: hourHeight, alignment: .top)
                }
                Rectangle().fill(palette.border).frame(height: 0.8)
            }

            ForEach(segments) { segment in
                eventCard(segment)
                    .frame(
                        width: max(20, width / CGFloat(segment.laneCount) - 4),
                        height: eventHeight(for: segment),
                        alignment: .topLeading
                    )
                    .offset(
                        x: CGFloat(segment.laneIndex) * width / CGFloat(segment.laneCount) + 2,
                        y: CGFloat(segment.startMinute / 60) * hourHeight
                    )
                    .zIndex(Double(segment.laneIndex + 1))
            }
        }
        .frame(width: width, height: timelineHeight, alignment: .topLeading)
        .overlay(alignment: .trailing) {
            Rectangle().fill(palette.border).frame(width: 0.7)
        }
        .clipped()
    }

    private func makeSegments(for date: Date) -> [TimeGridSegment] {
        let calendar = Calendar.current
        let dayStart = calendar.startOfDay(for: date)
        guard let dayEnd = calendar.date(byAdding: .day, value: 1, to: dayStart) else { return [] }

        var raw: [RawTimeGridItem] = []
        for entry in entries {
            guard entry.isAllDay != true, let start = entry.date else { continue }
            let savedEnd = entry.endDate ?? start
            let categoryName = categories.first(where: { $0.id == entry.categoryID })?.name ?? ""
            let categoryIsReminder = categoryName.localizedCaseInsensitiveCompare("Promemoria") == .orderedSame
            let isPoint = entry.sourceKind == "reminder" || categoryIsReminder || savedEnd <= start

            if isPoint {
                guard start >= dayStart && start < dayEnd else { continue }
                let minute = max(0, min(1439.0, start.timeIntervalSince(dayStart) / 60))
                raw.append(RawTimeGridItem(
                    entry: entry,
                    startMinute: minute,
                    endMinute: minute,
                    overlapEndMinute: min(1440, minute + 45),
                    isPoint: true
                ))
            } else {
                guard start < dayEnd && savedEnd > dayStart else { continue }
                let clippedStart = max(start, dayStart)
                let clippedEnd = min(savedEnd, dayEnd)
                let startMinute = max(0, min(1439.0, clippedStart.timeIntervalSince(dayStart) / 60))
                let endMinute = max(startMinute, min(1440.0, clippedEnd.timeIntervalSince(dayStart) / 60))
                raw.append(RawTimeGridItem(
                    entry: entry,
                    startMinute: startMinute,
                    endMinute: endMinute,
                    overlapEndMinute: max(startMinute + 15, endMinute),
                    isPoint: false
                ))
            }
        }

        let sorted = raw.sorted {
            if $0.startMinute == $1.startMinute { return $0.endMinute > $1.endMinute }
            return $0.startMinute < $1.startMinute
        }
        var groups: [[RawTimeGridItem]] = []
        var currentGroup: [RawTimeGridItem] = []
        var currentGroupEnd = -1.0

        for item in sorted {
            if currentGroup.isEmpty || item.startMinute >= currentGroupEnd {
                if !currentGroup.isEmpty { groups.append(currentGroup) }
                currentGroup = [item]
                currentGroupEnd = item.overlapEndMinute
            } else {
                currentGroup.append(item)
                currentGroupEnd = max(currentGroupEnd, item.overlapEndMinute)
            }
        }
        if !currentGroup.isEmpty { groups.append(currentGroup) }

        var result: [TimeGridSegment] = []
        for group in groups {
            var laneEnds: [Double] = []
            var assignments: [(RawTimeGridItem, Int)] = []
            for item in group {
                if let lane = laneEnds.firstIndex(where: { $0 <= item.startMinute }) {
                    laneEnds[lane] = item.overlapEndMinute
                    assignments.append((item, lane))
                } else {
                    let lane = laneEnds.count
                    laneEnds.append(item.overlapEndMinute)
                    assignments.append((item, lane))
                }
            }

            let laneCount = max(1, laneEnds.count)
            for (item, lane) in assignments {
                result.append(TimeGridSegment(
                    entry: item.entry,
                    startMinute: item.startMinute,
                    endMinute: item.endMinute,
                    isPoint: item.isPoint,
                    laneIndex: lane,
                    laneCount: laneCount
                ))
            }
        }
        return result
    }

    private func eventHeight(for segment: TimeGridSegment) -> CGFloat {
        if segment.isPoint { return 36 }
        return max(16, CGFloat((segment.endMinute - segment.startMinute) / 60) * hourHeight)
    }

    private func eventCard(_ segment: TimeGridSegment) -> some View {
        let category = categories.first(where: { $0.id == segment.entry.categoryID })
            ?? AppCategory(name: "Predefinito", hex: "8B929B")
        let color = Color(hex: category.hex)
        let cornerRadius: CGFloat = isSquareCalendarEventTag(segment.entry, category: category) ? 0 : 6
        let height = eventHeight(for: segment)
        return VStack(alignment: .leading, spacing: 2) {
            Text(segment.entry.title)
                .font(.system(size: isWeekly ? 10 : 12, weight: .semibold))
                .foregroundStyle(palette.primary)
                .lineLimit(height >= 46 ? 2 : 1)
                .fixedSize(horizontal: false, vertical: false)
            if height >= 38 {
                Text(segmentTimeText(segment))
                    .font(.system(size: isWeekly ? 8 : 10, weight: .medium, design: .rounded))
                    .foregroundStyle(palette.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 3)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(color.opacity(palette.dark ? 0.38 : 0.20), in: RoundedRectangle(cornerRadius: cornerRadius))
        .overlay(RoundedRectangle(cornerRadius: cornerRadius).stroke(color.opacity(0.75), lineWidth: 0.8))
        .opacity(segment.entry.completed ? 0.58 : 1)
        .contentShape(Rectangle())
        .onTapGesture {
            if !segment.entry.isReadOnly { onEntry(segment.entry) }
        }
    }

    private func segmentTimeText(_ segment: TimeGridSegment) -> String {
        if segment.isPoint { return formattedTime(segment.startMinute) }
        return "\(formattedTime(segment.startMinute))–\(formattedTime(segment.endMinute))"
    }

    private func formattedTime(_ minute: Double) -> String {
        let value = Int(minute.rounded())
        return String(format: "%02d:%02d", value / 60, value % 60)
    }
}

private struct MonthEventSegment: Identifiable {
    let entry: CalendarEntry
    let startColumn: Int
    let endColumn: Int
    let lane: Int
    let beginsHere: Bool
    let endsHere: Bool
    var id: UUID { entry.id }
}

struct MonthWeekRow: View {
    let dates: [Date?]
    @Binding var selected: Date
    let entries: [CalendarEntry]
    @ObservedObject var store: CalendarStore
    let p: Palette
    let onEntry: (CalendarEntry) -> Void

    private var firstDate: Date { dates.compactMap { $0 }.first ?? Date() }
    private var weekStart: Date {
        let firstIndex = dates.firstIndex(where: { $0 != nil }) ?? 0
        return Calendar.current.date(byAdding: .day, value: -firstIndex, to: firstDate) ?? firstDate
    }
    private var segments: [MonthEventSegment] {
        let cal = Calendar.current
        let weekEnd = cal.date(byAdding: .day, value: 6, to: weekStart) ?? weekStart
        let candidates = entries.compactMap { entry -> (CalendarEntry, Int, Int, Bool, Bool)? in
            guard let rawStart = entry.date else { return nil }
            let rawEnd = entry.endDate ?? rawStart
            let start = cal.startOfDay(for: rawStart)
            // Gli eventi all-day memorizzano una fine esclusiva:
            // un evento il 16 che termina il 17 alle 00:00 occupa solo il 16.
            let effectiveEnd: Date
            if entry.isAllDay == true {
                if rawEnd > rawStart {
                    effectiveEnd = cal.date(byAdding: .second, value: -1, to: rawEnd)
                        ?? rawEnd.addingTimeInterval(-1)
                } else {
                    effectiveEnd = start
                }
            } else {
                effectiveEnd = rawEnd
            }
            let end = cal.startOfDay(for: effectiveEnd)
            guard start <= weekEnd && end >= weekStart else { return nil }
            let startColumn = max(0, cal.dateComponents([.day], from: weekStart, to: start).day ?? 0)
            let endColumn = min(6, cal.dateComponents([.day], from: weekStart, to: end).day ?? 6)
            return (entry, startColumn, endColumn, start >= weekStart, end <= weekEnd)
        }.sorted { $0.1 == $1.1 ? $0.2 > $1.2 : $0.1 < $1.1 }
        var laneEnds: [Int] = []
        var result: [MonthEventSegment] = []
        for candidate in candidates {
            let lane = laneEnds.firstIndex(where: { $0 < candidate.1 }) ?? laneEnds.count
            if lane == laneEnds.count { laneEnds.append(candidate.2) } else { laneEnds[lane] = candidate.2 }
            result.append(MonthEventSegment(entry: candidate.0, startColumn: candidate.1, endColumn: candidate.2, lane: lane, beginsHere: candidate.3, endsHere: candidate.4))
        }
        return result.sorted { $0.lane == $1.lane ? $0.startColumn < $1.startColumn : $0.lane < $1.lane }
    }
    private var laneCount: Int { (segments.map(\.lane).max() ?? -1) + 1 }

    var body: some View {
        VStack(spacing: 3) {
            HStack(spacing: 0) {
                ForEach(0..<7, id: \.self) { index in
                    Group {
                        if index < dates.count, let date = dates[index] {
                            Button { selected = date } label: {
                                Text(date.formatted(.dateTime.day()))
                                    .font(.system(size: 14, weight: Calendar.current.isDate(date, inSameDayAs: selected) ? .heavy : .semibold))
                                    .foregroundStyle(Calendar.current.isDate(date, inSameDayAs: selected) ? p.selectedText : p.primary)
                                    .frame(width: 27, height: 27)
                                    .background(Calendar.current.isDate(date, inSameDayAs: selected) ? p.gold : .clear, in: Circle())
                                    .frame(maxWidth: .infinity)
                            }.buttonStyle(.plain)
                        } else { Color.clear.frame(maxWidth: .infinity).frame(height: 27) }
                    }.frame(maxWidth: .infinity)
                }
            }
            ForEach(0..<laneCount, id: \.self) { lane in
                GeometryReader { geometry in
                    let segmentWidth = geometry.size.width / 7
                    ForEach(segments.filter { $0.lane == lane }) { segment in
                        let category = store.category(segment.entry)
                        let isSquare = isSquareCalendarEventTag(segment.entry, category: category)
                        let cornerRadius: CGFloat = isSquare ? 0 : 5
                        let shape = RoundedRectangle(cornerRadius: cornerRadius)
                        let fullWidth = segmentWidth * CGFloat(segment.endColumn - segment.startColumn + 1)
                        let horizontalGap: CGFloat = 2
                        let visibleWidth = max(1, fullWidth - horizontalGap * 2)
                        Button { onEntry(segment.entry) } label: {
                            HStack(spacing: 3) {
                                if segment.beginsHere { Circle().fill(Color(hex: category.hex)).frame(width: 5, height: 5) }
                                Text(segment.entry.title).font(.system(size: 9, weight: .semibold)).lineLimit(1)
                                Spacer(minLength: 0)
                            }
                            .foregroundStyle(p.primary)
                            .padding(.horizontal, segment.beginsHere ? 4 : 3)
                            .frame(width: visibleWidth, height: 18, alignment: .leading)
                            .background {
                                shape.fill(Color(hex: category.hex).opacity(0.32))
                            }
                            .clipShape(shape)
                        }
                        .buttonStyle(.plain)
                        .offset(x: segmentWidth * CGFloat(segment.startColumn) + horizontalGap)
                    }
                }.frame(height: 18)
            }
            if laneCount == 0 { Color.clear.frame(height: 22) }
        }
        .frame(minHeight: CGFloat(54 + max(laneCount, 1) * 21))
    }
}

struct EventChip: View {
    let entry: CalendarEntry
    let category: AppCategory
    let p: Palette
    var date: Date? = nil

    private var isStart: Bool {
        guard let date, let start = entry.date else { return true }
        return Calendar.current.isDate(date, inSameDayAs: start)
    }
    private var isEnd: Bool {
        guard let date, let finish = entry.endDate ?? entry.date else { return true }
        return Calendar.current.isDate(date, inSameDayAs: finish)
    }
    var body: some View {
        HStack(spacing: 3) {
            if isStart { Circle().fill(Color(hex: category.hex)).frame(width: 5, height: 5) }
            if isStart { Text(entry.title).font(.system(size: 9, weight: .semibold)).lineLimit(1) }
            Spacer(minLength: 0)
        }
        .foregroundStyle(p.primary)
        .padding(.horizontal, isStart ? 4 : 0)
        .padding(.vertical, 3)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(hex: category.hex).opacity(0.30))
        .clipShape(RoundedRectangle(
            cornerRadius: isSquareCalendarEventTag(entry, category: category) ? 0 : 5
        ))
    }
}
struct CategoryPill: View { let category: AppCategory; var body: some View { Text(category.name).font(.system(size: 9, weight: .semibold)).padding(.horizontal, 7).padding(.vertical, 3).background(Color(hex: category.hex).opacity(0.17), in: Capsule()).foregroundStyle(Color(hex: category.hex)) } }
struct EntryRow: View { let entry: CalendarEntry; let category: AppCategory; let p: Palette
    var body: some View { HStack(spacing: 9) { RoundedRectangle(cornerRadius: 3).fill(Color(hex: category.hex)).frame(width: 4, height: 42); VStack(alignment: .leading, spacing: 4) { Text(entry.title).font(.headline).foregroundStyle(p.primary); Text(entry.isAllDay == true ? "Tutto il giorno" : (entry.date?.formatted(date: .omitted, time: .shortened) ?? "Senza data")).font(.caption).foregroundStyle(p.secondary) }; Spacer(); CategoryPill(category: category) }.padding(9).background(p.card, in: RoundedRectangle(cornerRadius: 12)) }
}
struct CompactRow: View { let entry: CalendarEntry; let category: AppCategory; let p: Palette
    var body: some View { HStack(alignment: .top, spacing: 6) { RoundedRectangle(cornerRadius: 3).fill(Color(hex: category.hex)).frame(width: 4, height: 42); VStack(alignment: .leading, spacing: 4) { Text(entry.title).font(.system(size: 11, weight: .bold)).foregroundStyle(p.primary).lineLimit(2); if let date = entry.date { Text(entry.isAllDay == true ? date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated)) : date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute())).font(.system(size: 9)).foregroundStyle(p.secondary).lineLimit(1) } }; Spacer(minLength: 0); Image(systemName: "chevron.right").font(.caption2).foregroundStyle(p.secondary) }.padding(.vertical, 8) }
}
struct Tile: View { let title: String; let subtitle: String; let icon: String; let p: Palette; var muted = false
    var body: some View { VStack(alignment: .leading, spacing: 12) { Image(systemName: icon).font(.system(size: 28)).foregroundStyle(muted ? p.secondary : p.gold); Spacer(); Text(title).font(.system(size: 18, weight: .bold, design: .rounded)).foregroundStyle(p.primary); Text(subtitle).font(.caption).foregroundStyle(p.secondary) }.padding(16).frame(maxWidth: .infinity, minHeight: 145, alignment: .leading).background(p.card, in: RoundedRectangle(cornerRadius: 21)).overlay(RoundedRectangle(cornerRadius: 21).stroke(p.border, lineWidth: 1)) }
}

struct ImportReviewView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var store: CalendarStore
    let palette: Palette
    private var pending: [CalendarEntry] {
        let allPending = store.entries.filter { $0.needsReview == true }.sorted {
            ($0.date ?? .distantFuture) < ($1.date ?? .distantFuture)
        }
        var seenSeries = Set<UUID>()
        return allPending.filter { item in
            guard item.sourceKind == "event",
                  let groupID = item.recurrenceGroupID else { return true }
            return seenSeries.insert(groupID).inserted
        }
    }

    private func updateReviewState(for item: CalendarEntry, categoryID: UUID? = nil) {
        let targets: [CalendarEntry]
        if let groupID = item.recurrenceGroupID, item.sourceKind == "event" {
            targets = store.entries.filter { $0.recurrenceGroupID == groupID && $0.sourceKind == "event" }
        } else {
            targets = [item]
        }
        for var target in targets {
            if let categoryID { target.categoryID = categoryID }
            target.needsReview = false
            store.update(target)
        }
    }

    var body: some View {
        NavigationStack {
            List {
                if pending.isEmpty {
                    ContentUnavailableView("Tutto organizzato", systemImage: "checkmark.circle", description: Text("Non ci sono nuovi elementi da esaminare."))
                } else {
                    Section("Nuovi elementi importati") {
                        ForEach(pending) { item in
                            VStack(alignment: .leading, spacing: 8) {
                                Text(item.title).font(.headline)
                                if let date = item.date {
                                    Text(item.isAllDay == true
                                         ? date.formatted(date: .abbreviated, time: .omitted)
                                         : date.formatted(date: .abbreviated, time: .shortened))
                                        .font(.caption).foregroundStyle(.secondary)
                                } else {
                                    Text("Senza scadenza").font(.caption).foregroundStyle(.secondary)
                                }
                                Picker("Categoria", selection: Binding(
                                    get: { item.categoryID },
                                    set: { newCategory in
                                        updateReviewState(for: item, categoryID: newCategory)
                                    }
                                )) {
                                    ForEach(store.categories) { category in
                                        Text(category.name).tag(category.id)
                                    }
                                }
                                Button("Conferma e archivia") {
                                    updateReviewState(for: item)
                                }
                                .font(.subheadline.bold())
                            }
                            .padding(.vertical, 5)
                        }
                    }
                }
            }
            .navigationTitle("Da organizzare")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Fine") {
                        // Chiudere la revisione equivale a saltarla:
                        // gli eventi rimasti in sospeso vengono mostrati nel calendario.
                        for item in pending {
                            updateReviewState(for: item)
                        }
                        dismiss()
                    }
                }
            }
        }
        .tint(palette.gold)
    }
}

struct EntryEditor: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var store: CalendarStore
    let entry: CalendarEntry?
    let defaultDate: Date
    let editScope: RecurrenceEditScope
    let palette: Palette

    @State private var title = ""
    @State private var categoryID: UUID?
    @State private var hasDate = true
    @State private var date = Date()
    @State private var endDate = Date().addingTimeInterval(3600)
    @State private var notes = ""
    @State private var notify = true
    @State private var hours = 0
    @State private var customReminderDate = Date().addingTimeInterval(3600)
    @State private var isAllDay = false
    @State private var recurrence = "Mai"
    @State private var recurrenceEnd = Calendar.current.date(byAdding: .year, value: 1, to: Date()) ?? Date()
    @State private var recurrenceEndManuallyChanged = false
    @State private var showNoMatchingOccurrences = false

    private var selectableCategories: [AppCategory] {
        store.categories.filter { !$0.isSystemManaged }
    }

    private var currentCategoryIsSystemManaged: Bool {
        guard let categoryID,
              let selected = store.categories.first(where: { $0.id == categoryID }) else {
            return false
        }
        return selected.isSystemManaged && entry?.categoryID == selected.id
    }

    private var isRecurringScope: Bool {
        guard entry?.recurrenceGroupID != nil else { return false }
        if case .single = editScope { return false }
        return true
    }

    private var isReminderCategory: Bool {
        if entry?.sourceKind == "reminder" { return true }
        guard let categoryID,
              let category = store.categories.first(where: { $0.id == categoryID }) else {
            return false
        }
        return category.name.localizedCaseInsensitiveCompare("Promemoria") == .orderedSame
    }

    private var allDayDurationDays: Int {
        let calendar = Calendar.current
        let start = calendar.startOfDay(for: date)
        let end = calendar.startOfDay(for: endDate)
        return max(1, calendar.dateComponents([.day], from: start, to: end).day ?? 1)
    }

    private func allDayEndDate(from start: Date, durationDays: Int? = nil) -> Date {
        let days = max(1, durationDays ?? allDayDurationDays)
        return Calendar.current.date(byAdding: .day, value: days, to: Calendar.current.startOfDay(for: start))
            ?? Calendar.current.startOfDay(for: start).addingTimeInterval(Double(days) * 86400)
    }

    private func setAllDay(_ enabled: Bool) {
        guard enabled != isAllDay else { return }
        let oldDate = date
        let calendar = Calendar.current
        if enabled {
            date = calendar.startOfDay(for: date)
            endDate = calendar.date(byAdding: .day, value: 1, to: date) ?? date.addingTimeInterval(86400)
        } else {
            date = calendar.date(bySettingHour: 9, minute: 0, second: 0, of: date) ?? date
            endDate = date.addingTimeInterval(3600)
        }
        isAllDay = enabled
        if !recurrenceEndManuallyChanged {
            recurrenceEnd = applyingCalendarDelta(recurrenceEnd, from: oldDate, to: date)
        }
        if hours == -1 { normalizeCustomReminderDate() }
    }

    private func setAllDayDate(_ selectedDate: Date) {
        let calendar = Calendar.current
        let oldStart = calendar.startOfDay(for: date)
        let newStart = calendar.startOfDay(for: selectedDate)
        let durationDays = allDayDurationDays
        if !recurrenceEndManuallyChanged {
            recurrenceEnd = applyingCalendarDelta(recurrenceEnd, from: oldStart, to: newStart)
        }
        date = newStart
        endDate = allDayEndDate(from: newStart, durationDays: durationDays)
        if hours == -1 { normalizeCustomReminderDate() }
    }

    private var customReminderRange: ClosedRange<Date>? {
        guard hasDate else { return nil }
        let earliest = Date().addingTimeInterval(60)
        let latest = date.addingTimeInterval(-60)
        guard earliest <= latest else { return nil }
        return earliest...latest
    }

    private func normalizeCustomReminderDate() {
        guard let range = customReminderRange else {
            if hours == -1 { hours = 0 }
            return
        }
        customReminderDate = min(max(customReminderDate, range.lowerBound), range.upperBound)
    }

    private var scopedEntries: [CalendarEntry] {
        guard let currentEntry = entry else { return [] }
        guard let groupID = currentEntry.recurrenceGroupID else { return [currentEntry] }
        let group = store.entries.filter {
            $0.recurrenceGroupID == groupID &&
            ($0.sourceKind == nil || $0.sourceKind == "event")
        }.sorted { ($0.date ?? .distantFuture) < ($1.date ?? .distantFuture) }

        switch editScope {
        case .single:
            return [currentEntry]
        case .entireSeries:
            return group
        case .fromThisOccurrence:
            let threshold = Calendar.current.startOfDay(for: currentEntry.date ?? defaultDate)
            return group.filter {
                guard let value = $0.date else { return false }
                return Calendar.current.startOfDay(for: value) >= threshold
            }
        case .customRange(let start, let end):
            let lower = Calendar.current.startOfDay(for: start)
            let upperExclusive = Calendar.current.date(
                byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: end)
            ) ?? end
            return group.filter {
                guard let value = $0.date else { return false }
                return value >= lower && value < upperExclusive
            }
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Dettagli") {
                    TextField("Titolo", text: $title)
                    Picker("Categoria", selection: $categoryID) {
                        ForEach(selectableCategories) { Text($0.name).tag(Optional($0.id)) }
                        if currentCategoryIsSystemManaged,
                           let categoryID,
                           let current = store.categories.first(where: { $0.id == categoryID }) {
                            Text("\(current.name) · Gestito automaticamente")
                                .tag(Optional(current.id))
                        }
                    }
                    Toggle("Con data e orario", isOn: $hasDate)
                        .disabled(isRecurringScope)
                    if hasDate && !isReminderCategory {
                        Toggle("Tutto il giorno", isOn: Binding(
                            get: { isAllDay },
                            set: { setAllDay($0) }
                        ))
                    }
                    if hasDate {
                        if isReminderCategory {
                            DatePicker(
                                "Data e ora",
                                selection: Binding(
                                    get: { date },
                                    set: { newStart in
                                        if !recurrenceEndManuallyChanged {
                                            recurrenceEnd = applyingCalendarDelta(recurrenceEnd, from: date, to: newStart)
                                        }
                                        date = newStart
                                        endDate = newStart
                                    }
                                ),
                                displayedComponents: [.date, .hourAndMinute]
                            )
                        } else if isAllDay {
                            DatePicker(
                                "Data",
                                selection: Binding(
                                    get: { date },
                                    set: { setAllDayDate($0) }
                                ),
                                displayedComponents: .date
                            )
                        } else {
                            DatePicker(
                                "Inizio",
                                selection: Binding(
                                    get: { date },
                                    set: { newStart in
                                        let duration = max(60, endDate.timeIntervalSince(date))
                                        if !recurrenceEndManuallyChanged {
                                            recurrenceEnd = applyingCalendarDelta(recurrenceEnd, from: date, to: newStart)
                                        }
                                        date = newStart
                                        endDate = newStart.addingTimeInterval(duration)
                                    }
                                ),
                                displayedComponents: [.date, .hourAndMinute]
                            )
                            DatePicker("Fine", selection: $endDate, displayedComponents: [.date, .hourAndMinute])
                        }
                    }
                    TextField("Note", text: $notes, axis: .vertical)
                }

                if hasDate && (entry?.recurrenceGroupID == nil || isRecurringScope) {
                    Section("Ripetizione") {
                        Picker("Ripeti", selection: $recurrence) {
                            Text("Mai").tag("Mai")
                            Text("Ogni giorno").tag("Giornaliera")
                            Text("Ogni settimana").tag("Settimanale")
                            Text("Ogni mese").tag("Mensile")
                            Text("Ogni anno").tag("Annuale")
                        }
                        if recurrence != "Mai" {
                            DatePicker(
                                "Ripeti fino al",
                                selection: Binding(
                                    get: { recurrenceEnd },
                                    set: {
                                        recurrenceEnd = $0
                                        recurrenceEndManuallyChanged = true
                                    }
                                ),
                                in: date...,
                                displayedComponents: .date
                            )
                        }
                    }
                }

                Section("Notifiche") {
                    Toggle("Attiva notifica", isOn: $notify)
                    if notify {
                        HStack(spacing: 12) {
                            Text("Avviso")
                            Spacer(minLength: 8)
                            Picker("Avviso", selection: $hours) {
                                Text("Al momento dell'evento").tag(0)
                                Text("1 ora prima").tag(1)
                                Text("24 ore prima").tag(24)
                                Text("Data e ora personalizzate").tag(-1)
                                    .disabled(customReminderRange == nil)
                            }
                            .labelsHidden()
                            .pickerStyle(.menu)
                            .fixedSize()
                        }
                        if hours == -1 {
                            if let range = customReminderRange {
                                DatePicker(
                                    "Avvisami il",
                                    selection: $customReminderDate,
                                    in: range,
                                    displayedComponents: [.date, .hourAndMinute]
                                )
                                Text("Scegli un momento successivo a ora e precedente all'inizio dell'evento.")
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                            } else {
                                Text("Per un anticipo personalizzato, l'evento deve iniziare almeno un minuto da adesso.")
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            .navigationTitle(entry == nil ? "Nuovo impegno" : "Modifica impegno")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Annulla") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Salva") { save() }
                        .disabled(title.trimmingCharacters(in: .whitespaces).isEmpty || categoryID == nil)
                }
            }
            .onAppear { load() }
            .onChange(of: date) { _, _ in
                if hours == -1 { normalizeCustomReminderDate() }
            }
            .onChange(of: hours) { _, newValue in
                if newValue == -1 { normalizeCustomReminderDate() }
            }
            .onChange(of: hasDate) { _, newValue in
                if !newValue {
                    isAllDay = false
                    if hours == -1 { hours = 0 }
                }
            }
            .onChange(of: categoryID) { _, _ in
                if isReminderCategory {
                    isAllDay = false
                    endDate = date
                } else if endDate <= date {
                    endDate = date.addingTimeInterval(3600)
                }
            }
            .alert("Nessuna occorrenza nell'intervallo", isPresented: $showNoMatchingOccurrences) {
                Button("OK", role: .cancel) { }
            } message: {
                Text("L'intervallo scelto non contiene date appartenenti a questa serie. Scegli un intervallo diverso.")
            }
        }
        .tint(palette.gold)
    }

    private func load() {
        if let entry {
            let targets = scopedEntries
            let anchor = targets.first ?? entry
            title = anchor.title
            categoryID = anchor.categoryID
            hasDate = anchor.date != nil
            isAllDay = anchor.isAllDay == true
            date = anchor.date ?? defaultDate
            endDate = anchor.endDate ?? date.addingTimeInterval(3600)
            notes = anchor.notes
            notify = anchor.reminderEnabled
            if let savedReminderDate = anchor.reminderDate {
                hours = -1
                customReminderDate = savedReminderDate
            } else {
                hours = anchor.reminderHours
                customReminderDate = Date().addingTimeInterval(3600)
            }
            recurrence = isRecurringScope ? (anchor.recurrenceFrequency ?? "Mai") : "Mai"

            switch editScope {
            case .customRange(_, let end):
                recurrenceEnd = end
            case .single:
                recurrenceEnd = anchor.recurrenceEnd ?? date
            default:
                recurrenceEnd = anchor.recurrenceEnd ?? targets.last?.date ?? date
            }
        } else {
            categoryID = selectableCategories.first?.id
            date = defaultDate
            endDate = defaultDate.addingTimeInterval(3600)
            recurrenceEnd = Calendar.current.date(byAdding: .year, value: 1, to: defaultDate) ?? defaultDate
            recurrence = "Mai"
            customReminderDate = Date().addingTimeInterval(3600)
        }
        recurrenceEndManuallyChanged = false
        if hours == -1 { normalizeCustomReminderDate() }
    }

    private func detachFromApple(_ item: CalendarEntry) -> CalendarEntry {
        var copy = item
        if let seriesID = copy.sourceSeriesIdentifier {
            store.excludeCalendarSeries(seriesID)
        }
        if copy.sourceKind == "event", let sourceID = copy.sourceIdentifier {
            store.excludeCalendarEvent(sourceID)
        }
        if copy.recurrenceSeriesID == nil {
            copy.recurrenceSeriesID = copy.recurrenceGroupID
        }
        if copy.recurrenceOriginSeriesIdentifier == nil {
            copy.recurrenceOriginSeriesIdentifier = copy.sourceSeriesIdentifier
        }
        copy.sourceIdentifier = nil
        copy.sourceKind = nil
        copy.sourceTitle = nil
        copy.sourceSeriesIdentifier = nil
        copy.needsReview = false
        return copy
    }

    private func saveSingleOccurrence(_ selected: CalendarEntry) {
        guard let groupID = selected.recurrenceGroupID else { return }
        let originalGroup = store.entries.filter {
            $0.recurrenceGroupID == groupID &&
            ($0.sourceKind == nil || $0.sourceKind == "event")
        }
        var replacements = originalGroup.map { detachFromApple($0) }
        if !replacements.contains(where: { $0.id == selected.id }) {
            replacements.append(detachFromApple(selected))
        }

        if let index = replacements.firstIndex(where: { $0.id == selected.id }) {
            var updated = replacements[index]
            updated.title = title.trimmingCharacters(in: .whitespaces)
            updated.categoryID = categoryID!
            updated.date = hasDate ? (isAllDay ? Calendar.current.startOfDay(for: date) : date) : nil
            updated.endDate = hasDate ? (isReminderCategory ? date : (isAllDay ? allDayEndDate(from: date) : endDate)) : nil
            updated.isAllDay = hasDate && isAllDay
            updated.notes = notes
            updated.reminderEnabled = notify
            updated.reminderHours = (hours == -1 ? 0 : hours)
            updated.reminderDate = notify && hours == -1 ? customReminderDate : nil
            updated.needsReview = false
            replacements[index] = updated
        }
        store.applyChanges(replacing: replacements)
    }

    private func saveRecurringSegment(_ selected: CalendarEntry) -> Bool {
        guard let groupID = selected.recurrenceGroupID else { return false }
        let originalGroup = store.entries.filter {
            $0.recurrenceGroupID == groupID &&
            ($0.sourceKind == nil || $0.sourceKind == "event")
        }.sorted { ($0.date ?? .distantFuture) < ($1.date ?? .distantFuture) }

        let targetIDs = Set(scopedEntries.map(\.id))
        let targetOriginal = originalGroup.filter { targetIDs.contains($0.id) }
            .sorted { ($0.date ?? .distantFuture) < ($1.date ?? .distantFuture) }
        guard let anchor = targetOriginal.first, let oldAnchorDate = anchor.date else {
            showNoMatchingOccurrences = true
            return false
        }

        // La serie importata viene congelata in Organizza prima di dividerla:
        // nessun aggiornamento successivo di Apple Calendar potrà ricreare o sovrascrivere le occorrenze.
        let localized = originalGroup.map { detachFromApple($0) }
        let localizedByID = Dictionary(uniqueKeysWithValues: localized.map { ($0.id, $0) })
        let targetOriginalIDs = Set(targetOriginal.map(\.id))
        let before = localized.filter {
            !targetOriginalIDs.contains($0.id) &&
            ($0.date ?? .distantFuture) < (targetOriginal.first?.date ?? .distantFuture)
        }.sorted { ($0.date ?? .distantFuture) < ($1.date ?? .distantFuture) }
        let after = localized.filter {
            !targetOriginalIDs.contains($0.id) &&
            ($0.date ?? .distantPast) > (targetOriginal.last?.date ?? .distantPast)
        }.sorted { ($0.date ?? .distantFuture) < ($1.date ?? .distantFuture) }

        let oldFrequency = anchor.recurrenceFrequency ?? "Mai"
        let intervalChanged = recurrence != oldFrequency
        let untilLimit = Calendar.current.date(
            byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: recurrenceEnd)
        )?.addingTimeInterval(-1) ?? recurrenceEnd

        let newDates: [Date]
        if recurrence == "Mai" {
            newDates = [date]
        } else if intervalChanged {
            newDates = makeDates(start: date, until: untilLimit, frequency: recurrence, interval: 1)
        } else {
            var shifted = targetOriginal.compactMap(\.date)
                .map { applyingCalendarDelta($0, from: oldAnchorDate, to: date) }
                .filter { $0 <= untilLimit }
            if shifted.isEmpty { shifted = [date] }
            if let last = shifted.last, last < untilLimit {
                let step = inferredInterval(for: targetOriginal, frequency: recurrence)
                var cursor = last
                for _ in 0..<5000 {
                    guard let next = nextDate(after: cursor, frequency: recurrence, interval: step),
                          next > cursor, next <= untilLimit else { break }
                    shifted.append(next)
                    cursor = next
                }
            }
            newDates = shifted
        }

        let permanentSeriesID = selected.recurrenceSeriesID ?? groupID
        let beforeGroupID: UUID? = before.isEmpty ? nil : groupID
        let targetGroupID: UUID? = before.isEmpty ? groupID : UUID()
        let afterGroupID: UUID? = after.isEmpty ? nil : UUID()

        var replacements: [CalendarEntry] = []
        for var item in before {
            item.recurrenceGroupID = beforeGroupID
            item.recurrenceSeriesID = permanentSeriesID
            item.recurrenceEnd = before.last?.date
            replacements.append(item)
        }
        for var item in after {
            item.recurrenceGroupID = afterGroupID
            item.recurrenceSeriesID = permanentSeriesID
            item.recurrenceEnd = after.last?.date
            replacements.append(item)
        }

        let targetGroupForOccurrences = targetGroupID
        let duration = isReminderCategory ? 0 : max(60, endDate.timeIntervalSince(date))
        let durationDays = allDayDurationDays
        for (index, newStart) in newDates.enumerated() {
            let occurrenceStart = isAllDay ? Calendar.current.startOfDay(for: newStart) : newStart
            let occurrenceEnd = isAllDay
                ? allDayEndDate(from: occurrenceStart, durationDays: durationDays)
                : occurrenceStart.addingTimeInterval(duration)
            var occurrence = index < targetOriginal.count
                ? (localizedByID[targetOriginal[index].id] ?? targetOriginal[index])
                : CalendarEntry(
                    title: title,
                    categoryID: categoryID!,
                    date: occurrenceStart,
                    endDate: occurrenceEnd
                )

            occurrence.title = title.trimmingCharacters(in: .whitespaces)
            occurrence.categoryID = categoryID!
            occurrence.date = occurrenceStart
            occurrence.endDate = occurrenceEnd
            occurrence.isAllDay = isAllDay
            occurrence.notes = notes
            occurrence.reminderEnabled = notify
            occurrence.reminderHours = (hours == -1 ? 0 : hours)
            occurrence.reminderDate = notify && hours == -1
                ? occurrenceStart.addingTimeInterval(customReminderDate.timeIntervalSince(date))
                : nil
            occurrence.recurrenceGroupID = targetGroupForOccurrences
            occurrence.recurrenceSeriesID = permanentSeriesID
            occurrence.recurrenceFrequency = recurrence == "Mai" ? nil : recurrence
            occurrence.recurrenceEnd = recurrence == "Mai" ? nil : recurrenceEnd
            occurrence.sourceIdentifier = nil
            occurrence.sourceKind = nil
            occurrence.sourceTitle = nil
            occurrence.sourceSeriesIdentifier = nil
            occurrence.needsReview = false
            replacements.append(occurrence)
        }

        let reusedTargetIDs = Set(replacements.filter { targetIDs.contains($0.id) }.map(\.id))
        let deletedTargetIDs = targetIDs.subtracting(reusedTargetIDs)
        store.applyChanges(replacing: replacements, deleting: deletedTargetIDs)
        return true
    }

    private func applyingCalendarDelta(_ value: Date, from oldAnchor: Date, to newAnchor: Date) -> Date {
        let delta = Calendar.current.dateComponents(
            [.day, .hour, .minute, .second],
            from: oldAnchor,
            to: newAnchor
        )
        return Calendar.current.date(byAdding: delta, to: value)
            ?? value.addingTimeInterval(newAnchor.timeIntervalSince(oldAnchor))
    }

    private func inferredInterval(for occurrences: [CalendarEntry], frequency: String) -> Int {
        let dates = occurrences.compactMap(\.date).sorted()
        guard dates.count >= 2 else { return 1 }
        let components: Set<Calendar.Component>
        switch frequency {
        case "Giornaliera": components = [.day]
        case "Settimanale": components = [.day]
        case "Mensile": components = [.month]
        case "Annuale": components = [.year]
        default: return 1
        }
        guard let first = dates.first, let second = dates.dropFirst().first else { return 1 }
        let difference = Calendar.current.dateComponents(components, from: first, to: second)
        if frequency == "Settimanale" {
            return max(1, Int((Double(difference.day ?? 7) / 7.0).rounded()))
        }
        switch frequency {
        case "Giornaliera": return max(1, difference.day ?? 1)
        case "Mensile": return max(1, difference.month ?? 1)
        case "Annuale": return max(1, difference.year ?? 1)
        default: return 1
        }
    }

    private func nextDate(after date: Date, frequency: String, interval: Int) -> Date? {
        let component: Calendar.Component
        switch frequency {
        case "Giornaliera": component = .day
        case "Settimanale": component = .weekOfYear
        case "Mensile": component = .month
        case "Annuale": component = .year
        default: return nil
        }
        return Calendar.current.date(byAdding: component, value: interval, to: date)
    }

    private func makeDates(start: Date, until: Date, frequency: String, interval: Int) -> [Date] {
        guard frequency != "Mai" else { return [start] }
        var result: [Date] = []
        var cursor = start
        for _ in 0..<5000 {
            guard cursor <= until else { break }
            result.append(cursor)
            guard let next = nextDate(after: cursor, frequency: frequency, interval: interval),
                  next > cursor else { break }
            cursor = next
        }
        return result.isEmpty ? [start] : result
    }

    private func save() {
        guard let categoryID,
              let selectedCategory = store.categories.first(where: { $0.id == categoryID }),
              !selectedCategory.isSystemManaged || entry?.categoryID == categoryID else {
            return
        }
        if notify && hours == -1 {
            normalizeCustomReminderDate()
        }
        if let entry, entry.recurrenceGroupID != nil {
            var didSave = true
            switch editScope {
            case .single:
                saveSingleOccurrence(entry)
            default:
                didSave = saveRecurringSegment(entry)
            }
            if didSave { dismiss() }
            return
        }

        let importedAppleEvent = entry?.sourceKind == "event"
        if let entry {
            store.delete(
                entry,
                scope: .occurrence,
                excludeReminderFromFutureImports: false
            )
        }

        let groupID = recurrence == "Mai" ? nil : UUID()
        let savedStartDate = hasDate
            ? (isAllDay ? Calendar.current.startOfDay(for: date) : date)
            : nil
        let savedEndDate: Date? = {
            guard hasDate, let savedStartDate else { return nil }
            if isReminderCategory { return savedStartDate }
            if isAllDay { return allDayEndDate(from: savedStartDate) }
            return endDate
        }()
        let base = CalendarEntry(
            id: entry?.id ?? UUID(),
            title: title.trimmingCharacters(in: .whitespaces),
            categoryID: categoryID,
            date: savedStartDate,
            endDate: savedEndDate,
            notes: notes,
            reminderEnabled: notify,
            reminderHours: (hours == -1 ? 0 : hours),
            reminderDate: notify && hours == -1 ? customReminderDate : nil,
            isAllDay: hasDate && isAllDay,
            completed: entry?.completed ?? false,
            sourceIdentifier: importedAppleEvent ? nil : entry?.sourceIdentifier,
            sourceKind: importedAppleEvent ? nil : entry?.sourceKind,
            recurrenceGroupID: groupID,
            recurrenceSeriesID: groupID,
            recurrenceFrequency: recurrence == "Mai" ? nil : recurrence,
            recurrenceEnd: recurrence == "Mai" ? nil : recurrenceEnd,
            needsReview: false,
            sourceTitle: importedAppleEvent ? nil : entry?.sourceTitle,
            sourceExternalIdentifier: importedAppleEvent ? nil : entry?.sourceExternalIdentifier,
            sourceSeriesIdentifier: nil
        )

        guard hasDate, recurrence != "Mai", let groupID else {
            store.add(base)
            dismiss()
            return
        }

        let duration = isReminderCategory ? 0 : max(60, endDate.timeIntervalSince(date))
        let durationDays = allDayDurationDays
        for occurrenceDate in makeDates(
            start: base.date ?? date,
            until: Calendar.current.date(
                byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: recurrenceEnd)
            )?.addingTimeInterval(-1) ?? recurrenceEnd,
            frequency: recurrence,
            interval: 1
        ) {
            let occurrenceStart = isAllDay
                ? Calendar.current.startOfDay(for: occurrenceDate)
                : occurrenceDate
            let occurrenceEnd = isAllDay
                ? allDayEndDate(from: occurrenceStart, durationDays: durationDays)
                : occurrenceStart.addingTimeInterval(duration)
            let occurrence = CalendarEntry(
                id: occurrenceDate == (base.date ?? date) ? base.id : UUID(),
                title: base.title,
                categoryID: base.categoryID,
                date: occurrenceStart,
                endDate: occurrenceEnd,
                notes: base.notes,
                reminderEnabled: base.reminderEnabled,
                reminderHours: base.reminderHours,
                reminderDate: base.reminderDate.map {
                    occurrenceStart.addingTimeInterval($0.timeIntervalSince(base.date ?? date))
                },
                isAllDay: base.isAllDay,
                completed: occurrenceDate == (base.date ?? date) ? base.completed : false,
                recurrenceGroupID: groupID,
                recurrenceSeriesID: groupID,
                recurrenceFrequency: recurrence,
                recurrenceEnd: recurrenceEnd
            )
            store.add(occurrence)
        }
        dismiss()
    }
}

struct EntryDetail: View {
    @Environment(\.dismiss) private var dismiss
    @State private var showDeleteSeriesChoice = false
    @State private var showEditSeriesChoice = false
    @State private var showRangePicker = false
    let entry: CalendarEntry
    let category: AppCategory
    let palette: Palette
    let recurrenceRangeEnd: Date?
    let edit: (RecurrenceEditScope) -> Void
    let delete: (RecurrenceDeleteScope) -> Void

    private var isRecurringSeries: Bool {
        entry.recurrenceGroupID != nil && (entry.sourceKind == nil || entry.sourceKind == "event")
    }

    private var rangePickerEnd: Date {
        recurrenceRangeEnd ?? entry.recurrenceEnd ?? entry.date ?? Date()
    }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 15) {
                Text(entry.title)
                    .font(.largeTitle.bold())
                    .foregroundStyle(palette.primary)
                CategoryPill(category: category)
                if let date = entry.date {
                    Label(
                        entry.isAllDay == true
                            ? date.formatted(date: .complete, time: .omitted)
                            : date.formatted(date: .complete, time: .shortened),
                        systemImage: "calendar"
                    )
                }
                if entry.isAllDay == true {
                    Label("Tutto il giorno", systemImage: "sun.max")
                    if let end = entry.endDate, let start = entry.date {
                        let lastIncludedDay = Calendar.current.date(byAdding: .day, value: -1, to: end) ?? end
                        if !Calendar.current.isDate(start, inSameDayAs: lastIncludedDay) {
                            Label("Fino al \(lastIncludedDay.formatted(date: .complete, time: .omitted))", systemImage: "calendar")
                        }
                    }
                } else if let end = entry.endDate {
                    Label("Fine: \(end.formatted(date: .omitted, time: .shortened))", systemImage: "clock")
                }
                if !entry.notes.isEmpty {
                    Text(entry.notes).foregroundStyle(palette.secondary)
                }
                if entry.reminderEnabled {
                    if let customDate = entry.reminderDate {
                        Label(
                            "Avviso personalizzato · \(customDate.formatted(date: .abbreviated, time: .shortened))",
                            systemImage: "bell"
                        )
                    } else {
                        let advance = entry.reminderHours == 0
                            ? "al momento dell'evento"
                            : entry.reminderHours == 1
                                ? "1 ora prima"
                                : "24 ore prima"
                        Label("Notifica \(advance)", systemImage: "bell")
                    }
                }
                Spacer()
                if entry.isReadOnly {
                    Label(entry.sourceKind == "birthday" ? "Gestito dalla Rubrica" : "Evento predefinito di Apple Calendar", systemImage: "lock.fill")
                        .font(.footnote)
                        .foregroundStyle(palette.secondary)
                } else {
                    Button("Modifica") {
                        if isRecurringSeries {
                            showEditSeriesChoice = true
                        } else {
                            edit(.single)
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    Button(isRecurringSeries ? "Elimina" : "Elimina impegno", role: .destructive) {
                        if isRecurringSeries {
                            showDeleteSeriesChoice = true
                        } else {
                            delete(.occurrence)
                        }
                    }
                }
            }
            .padding(22)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(palette.background.ignoresSafeArea())
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Fine") { dismiss() }
                }
            }
            .confirmationDialog(
                "Modificare l'impegno ricorrente?",
                isPresented: $showEditSeriesChoice,
                titleVisibility: .visible
            ) {
                Button("Solo questa occorrenza") { edit(.single) }
                Button("Tutta la serie") { edit(.entireSeries) }
                Button("Questa e tutte le successive") { edit(.fromThisOccurrence) }
                Button("Intervallo personalizzato") { showRangePicker = true }
                Button("Annulla", role: .cancel) {}
            } message: {
                Text("Scegli quali occorrenze modificare. Le altre resteranno invariate.")
            }
            .confirmationDialog(
                "Eliminare l'impegno ricorrente?",
                isPresented: $showDeleteSeriesChoice,
                titleVisibility: .visible
            ) {
                Button("Solo questa occorrenza", role: .destructive) { delete(.occurrence) }
                Button("Questo segmento", role: .destructive) { delete(.segment) }
                Button("Tutta la serie", role: .destructive) { delete(.series) }
                Button("Annulla", role: .cancel) {}
            } message: {
                Text("Puoi eliminare questa data, tutte le occorrenze di questo segmento oppure l'intera serie, comprese le parti modificate in precedenza. Apple Calendar non verrà modificato.")
            }
            .sheet(isPresented: $showRangePicker) {
                RecurrenceRangePicker(
                    initialStart: entry.date ?? Date(),
                    initialEnd: rangePickerEnd
                ) { start, end in
                    edit(.customRange(start: start, end: end))
                }
            }
        }
        .tint(palette.gold)
    }
}

private struct RecurrenceRangePicker: View {
    @Environment(\.dismiss) private var dismiss
    @State private var start: Date
    @State private var end: Date
    let confirm: (Date, Date) -> Void

    init(initialStart: Date, initialEnd: Date, confirm: @escaping (Date, Date) -> Void) {
        _start = State(initialValue: initialStart)
        _end = State(initialValue: max(initialStart, initialEnd))
        self.confirm = confirm
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Occorrenze da modificare") {
                    DatePicker("Da", selection: $start, displayedComponents: .date)
                    DatePicker("A", selection: $end, displayedComponents: .date)
                }
                Text("Saranno modificate soltanto le occorrenze della serie comprese tra queste due date. Quelle precedenti e successive resteranno invariate.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .navigationTitle("Intervallo personalizzato")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Annulla") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Continua") {
                        confirm(start, end)
                        dismiss()
                    }
                    .disabled(Calendar.current.startOfDay(for: start) > Calendar.current.startOfDay(for: end))
                }
            }
        }
    }
}

struct CategoryEditor: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var store: CalendarStore
    let category: AppCategory?
    let palette: Palette
    @State private var name = ""
    @State private var hex = "D6A64B"
    @State private var emoji = "📅"

    private let emojiChoices = [
        "📅", "🎓", "✈️", "🎉", "💼", "🔔",
        "👤", "🎂", "🎊", "🏠", "🏥", "💪",
        "🎮", "🍽️", "🚗", "🎵", "📚", "💰",
        "🛒", "🏖️", "🎁", "❤️", "⚽", "🧳"
    ]
    private let colors = [
        "3988DB","42A878","A875C9","D6A64B","E56A63","8B929B",
        "D98AA7","4FA6A0","E07A5F","F2CC8F","81B29A","3D5A80",
        "9B5DE5","F15BB5","00BBF9","00F5D4","6C757D","C1121F",
        "386641","6A4C93","FF9F1C","2A9D8F","E76F51","577590"
    ]

    var body: some View {
        NavigationStack {
            Form {
                TextField("Nome categoria", text: $name)
                Section("Emoji della categoria") {
                    HStack(spacing: 14) {
                        TextField("Emoji", text: $emoji)
                            .font(.system(size: 34))
                            .multilineTextAlignment(.center)
                            .frame(width: 66, height: 52)
                            .background(palette.control, in: RoundedRectangle(cornerRadius: 12))
                        Text("Sarà mostrato nelle notifiche degli impegni associati a questo tag.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 6), spacing: 12) {
                        ForEach(emojiChoices, id: \.self) { choice in
                            Button { emoji = choice } label: {
                                Text(choice)
                                    .font(.system(size: 27))
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 7)
                                    .background(
                                        emoji == choice ? palette.control : .clear,
                                        in: RoundedRectangle(cornerRadius: 10)
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 6)
                }
                Section("Colore") {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 6), spacing: 14) {
                        ForEach(colors, id: \.self) { color in
                            Button { hex = color } label: {
                                Circle()
                                    .fill(Color(hex: color))
                                    .frame(width: 36, height: 36)
                                    .overlay(Circle().stroke(hex == color ? palette.primary : .clear, lineWidth: 3).padding(-3))
                                    .overlay {
                                        if hex == color {
                                            Image(systemName: "checkmark")
                                                .font(.caption.bold())
                                                .foregroundStyle(.white)
                                        }
                                    }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 8)
                }
            }
            .navigationTitle(category == nil ? "Nuova categoria" : "Modifica categoria")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Annulla") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Salva") { save() }
                        .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty ||
                                  emoji.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .onAppear {
                if let category {
                    name = category.name
                    hex = category.hex
                    emoji = category.notificationEmoji
                }
            }
        }
        .tint(palette.gold)
    }

    private func save() {
        let cleanedEmoji = emoji.trimmingCharacters(in: .whitespacesAndNewlines)
        if let category, let index = store.categories.firstIndex(where: { $0.id == category.id }) {
            store.categories[index].name = name.trimmingCharacters(in: .whitespacesAndNewlines)
            store.categories[index].hex = hex
            store.categories[index].emoji = cleanedEmoji
        } else {
            store.categories.append(AppCategory(
                name: name.trimmingCharacters(in: .whitespacesAndNewlines),
                hex: hex,
                emoji: cleanedEmoji
            ))
        }
        store.refreshNotifications()
        dismiss()
    }
}
struct ExpiredView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var store: CalendarStore
    @Binding var selectedCategories: Set<UUID>
    let palette: Palette
    let select: (CalendarEntry) -> Void
    @State private var query = ""

    private var items: [CalendarEntry] {
        store.entries.filter { item in
            guard let start = item.date else { return false }
            let finish = item.endDate ?? start
            let matchesCategory = selectedCategories.isEmpty || selectedCategories.contains(item.categoryID)
            let matchesQuery = query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || item.title.localizedCaseInsensitiveContains(query)
                || item.notes.localizedCaseInsensitiveContains(query)
            return finish < Date() && matchesCategory && matchesQuery
        }.sorted { ($0.endDate ?? $0.date ?? .distantPast) > ($1.endDate ?? $1.date ?? .distantPast) }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            Button("Tutti") { selectedCategories.removeAll() }
                                .buttonStyle(.bordered)
                                .tint(selectedCategories.isEmpty ? palette.gold : palette.secondary)
                            ForEach(store.categories) { category in
                                let active = selectedCategories.contains(category.id)
                                Button {
                                    if active { selectedCategories.remove(category.id) }
                                    else { selectedCategories.insert(category.id) }
                                } label: {
                                    HStack(spacing: 5) {
                                        Circle().fill(Color(hex: category.hex)).frame(width: 8, height: 8)
                                        Text(category.name)
                                    }
                                }
                                .buttonStyle(.bordered)
                                .tint(active ? palette.gold : palette.secondary)
                            }
                        }
                    }
                    .listRowBackground(palette.background)
                }
                Section("Eventi scaduti (\(items.count))") {
                    if items.isEmpty {
                        ContentUnavailableView("Nessun evento scaduto", systemImage: "checkmark.circle", description: Text("Prova a cambiare i tag selezionati."))
                    } else {
                        ForEach(items) { entry in
                            Button { select(entry); dismiss() } label: {
                                EntryRow(entry: entry, category: store.category(entry), p: palette)
                            }
                            .disabled(entry.isReadOnly)
                            .listRowBackground(palette.background)
                        }
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(palette.background)
            .navigationTitle("Eventi scaduti")
            .searchable(text: $query, prompt: "Cerca negli eventi scaduti")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Fine") { dismiss() }
                }
            }
        }
        .tint(palette.gold)
    }
}
struct SearchView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var store: CalendarStore
    let palette: Palette
    let select: (CalendarEntry) -> Void
    @State private var query = ""

    private var items: [CalendarEntry] {
        let now = Date()
        let matchingValidEntries = store.entries.filter { entry in
            let matchesQuery = query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                || entry.title.localizedCaseInsensitiveContains(query)
                || entry.notes.localizedCaseInsensitiveContains(query)
            guard matchesQuery else { return false }
            guard let start = entry.date else { return true }
            return (entry.endDate ?? start) >= now
        }

        // Per compleanni e festività la ricerca mostra soltanto la prossima
        // occorrenza corrispondente alla query, come nella vista Totale.
        let specialEntries = matchingValidEntries.filter {
            specialOccurrenceGroupKey(for: $0, categories: store.categories) != nil
        }
        let groupedSpecialEntries = Dictionary(grouping: specialEntries) {
            specialOccurrenceGroupKey(for: $0, categories: store.categories) ?? $0.id.uuidString
        }
        let nextSpecialOccurrences = groupedSpecialEntries.values.compactMap { group in
            group.min { ($0.date ?? .distantFuture) < ($1.date ?? .distantFuture) }
        }

        let ordinaryEntries = matchingValidEntries.filter {
            specialOccurrenceGroupKey(for: $0, categories: store.categories) == nil
        }
        return (ordinaryEntries + nextSpecialOccurrences).sorted {
            switch ($0.date, $1.date) {
            case let (left?, right?):
                if left != right { return left < right }
                return $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending
            case (_?, nil): return true
            case (nil, _?): return false
            case (nil, nil): return $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending
            }
        }
    }

    var body: some View {
        NavigationStack {
            List(items) { entry in
                Button { select(entry); dismiss() } label: {
                    EntryRow(entry: entry, category: store.category(entry), p: palette)
                }
                .disabled(entry.isReadOnly)
                .listRowBackground(palette.background)
            }
            .searchable(text: $query, prompt: "Cerca eventi e promemoria")
            .scrollContentBackground(.hidden)
            .background(palette.background)
            .navigationTitle("Cerca")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Fine") { dismiss() }
                }
            }
        }
    }
}

struct Palette {
    let dark: Bool
    var background: Color { Color(hex: dark ? "090A0C" : "EFE6D6") }; var card: Color { Color(hex: dark ? "17191D" : "F8F2E8") }; var control: Color { Color(hex: dark ? "292B30" : "E5D8C1") }; var chip: Color { Color(hex: dark ? "303237" : "E9DDC9") }; var primary: Color { Color(hex: dark ? "F5F1EA" : "3D3328") }; var secondary: Color { Color(hex: dark ? "A7A39C" : "817463") }; var gold: Color { Color(hex: dark ? "D7B66E" : "A27B39") }; var selectedText: Color { Color(hex: "211A10") }; var border: Color { Color(hex: dark ? "35373B" : "D8CBB7") }
}
extension Color { init(hex: String) { let v = UInt64(hex, radix: 16) ?? 0x888888; self.init(.sRGB, red: Double((v >> 16) & 255)/255, green: Double((v >> 8) & 255)/255, blue: Double(v & 255)/255, opacity: 1) } }
func monthTitle(_ date: Date) -> String { let f = DateFormatter(); f.locale = Locale(identifier: "it_IT"); f.dateFormat = "LLLL yyyy"; return f.string(from: date).capitalized }
func monthDates(_ month: Date) -> [Date?] { let c = Calendar.current; guard let interval = c.dateInterval(of: .month, for: month), let range = c.range(of: .day, in: .month, for: month) else { return [] }; let offset = (c.component(.weekday, from: interval.start) + 5) % 7; var dates: [Date?] = Array(repeating: nil, count: offset); for day in range { dates.append(c.date(byAdding: .day, value: day - 1, to: interval.start)) }; while dates.count % 7 != 0 { dates.append(nil) }; return dates }
