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


func normalizedImportedHolidayTitle(_ title: String?) -> String {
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

func isFullCivilDayTimeBlock(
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

func isHolidayCategoryName(_ name: String?) -> Bool {
    let normalized = normalizedImportedHolidayTitle(name)
    return normalized.contains("festivita") || normalized.contains("holiday")
}

func isBirthdayCategoryName(_ name: String?) -> Bool {
    let normalized = normalizedImportedHolidayTitle(name)
    return normalized.contains("compleann") || normalized.contains("birthday")
}

func isSquareCalendarEventTag(_ entry: CalendarEntry, category: AppCategory) -> Bool {
    isHolidayCategoryName(category.name)
        || isBirthdayCategoryName(category.name)
        || entry.sourceKind == "holiday"
        || entry.sourceKind == "birthday"
}

func holidayAllDayEndDate(from startDate: Date, sourceEndDate: Date?) -> Date {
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

func holidayOccurrenceKey(title: String?, date: Date?) -> String? {
    guard let date else { return nil }
    let normalizedTitle = normalizedImportedHolidayTitle(title)
    guard !normalizedTitle.isEmpty else { return nil }
    let components = Calendar.current.dateComponents([.year, .month, .day], from: date)
    guard let year = components.year, let month = components.month, let day = components.day else {
        return nil
    }
    return "\(normalizedTitle)::\(year)-\(month)-\(day)"
}

func normalizingAndDeduplicatingImportedHolidays(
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

func isHolidayCalendarName(_ name: String) -> Bool {
    let normalized = normalizedImportedHolidayTitle(name)
    return normalized.contains("festivita") || normalized.contains("holiday")
}

func isSpecialCalendarEntry(
    _ entry: CalendarEntry,
    categories: [AppCategory]
) -> Bool {
    if entry.sourceKind == "holiday" || entry.sourceKind == "birthday" {
        return true
    }
    let categoryName = categories.first(where: { $0.id == entry.categoryID })?.name
    return isHolidayCategoryName(categoryName) || isBirthdayCategoryName(categoryName)
}

func specialOccurrenceGroupKey(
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

func holidayCivilDayKey(_ date: Date, calendar: Calendar = .current) -> String {
    let components = calendar.dateComponents([.year, .month, .day], from: date)
    return "\(components.year ?? 0)-\(components.month ?? 0)-\(components.day ?? 0)"
}

func easterSundayDate(for year: Int, calendar: Calendar = .current) -> Date? {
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

func italianNationalHolidayFallbackEntries(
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
                // Le vecchie importazioni date-only avevano inizio e fine uguali a mezzanotte.
                // Le convertiamo in giornata intera con fine esclusiva al giorno successivo.
                if migrated.sourceKind == "reminder",
                   migrated.isAllDay != true,
                   let reminderDate = migrated.date,
                   let oldEnd = migrated.endDate,
                   abs(oldEnd.timeIntervalSince(reminderDate)) < 1 {
                    let time = Calendar.current.dateComponents([.hour, .minute, .second], from: reminderDate)
                    if time.hour == 0 && time.minute == 0 && (time.second ?? 0) == 0 {
                        let dayStart = Calendar.current.startOfDay(for: reminderDate)
                        migrated.date = dayStart
                        migrated.endDate = Calendar.current.date(byAdding: .day, value: 1, to: dayStart)
                            ?? dayStart.addingTimeInterval(86400)
                        migrated.isAllDay = true
                    }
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
            grouping: entries.filter { $0.date != nil && $0.recurrenceGroupID != nil && $0.recurrenceFrequency != nil },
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
        for entry in entries where entry.date != nil && entry.reminderEnabled && !handledEntryIDs.contains(entry.id) {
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

