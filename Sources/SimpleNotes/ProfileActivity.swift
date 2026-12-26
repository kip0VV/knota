import Foundation
import Darwin

// One local journal beside the bound library, not a second store of documents.
typealias ProfileActivityPeriod = ProfileOverviewPeriod

enum ProfileActivityKind: String, Codable, Hashable {
  case noteCreated, noteEdited, taskCompleted, taskReopened
  var isActivity: Bool { self != .taskReopened }
}

enum ProfileActivityTargetKind: String, Codable, Hashable {
  case note, dayTask, dateCard
}

struct ProfileActivityEntry: Codable, Equatable, Identifiable {
  let eventID: UUID
  /// Existing document/card/task identity. The namespace also participates in identity.
  let id: UUID
  let targetKind: ProfileActivityTargetKind
  let kind: ProfileActivityKind
  let date: Date
  /// Local calendar day at the time of the real action; never inferred from file mtime.
  let day: String

  fileprivate var valid: Bool {
    date.timeIntervalSinceReferenceDate.isFinite && ProfileActivityStore.isValidDay(day)
      && ((kind == .noteCreated || kind == .noteEdited) == (targetKind == .note))
  }
}

/// A credit-bearing day, not the underlying transition journal. Empty known
/// days and days outside observed history have different meanings.
struct ProfileActivityDay: Equatable {
  enum State: Equatable { case outsidePeriod, beforeTracking, known, future }
  let day: String
  let state: State
  let created: [ProfileActivityEntry]
  let edited: [ProfileActivityEntry]
  let completed: [ProfileActivityEntry]
  var total: Int { created.count + edited.count + completed.count }
  var entries: [ProfileActivityEntry] { created + edited + completed }
}

struct ProfileActivitySnapshot {
  let startedAt: Date?
  let trackingStartDay: String
  let todayDay: String
  let periodStartDay: String
  let timeZoneID: String
  let created: [ProfileActivityEntry]
  let edited: [ProfileActivityEntry]
  let completed: [ProfileActivityEntry]
  let activities: [ProfileActivityEntry]
  let activeDays: [String]
  /// The same 365 local dates as the totals, grouped by action day. No
  /// expired entries, reopened tasks or duplicate same-day notes are exposed.
  let calendar: [String: [ProfileActivityEntry]]

  func daySummary(for day: String) -> ProfileActivityDay {
    let state: ProfileActivityDay.State = day > todayDay ? .future
      : day < periodStartDay ? .outsidePeriod
      : day < trackingStartDay ? .beforeTracking : .known
    let entries = state == .known ? (calendar[day] ?? []) : []
    return ProfileActivityDay(day: day, state: state,
      created: entries.filter { $0.kind == .noteCreated },
      edited: entries.filter { $0.kind == .noteEdited },
      completed: entries.filter { $0.kind == .taskCompleted })
  }
}

/// A successful, attributable action in the active, explicitly selected library.
/// A copy of the library never inherits activity credit from the original.
/// Each physical directory has a separate journal,
/// and Widget journals are additionally path-scoped.
struct ProfileActivityStore {
  let library: URL
  let profileID: UUID

  private struct Journal: Codable {
    let schemaVersion: Int
    let profileID: UUID
    let libraryID: UUID
    let scope: ProfileLibraryScope
    var startedAt: Date
    // Older journals record the start instant but not its original local day.
    // Once derived, the day stays stable when the device time zone changes.
    var startedDay: String? = nil
    var entries: [ProfileActivityEntry]
  }
  private struct Target: Hashable {
    let kind: ProfileActivityTargetKind
    let id: UUID
    init(_ event: ProfileActivityEntry) { kind = event.targetKind; id = event.id }
  }
  static let changed = Notification.Name.knotaProfileActivityDidChange
  static let failed = Notification.Name("KnotaProfileActivityFailed")
  private static let limit = 16 * 1024 * 1024

  /// Non-path instance token used only in the local WidgetKit completion
  /// journal. Prevents an old widget stamp being credited to a replacement
  /// library at the same path or a copied library with the same portable ID.
  static func widgetInstance(library: URL) -> String? {
    var info = stat()
    let root = library.standardizedFileURL.resolvingSymlinksInPath()
    guard lstat(root.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { return nil }
    return "\(Int64(info.st_dev)):\(UInt64(info.st_ino)):\(Int64(info.st_birthtimespec.tv_sec)):\(Int64(info.st_birthtimespec.tv_nsec))"
  }
  static func day(_ date: Date, timeZone: TimeZone = .current) -> String {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = timeZone
    let c = calendar.dateComponents([.year, .month, .day], from: date)
    return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
  }

  fileprivate static func isValidDay(_ day: String) -> Bool {
    let pieces = day.split(separator: "-", omittingEmptySubsequences: false)
    guard day.utf8.count == 10, pieces.count == 3, pieces[0].count == 4,
      pieces[1].count == 2, pieces[2].count == 2,
      let y = Int(pieces[0]), let m = Int(pieces[1]), let d = Int(pieces[2]), y > 0 else { return false }
    var calendar = Calendar(identifier: .gregorian); calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    guard let date = calendar.date(from: DateComponents(year: y, month: m, day: d)),
      Self.day(date, timeZone: calendar.timeZone) == day else { return false }
    return true
  }

  private func mutate<T>(at now: Date, timeZone: TimeZone = .current,
    _ operation: (inout Journal) throws -> T) throws -> T {
    guard now.timeIntervalSinceReferenceDate.isFinite, library.isFileURL else { throw LocalProfileError.invalid }
    let canonical = library.standardizedFileURL.resolvingSymlinksInPath()
    let root = open(canonical.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    guard root >= 0 else { throw LocalProfileStore.posix() }
    defer { close(root) }
    var info = stat()
    guard fstat(root, &info) == 0 else { throw LocalProfileStore.posix() }
    // Only an already-bound profile/library may create this journal.
    let metadata = openat(root, ".simplenotes", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    guard metadata >= 0 else { throw LocalProfileStore.posix() }
    defer { close(metadata) }
    return try LocalProfileStore.lock(metadata, name: "profile-activity.lock") {
      guard let ownerBytes = try LocalProfileStore.read(metadata, name: "profile-owner.json") else {
        throw LocalProfileError.noProfile
      }
      let owner = try JSONDecoder().decode(LocalProfileLibraryBinding.self, from: ownerBytes)
      guard owner.schemaVersion == 1, owner.profileID == profileID else { throw LocalProfileError.foreignOwner }
      let scope = ProfileLibraryScope(profileID: profileID, libraryID: owner.libraryID,
        device: Int64(info.st_dev), inode: UInt64(info.st_ino),
        birthSecond: Int64(info.st_birthtimespec.tv_sec), birthNanosecond: Int64(info.st_birthtimespec.tv_nsec))
      // Same-volume moves preserve the scope. A copy starts its own history,
      // rather than reusing the portable UUID as a global library identity.
      let dataName = "profile-activity-\(scope.device)-\(scope.inode)-\(scope.birthSecond)-\(scope.birthNanosecond).json"
      let bytes = try LocalProfileStore.read(metadata, name: dataName, maxBytes: Self.limit)
      var journal = try bytes.map { try JSONDecoder().decode(Journal.self, from: $0) }
        ?? Journal(schemaVersion: 1, profileID: profileID, libraryID: owner.libraryID, scope: scope,
          startedAt: now, startedDay: Self.day(now, timeZone: timeZone), entries: [])
      guard journal.schemaVersion == 1, journal.profileID == profileID, journal.libraryID == owner.libraryID, journal.scope == scope,
        journal.startedAt.timeIntervalSinceReferenceDate.isFinite,
        journal.startedDay.map(Self.isValidDay) ?? true,
        Set(journal.entries.map(\.eventID)).count == journal.entries.count, journal.entries.allSatisfy(\.valid) else {
        throw LocalProfileError.invalid
      }
      let oldCount = journal.entries.count
      let oldStart = journal.startedAt
      let oldStartDay = journal.startedDay
      if journal.startedDay == nil {
        // Legacy start instant has no zone metadata. Retain all authentic
        // earlier-day events; never synthesize event counts from timestamps.
        let fallback = Self.day(journal.startedAt, timeZone: timeZone)
        journal.startedDay = min(fallback, journal.entries.map(\.day).min() ?? fallback)
      }
      let result = try operation(&journal)
      if bytes == nil || oldCount != journal.entries.count || oldStart != journal.startedAt || oldStartDay != journal.startedDay {
        let data = try JSONEncoder().encode(journal)
        guard data.count <= Self.limit else { throw LocalProfileError.invalid }
        guard try LocalProfileStore.read(metadata, name: dataName, maxBytes: Self.limit) == bytes else {
          throw LocalProfileError.conflict
        }
        try LocalProfileStore.write(metadata, name: dataName, data: data, exclusive: bytes == nil)
      }
      return result
    }
  }

  /// Initialize a known start date without manufacturing any activity.
  func start(at now: Date = .now, timeZone: TimeZone = .current) throws {
    try mutate(at: now, timeZone: timeZone) { _ in () }
  }

  private func include(_ entry: ProfileActivityEntry, in journal: inout Journal) {
    journal.startedAt = min(journal.startedAt, entry.date)
    journal.startedDay = min(journal.startedDay ?? entry.day, entry.day)
    journal.entries.append(entry)
  }

  func recordNote(id: UUID, created: Bool, at now: Date = .now, timeZone: TimeZone = .current) throws {
    let entry = ProfileActivityEntry(eventID: UUID(), id: id, targetKind: .note,
      kind: created ? .noteCreated : .noteEdited, date: now, day: Self.day(now, timeZone: timeZone))
    guard entry.valid else { throw LocalProfileError.invalid }
    let changed = try mutate(at: now, timeZone: timeZone) { state -> Bool in
      // Creation is one event for the entire identity. Edits are at most one
      // per note/day, independent of autosave cadence or window count.
      guard !state.entries.contains(where: {
        $0.id == id && $0.targetKind == .note && $0.kind == entry.kind && (created || $0.day == entry.day)
      }) else { return false }
      include(entry, in: &state); return true
    }
    if changed { NotificationCenter.default.post(name: Self.changed, object: nil) }
  }

  /// Explicit task transition after the authoritative task write succeeded.
  func recordTask(id: UUID, targetKind: ProfileActivityTargetKind = .dayTask, completed: Bool,
    at now: Date = .now, timeZone: TimeZone = .current, eventID: UUID = UUID()) throws {
    guard targetKind != .note else { throw LocalProfileError.invalid }
    let entry = ProfileActivityEntry(eventID: eventID, id: id, targetKind: targetKind,
      kind: completed ? .taskCompleted : .taskReopened, date: now, day: Self.day(now, timeZone: timeZone))
    guard entry.valid else { throw LocalProfileError.invalid }
    let changed = try mutate(at: now, timeZone: timeZone) { state -> Bool in
      guard !state.entries.contains(where: { $0.eventID == eventID }) else { return false }
      // The authoritative planner supplies only confirmed transitions; a
      // genuine later completion remains creditable even if a separate import
      // or restored task changed its state without an observed reopen event.
      include(entry, in: &state); return true
    }
    if changed { NotificationCenter.default.post(name: Self.changed, object: nil) }
  }

  /// Widget writes contain actual transition stamps; legacy files have none.
  /// Do not assign new dates to old completed rows. Importing the same
  /// generation any number of times is a no-op, including after app relaunch.
  func ingestWidgetCompletions(_ completions: [UUID: DayPlanCompletion], at now: Date = .now) throws {
    guard let instance = Self.widgetInstance(library: library) else { throw LocalProfileError.inaccessible }
    let entries = completions.flatMap { task, change in
      (change.activity ?? []).compactMap { stamp -> ProfileActivityEntry? in
        guard stamp.profileID == profileID, stamp.libraryInstance == instance, stamp.date <= now else { return nil }
        let entry = ProfileActivityEntry(eventID: stamp.generation, id: task, targetKind: .dayTask,
          kind: stamp.completed ? .taskCompleted : .taskReopened, date: stamp.date, day: stamp.day)
        return entry.valid ? entry : nil
      }
    }
    guard !entries.isEmpty else { return }
    let changed = try mutate(at: now) { state -> Bool in
      var known = Set(state.entries.map(\.eventID))
      let additions = entries.filter { known.insert($0.eventID).inserted }
      guard !additions.isEmpty else { return false }
      for entry in additions { include(entry, in: &state) }
      return true
    }
    if changed { NotificationCenter.default.post(name: Self.changed, object: nil) }
  }

  /// Daily credit is the sole source of all three totals, heatmap intensity
  /// and day detail. Edits count unique note/day, excluding the creation day.
  /// A completed task contributes to exactly one day of its latest observed
  /// completion run, only if still completed in the authoritative live store.
  /// Reopened/deleted tasks do not inflate any past day. The raw journal and
  /// original action dates are retained for audit/compatibility, not exposed.
  /// A rolling 365 local calendar dates, including today. Older events may
  /// still be needed to deduplicate identity/transition history internally,
  /// but no older credit leaves this snapshot.
  static let annualDayCount = 365
  func snapshot(completedTaskIDs: Set<UUID>,
    completedDateCardIDs: Set<UUID> = [], now: Date = .now, timeZone: TimeZone = .current) throws -> ProfileActivitySnapshot {
    try mutate(at: now, timeZone: timeZone) { state in
      var calendar = Calendar(identifier: .gregorian); calendar.timeZone = timeZone
      let today = Self.day(now, timeZone: timeZone)
      let trackingStart = state.startedDay ?? Self.day(state.startedAt, timeZone: timeZone)
      let periodStart = calendar.date(byAdding: .day, value: 1-Self.annualDayCount,
        to: calendar.startOfDay(for: now)).map { Self.day($0, timeZone: timeZone) } ?? today

      struct NoteDay: Hashable {
        let id: UUID
        let day: String
        init(_ entry: ProfileActivityEntry) { id = entry.id; day = entry.day }
      }
      // Preserve captured event-local day even when the device changes zone;
      // current zone determines today and the rolling window boundaries.
      // Actual time also excludes accidentally future events on today's date.
      let history = state.entries.enumerated().filter {
        $0.element.date <= now && $0.element.day <= today
      }.sorted { a, b in
        a.element.date == b.element.date ? a.offset < b.offset : a.element.date < b.element.date
      }.map(\.element)
      var creation = [UUID: ProfileActivityEntry]()
      var editing = [NoteDay: ProfileActivityEntry]()
      var taskState = [Target: ProfileActivityEntry]()
      for event in history {
        switch event.kind {
        case .noteCreated:
          // An identity is created once, even if an old journal is replayed.
          if creation[event.id] == nil { creation[event.id] = event }
        case .noteEdited:
          editing[NoteDay(event)] = event
        case .taskCompleted, .taskReopened:
          let target = Target(event)
          // Consecutive same-state observations (different event IDs possible
          // across windows) are not another transition or a shifted day.
          // An actual reopen followed by completion starts a new run.
          if taskState[target]?.kind != event.kind { taskState[target] = event }
        }
      }
      let creationDays = Set(creation.values.map(NoteDay.init))
      let edits = editing.values.filter { !creationDays.contains(NoteDay($0)) }
      let completed = taskState.values.filter { event in
        guard event.kind == .taskCompleted else { return false }
        return event.targetKind == .dayTask ? completedTaskIDs.contains(event.id) : completedDateCardIDs.contains(event.id)
      }
      let credits = (Array(creation.values) + edits + completed).sorted {
        // Deterministic ordering from immutable events, even when dictionary
        // iteration order differs; list and grid share the same snapshot.
        if $0.date != $1.date { return $0.date > $1.date }
        return $0.eventID.uuidString < $1.eventID.uuidString
      }
      let periodEvents = credits.filter { $0.day >= periodStart && $0.day <= today && $0.day >= trackingStart }
      return ProfileActivitySnapshot(startedAt: state.startedAt, trackingStartDay: trackingStart,
        todayDay: today, periodStartDay: periodStart, timeZoneID: timeZone.identifier,
        created: periodEvents.filter { $0.kind == .noteCreated },
        edited: periodEvents.filter { $0.kind == .noteEdited },
        completed: periodEvents.filter { $0.kind == .taskCompleted },
        activities: periodEvents, activeDays: Array(Set(periodEvents.map(\.day))).sorted(),
        calendar: Dictionary(grouping: periodEvents, by: \.day))
    }
  }

  /// Legacy callers and persisted week/month/all-time preferences remain
  /// decodable, but no longer select a different or longer data window.
  func snapshot(period _: ProfileActivityPeriod, completedTaskIDs: Set<UUID>,
    completedDateCardIDs: Set<UUID> = [], now: Date = .now, timeZone: TimeZone = .current) throws -> ProfileActivitySnapshot {
    try snapshot(completedTaskIDs: completedTaskIDs, completedDateCardIDs: completedDateCardIDs,
      now: now, timeZone: timeZone)
  }
}

extension Notification.Name {
  static let knotaProfileActivityDidChange = Notification.Name("KnotaProfileActivityChanged")
}
