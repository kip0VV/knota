import AppIntents
import Foundation
import Security
import WidgetKit

private func simpleNotesSignedAppGroup() -> String {
  let configured = Bundle.main.object(forInfoDictionaryKey: "SimpleNotesAppGroup") as? String
  if let task = SecTaskCreateFromSelf(nil),
    let groups = SecTaskCopyValueForEntitlement(task, "com.apple.security.application-groups" as CFString, nil) as? [String],
    let signed = groups.first(where: { !$0.hasPrefix(".") && $0.hasSuffix(".io.github.kip0vv.SimpleNotes") })
  {
    return signed
  }
  if let configured, !configured.hasPrefix("."), configured.hasSuffix(".io.github.kip0vv.SimpleNotes") {
    return configured
  }
  return "group.io.github.kip0vv.SimpleNotes"
}

struct WidgetDayTask: Codable, Identifiable, DayPlanCarryItem {
  let id: UUID
  var day: String
  let text: String
  let time: String
  var completed: Bool
  let priority: Int?
  let fontSize: Double?
  var appliedWidgetCompletion: UUID? = nil
  var appliedWidgetCarryDay: String? = nil
  var manuallyOrdered: Bool? = nil
  var textSwatches: [UInt32]? = nil
}

struct DayPlanSnapshot: Codable {
  let libraryKey: String
  let tasks: [WidgetDayTask]
  // Confirmed portable decisions belong to this current library snapshot.
  // Old snapshots omit the optional field; no previous-root journal is copied.
  var carryDecisions: [DayPlanCarryDecision]? = nil
  var profileID: UUID? = nil
  var libraryInstance: String? = nil
}

struct DayPlanCompletionStamp: Codable, Equatable {
  let generation: UUID
  let completed: Bool
  let date: Date
  let day: String
  let profileID: UUID
  var libraryInstance: String? = nil
}
struct DayPlanCompletion: Codable {
  let generation: UUID
  let completed: Bool
  // Optional for all previous completion files and test fixtures. Never
  // manufacture historical dates from their filesystem timestamps.
  var profileID: UUID? = nil
  var activity: [DayPlanCompletionStamp]? = nil
  var libraryInstance: String? = nil
}

struct DayPlanNavigation: Codable {
  let baseDay: String
  let tomorrow: Bool
}

enum DayPlanWidgetFiles {
  static func day(_ date: Date) -> String {
    let formatter = DateFormatter()
    formatter.calendar = Calendar(identifier: .gregorian)
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "yyyy-MM-dd"
    return formatter.string(from: date)
  }

  static func snapshot(in root: URL? = container()) -> DayPlanSnapshot? {
    try? ProfileSecurityWidgetGate.withVisible(at: root) { root, gate in
      try loadSnapshot(in: root, gate: gate)
    }
  }

  static func container() -> URL? {
    FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: simpleNotesSignedAppGroup())
  }

  private static func loadSnapshot(in root: URL?, gate: ProfileSecurityWidgetGate.Policy) throws -> DayPlanSnapshot {
    guard let root else { throw DayPlanWidgetFailure.containerUnavailable }
    let bytes: Data
    do { bytes = try Data(contentsOf: root.appendingPathComponent("day-plan.json")) }
    catch { throw DayPlanWidgetFailure.snapshotUnreadable }
    guard let snapshot = try? JSONDecoder().decode(DayPlanSnapshot.self, from: bytes) else { throw DayPlanWidgetFailure.snapshotInvalid }
    guard snapshot.libraryKey == gate.libraryKey, snapshot.profileID == nil || snapshot.profileID == gate.owner else {
      throw DayPlanWidgetFailure.libraryChanged
    }
    return snapshot
  }

  static func setCompletion(libraryKey: String, id: UUID, completed: Bool, root: URL?, profileID: String? = nil) throws {
    try ProfileSecurityWidgetGate.withVisible(at: root, writing: true) { root, gate in
      let snapshot = try loadSnapshot(in: root, gate: gate)
      guard snapshot.profileID?.uuidString == profileID else { throw DayPlanWidgetFailure.libraryChanged }
      guard snapshot.libraryKey == libraryKey else { throw DayPlanWidgetFailure.libraryChanged }
      guard let task = snapshot.tasks.first(where: { $0.id == id }) else { throw DayPlanWidgetFailure.missingTask }
      guard let destination = completionFile(libraryKey, id, root: root) else {
        throw DayPlanWidgetFailure.invalidDestination
      }
      let prior = read(DayPlanCompletion.self, from: destination)
      let applicable = prior.flatMap { record in
        (record.profileID == nil || record.profileID == snapshot.profileID) &&
          (record.libraryInstance == nil || record.libraryInstance == snapshot.libraryInstance) ? record : nil
      }
      let actual = applicable.flatMap { $0.generation != task.appliedWidgetCompletion ? $0.completed : nil } ?? task.completed
      guard actual != completed else { return }
      let generation = UUID()
      // Carry real transition stamps in the SAME atomic completion write.
      // This also records transitions while the host is closed. No task text.
      var history = applicable?.activity ?? []
      if let owner = snapshot.profileID {
        let now = Date()
        history.append(.init(generation: generation, completed: completed,
          date: now, day: day(now), profileID: owner, libraryInstance: snapshot.libraryInstance))
      }
      do { try write(DayPlanCompletion(generation: generation, completed: completed,
        profileID: snapshot.profileID, activity: history.isEmpty ? nil : history, libraryInstance: snapshot.libraryInstance), to: destination) }
      catch { throw DayPlanWidgetFailure.writeFailed }
    }
  }

  private static func libraryDirectory(_ key: String, folder: String, root: URL? = container()) -> URL? {
    guard key.utf8.count == 64, key.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
      let root else { return nil }
    return root.appendingPathComponent(folder, isDirectory: true).appendingPathComponent(key, isDirectory: true)
  }

  static func completionFile(_ key: String, _ taskID: UUID, root: URL? = container()) -> URL? {
    libraryDirectory(key, folder: "day-plan-completions", root: root)?.appendingPathComponent(taskID.uuidString + ".json")
  }

  static func carryFolder(_ key: String, root: URL? = container()) -> URL? {
    libraryDirectory(key, folder: "day-plan-carry", root: root)
  }
  static func mergedCarry(_ snapshot: DayPlanSnapshot, journal: [DayPlanCarryDecision]) -> [DayPlanCarryDecision] {
    var result: [String: DayPlanCarryDecision] = [:]
    for decision in journal { result[decision.toDay] = decision }
    for decision in snapshot.carryDecisions ?? [] { result[decision.toDay] = decision }
    return result.values.sorted { $0.toDay < $1.toDay }
  }
  static func decideCarry(libraryKey: String, shownDay: String, accept: Bool,
    root: URL?, now: Date = .now, profileID: String? = nil) throws -> Bool {
    try ProfileSecurityWidgetGate.withVisible(at: root, writing: true) { root, gate in
      guard let days = DayPlanCarry.days(at: now), days.today == shownDay,
        let snapshot = try? loadSnapshot(in: root, gate: gate), snapshot.profileID?.uuidString == profileID, snapshot.libraryKey == libraryKey,
        let folder = carryFolder(libraryKey, root: root) else { return false }
      let decisions = mergedCarry(snapshot, journal: DayPlanCarryFiles.decisions(in: folder))
      guard !decisions.contains(where: { $0.toDay == shownDay }) else { return false }
      let tasks = effectiveTasks(snapshot, carry: decisions, root: root)
      let ids = accept ? DayPlanCarry.pendingIDs(tasks, yesterday: days.yesterday) : []
      try DayPlanCarryFiles.record(.init(id: UUID(), fromDay: days.yesterday, toDay: days.today, taskIDs: ids), in: folder)
      return true
    }
  }

  static func effectiveTasks(_ snapshot: DayPlanSnapshot, carry: [DayPlanCarryDecision],
    root: URL? = container()) -> [WidgetDayTask] {
    let updated = snapshot.tasks.map { original -> WidgetDayTask in
      var task = original
      if let edit = read(DayPlanCompletion.self, from: completionFile(snapshot.libraryKey, task.id, root: root)),
         (edit.profileID == nil || edit.profileID == snapshot.profileID),
         (edit.libraryInstance == nil || edit.libraryInstance == snapshot.libraryInstance),
         edit.generation != task.appliedWidgetCompletion {
        task.completed = edit.completed
      }
      return task
    }
    return DayPlanCarry.applied(mergedCarry(snapshot, journal: carry), to: updated)
  }

  static func setNavigation(libraryKey: String, tomorrow: Bool, root: URL?, now: Date = .now, profileID: String? = nil) throws -> Bool {
    try ProfileSecurityWidgetGate.withVisible(at: root, writing: true) { root, gate in
      guard let snapshot = try? loadSnapshot(in: root, gate: gate), snapshot.profileID?.uuidString == profileID, snapshot.libraryKey == libraryKey else { return false }
      try write(DayPlanNavigation(baseDay: day(now), tomorrow: tomorrow), to: navigationFile(libraryKey, root: root))
      return true
    }
  }

  static func navigationFile(_ key: String, root: URL? = container()) -> URL? {
    libraryDirectory(key, folder: "day-plan-navigation", root: root)?.appendingPathComponent("display.json")
  }

  static func read<Value: Decodable>(_ type: Value.Type, from url: URL?) -> Value? {
    guard let url, let bytes = try? Data(contentsOf: url) else { return nil }
    return try? JSONDecoder().decode(type, from: bytes)
  }

  static func write<Value: Encodable>(_ value: Value, to url: URL?) throws {
    guard let url else { throw CocoaError(.fileNoSuchFile) }
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try JSONEncoder().encode(value).write(to: url, options: .atomic)
  }
}

// Log only stage names: no paths, task content, UUIDs, or library keys.
enum DayPlanWidgetFailure: String, LocalizedError {
  case invalidTaskID, containerUnavailable, snapshotUnreadable, snapshotInvalid
  case libraryChanged, missingTask, invalidDestination, writeFailed

  var errorDescription: String? { "Не удалось изменить отметку в плане на день." }
}

@available(macOS 14, *)
struct SetDayPlanCompletionIntent: AppIntent {
  static var title: LocalizedStringResource = "Отметить дело в плане"
  static var isDiscoverable: Bool { false }

  @Parameter(title: "Локальный профиль") var profileID: String?
  @Parameter(title: "Библиотека") var libraryKey: String
  @Parameter(title: "Дело") var taskID: String
  @Parameter(title: "Выполнено") var completed: Bool

  init() {}
  init(libraryKey: String, taskID: UUID, completed: Bool, profileID: UUID? = nil) {
    self.profileID = profileID?.uuidString
    self.libraryKey = libraryKey
    self.taskID = taskID.uuidString
    self.completed = completed
  }

  func perform() async throws -> some IntentResult {
    NSLog("Day Plan widget completion started")
    do {
      guard let id = UUID(uuidString: taskID) else { throw DayPlanWidgetFailure.invalidTaskID }
      try DayPlanWidgetFiles.setCompletion(libraryKey: libraryKey, id: id, completed: completed,
        root: DayPlanWidgetFiles.container(), profileID: profileID)
    } catch let failure as DayPlanWidgetFailure {
      NSLog("Day Plan widget completion failed: %@", failure.rawValue)
      throw failure
    }
    NSLog("Day Plan widget completion persisted")
    return .result()
  }
}

@available(macOS 14, *)
struct MoveDayPlanIntent: AppIntent {
  static var title: LocalizedStringResource = "Другой день плана"
  static var isDiscoverable: Bool { false }

  @Parameter(title: "Локальный профиль") var profileID: String?
  @Parameter(title: "Библиотека") var libraryKey: String
  @Parameter(title: "Показать завтра") var tomorrow: Bool

  init() {}
  init(libraryKey: String, tomorrow: Bool, profileID: UUID? = nil) {
    self.profileID = profileID?.uuidString
    self.libraryKey = libraryKey
    self.tomorrow = tomorrow
  }

  func perform() async throws -> some IntentResult {
    do {
      _ = try DayPlanWidgetFiles.setNavigation(libraryKey: libraryKey, tomorrow: tomorrow, root: DayPlanWidgetFiles.container(), profileID: profileID)
    } catch { NSLog("Day Plan widget navigation unavailable") }
    return .result()
  }
}

@available(macOS 14, *)
struct DecideDayPlanCarryIntent: AppIntent {
  static var title: LocalizedStringResource = "Перенос вчерашних дел"
  static var isDiscoverable: Bool { false }

  @Parameter(title: "Локальный профиль") var profileID: String?
  @Parameter(title: "Библиотека") var libraryKey: String
  @Parameter(title: "День") var shownDay: String
  @Parameter(title: "Перенести") var accept: Bool

  init() {}
  init(libraryKey: String, day: String, accept: Bool, profileID: UUID? = nil) {
    self.profileID = profileID?.uuidString
    self.libraryKey = libraryKey
    self.shownDay = day
    self.accept = accept
  }

  func perform() async throws -> some IntentResult {
    if try DayPlanWidgetFiles.decideCarry(libraryKey: libraryKey, shownDay: shownDay, accept: accept,
      root: DayPlanWidgetFiles.container(), profileID: profileID) {
      WidgetCenter.shared.reloadTimelines(ofKind: "SimpleNotesDayPlan")
    }
    return .result()
  }
}
