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

struct ProfileActivitySnapshot {
  let startedAt: Date?
  let period: ProfileActivityPeriod
  let created: [ProfileActivityEntry]
  let completed: [ProfileActivityEntry]
  let activities: [ProfileActivityEntry]
  let activeDays: [String]
  /// All recorded history for browsing the compact calendar.
  let calendar: [String: [ProfileActivityEntry]]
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

  private func mutate<T>(at now: Date, _ operation: (inout Journal) throws -> T) throws -> T {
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
        ?? Journal(schemaVersion: 1, profileID: profileID, libraryID: owner.libraryID, scope: scope, startedAt: now, entries: [])
      guard journal.schemaVersion == 1, journal.profileID == profileID, journal.libraryID == owner.libraryID, journal.scope == scope,
        journal.startedAt.timeIntervalSinceReferenceDate.isFinite,
        Set(journal.entries.map(\.eventID)).count == journal.entries.count, journal.entries.allSatisfy(\.valid) else {
        throw LocalProfileError.invalid
      }
      let oldCount = journal.entries.count
      let oldStart = journal.startedAt
      let result = try operation(&journal)
      if bytes == nil || oldCount != journal.entries.count || oldStart != journal.startedAt {
        let data = try JSONEncoder().encode(journal)
        guard data.count <= Self.limit else { throw LocalProfileError.invalid }
        try LocalProfileStore.write(metadata, name: dataName, data: data, exclusive: bytes == nil)
      }
      return result
    }
  }

  /// Initialize a known start date without manufacturing any activity.
  func start(at now: Date = .now) throws { try mutate(at: now) { _ in () } }

  func recordNote(id: UUID, created: Bool, at now: Date = .now, timeZone: TimeZone = .current) throws {
    let entry = ProfileActivityEntry(eventID: UUID(), id: id, targetKind: .note,
      kind: created ? .noteCreated : .noteEdited, date: now, day: Self.day(now, timeZone: timeZone))
    let changed = try mutate(at: now) { state -> Bool in
      // Creation is one event for the entire identity. Edits are at most one
      // per note/day, independent of autosave cadence or window count.
      guard !state.entries.contains(where: {
        $0.id == id && $0.targetKind == .note && $0.kind == entry.kind && (created || $0.day == entry.day)
      }) else { return false }
      state.entries.append(entry); return true
    }
    if changed { NotificationCenter.default.post(name: Self.changed, object: nil) }
  }

  /// Explicit task transition after the authoritative task write succeeded.
  func recordTask(id: UUID, targetKind: ProfileActivityTargetKind = .dayTask, completed: Bool,
    at now: Date = .now, timeZone: TimeZone = .current, eventID: UUID = UUID()) throws {
    guard targetKind != .note else { throw LocalProfileError.invalid }
    let entry = ProfileActivityEntry(eventID: eventID, id: id, targetKind: targetKind,
      kind: completed ? .taskCompleted : .taskReopened, date: now, day: Self.day(now, timeZone: timeZone))
    let changed = try mutate(at: now) { state -> Bool in
      guard !state.entries.contains(where: { $0.eventID == eventID }) else { return false }
      // The authoritative planner supplies only confirmed transitions; a
      // genuine later completion remains creditable even if a separate import
      // or restored task changed its state without an observed reopen event.
      state.entries.append(entry); return true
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
      if let earliest = additions.map(\.date).min() { state.startedAt = min(state.startedAt, earliest) }
      state.entries.append(contentsOf: additions)
      return true
    }
    if changed { NotificationCenter.default.post(name: Self.changed, object: nil) }
  }

  /// Completed counts reflect *current live* completed task/card IDs, while
  /// creation and calendars describe recorded history (deleted targets may
  /// be unavailable in the UI). No count uses file counts or modification dates.
  func snapshot(period: ProfileActivityPeriod, completedTaskIDs: Set<UUID>,
    completedDateCardIDs: Set<UUID> = [], now: Date = .now, timeZone: TimeZone = .current) throws -> ProfileActivitySnapshot {
    try mutate(at: now) { state in
      var calendar = Calendar(identifier: .gregorian); calendar.timeZone = timeZone
      let today = Self.day(now, timeZone: timeZone)
      let duration: Int
      switch period { case .week: duration = 7; case .month: duration = 30; case .allTime: duration = 0 }
      let first = duration > 0
        ? calendar.date(byAdding: .day, value: 1-duration, to: calendar.startOfDay(for: now)).map { Self.day($0, timeZone: timeZone) }
        : nil
      func inPeriod(_ event: ProfileActivityEntry) -> Bool {
        event.day <= today && (first.map { event.day >= $0 } ?? true)
      }
      let history = state.entries.enumerated().filter { $0.element.day <= today }
        .sorted { a, b in a.element.date == b.element.date ? a.offset > b.offset : a.element.date > b.element.date }
        .map(\.element)
      struct DayAction: Hashable {
        let target: Target
        let day: String
        let kind: ProfileActivityKind
      }
      var seenDayActions = Set<DayAction>()
      let summarizedHistory = history.filter {
        seenDayActions.insert(DayAction(target: Target($0), day: $0.day, kind: $0.kind)).inserted
      }
      let periodEvents = summarizedHistory.filter(inPeriod)
      var noteIDs = Set<UUID>()
      let created = periodEvents.filter { $0.kind == .noteCreated && noteIDs.insert($0.id).inserted }
      var seenTasks = Set<Target>()
      let completed = history.filter { event in
        guard event.targetKind != .note, seenTasks.insert(Target(event)).inserted,
          event.kind == .taskCompleted, inPeriod(event) else { return false }
        return event.targetKind == .dayTask ? completedTaskIDs.contains(event.id) : completedDateCardIDs.contains(event.id)
      }
      return ProfileActivitySnapshot(startedAt: state.startedAt, period: period,
        created: created, completed: completed, activities: periodEvents,
        activeDays: Array(Set(periodEvents.filter { $0.kind.isActivity }.map(\.day))).sorted(),
        calendar: Dictionary(grouping: summarizedHistory, by: \.day))
    }
  }
}

extension Notification.Name {
  static let knotaProfileActivityDidChange = Notification.Name("KnotaProfileActivityChanged")
}
