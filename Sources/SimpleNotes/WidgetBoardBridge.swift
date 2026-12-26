import AppKit
import CryptoKit
import Foundation
import WidgetKit
import Security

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

enum WidgetBoardBridge {
  struct FavoriteNote: Codable {
    let id: String
    let title: String
    let libraryKey: String?
    let profileID: UUID?

    init(id: String, title: String, libraryKey: String? = nil, profileID: UUID? = nil) {
      self.id = id
      self.title = title
      self.libraryKey = libraryKey
      self.profileID = profileID
    }
  }

  typealias DayTask = WidgetDayTask
  typealias DayCompletion = DayPlanCompletion

  // Keep the note's local path out of the desktop snapshot.
  private struct Card: Encodable {
    let id: String
    let day: String
    let text: String
    let completed: Bool
    let priority: Int?
    let x: Double
    let y: Double
    let width: Double?
    let height: Double?
    let scale: Double?
    let fontSize: Double?
    let priorityTint: [Double]?
    let backgroundOpacity: Double?
    let canvasPalette: [[Double]]?

    init(_ card: DateBoardCard) {
      id = card.id; day = card.day; text = card.text; completed = card.completed
      priority = card.priority; x = card.x; y = card.y; width = card.width
      height = card.height; scale = card.scale; fontSize = card.fontSize
      let appearance = NSApp.appearance ?? NSApp.effectiveAppearance
      var channels: [Double]?
      var palette: [[Double]]?
      appearance.performAsCurrentDrawingAppearance {
        if let color = card.priorityColor.usingColorSpace(.sRGB) {
          channels = [color.redComponent, color.greenComponent, color.blueComponent, color.alphaComponent]
        }
        let colors = [ModernPalette.surface, ModernPalette.line, ModernPalette.text, ModernPalette.muted]
          .compactMap { $0.usingColorSpace(.sRGB) }
        if colors.count == 4 { palette = colors.map { [$0.redComponent, $0.greenComponent, $0.blueComponent] } }
      }
      canvasPalette = palette
      priorityTint = channels
      backgroundOpacity = card.normalizedBackgroundOpacity
    }
  }

  private enum Snapshot: String, CaseIterable {
    case board = "date-board.json"
    case favorites = "favorites.json"
    case dayPlan = "day-plan.json"

    var kinds: [String] {
      switch self {
      case .board: return ["SimpleNotesDateBoard", "SimpleNotesCanvas"]
      case .favorites: return ["SimpleNotesFavorites"]
      case .dayPlan: return ["SimpleNotesDayPlan"]
      }
    }

    func reload() { kinds.forEach { WidgetCenter.shared.reloadTimelines(ofKind: $0) } }
  }

  static var group: String { simpleNotesSignedAppGroup() }
  private static var directory: URL? { FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) }

  // The host remembers its activation owner. A stale process cannot publish
  // under the gate installed in the App Group by a different principal.
  private static let ownerLock = NSLock()
  private static var owner: UUID?
  private static var activatedOwner: UUID? { ownerLock.withLock { owner } }

  private static func privacyDirectory(requiringProtection enabled: Bool) throws -> URL? {
    // A real host with a signed App Group must protect its old desktop data
    // even if this copy has no embedded extension. Test bundles intentionally
    // lack the production bundle ID/signature and never touch the user's group.
    let embedded = Bundle.main.builtInPlugInsURL.map {
      FileManager.default.fileExists(atPath: $0.appendingPathComponent("SimpleNotesDateBoard.appex").path)
    } ?? false
    let productionHost = Bundle.main.bundleIdentifier == "io.github.kip0vv.SimpleNotes"
    var entitlementGroup: String?
    if productionHost, let task = SecTaskCreateFromSelf(nil),
       let groups = SecTaskCopyValueForEntitlement(task, "com.apple.security.application-groups" as CFString, nil) as? [String] {
      entitlementGroup = groups.first { !$0.hasPrefix(".") && $0.hasSuffix(".io.github.kip0vv.SimpleNotes") }
    }
    if productionHost && enabled && entitlementGroup == nil {
      // An unsigned host cannot verify or scrub an older signed desktop widget.
      throw ProfileSecurityWidgetGate.Failure.unavailable
    }
    if embedded || entitlementGroup != nil {
      guard let directory else { throw ProfileSecurityWidgetGate.Failure.unavailable }
      return directory
    }
    return nil
  }

  static func configureLegacyPrivacy(library: URL) throws {
    guard let directory = try privacyDirectory(requiringProtection: false) else { return }
    let legacy = try ProfileSecurityWidgetGate.configureLegacy(libraryKey: libraryKey(library), at: directory)
    ownerLock.withLock { owner = legacy.owner }
    if legacy.changed { Snapshot.allCases.forEach { $0.reload() } }
  }

  static func configurePrivacy(profileID: UUID, library: URL, enabled: Bool) throws {
    if let directory = try privacyDirectory(requiringProtection: enabled) {
      let changed = try ProfileSecurityWidgetGate.configure(
        .init(owner: profileID, libraryKey: libraryKey(library), hidden: enabled), at: directory)
      if changed { Snapshot.allCases.forEach { $0.reload() } }
    }
    ownerLock.withLock { owner = profileID }
  }

  static var available: Bool {
    guard let extensions = Bundle.main.builtInPlugInsURL,
      FileManager.default.fileExists(atPath: extensions.appendingPathComponent("SimpleNotesDateBoard.appex").path) else { return false }
    return directory != nil
  }

  /// Links from cached/pre-profile timelines may open the generic Favorites
  /// list, but must never resolve to a file by path without its issuing owner.
  static func acceptsFavoriteOwner(_ raw: String?) -> Bool {
    guard let raw, let id = UUID(uuidString: raw), let owner = activatedOwner else { return false }
    return id == owner
  }

  static func publish(_ cards: [DateBoardCard], library: URL) {
    guard UserDefaults.standard.bool(forKey: "widgetEnabled"), available, isActiveLibrary(library) else { return }
    write(cards.map(Card.init), snapshot: .board, library: library)
  }

  static func publishFavorites(_ notes: [FavoriteNote], library: URL) {
    guard isActiveLibrary(library) else { return }
    let expected = libraryKey(library)
    guard notes.allSatisfy({ $0.libraryKey == expected }) else { return }
    guard let profileID = activatedOwner else { return }
    let scoped = notes.map { FavoriteNote(id: $0.id, title: $0.title, libraryKey: expected, profileID: profileID) }
    write(scoped, snapshot: .favorites, library: library)
  }

  static func libraryKey(_ library: URL) -> String {
    let path = library.standardizedFileURL.resolvingSymlinksInPath().path
    return SHA256.hash(data: Data(path.utf8)).map { String(format: "%02x", $0) }.joined()
  }

  // A stale date/plan controller may still persist its old library, but only
  // the currently selected library is ever allowed to reach desktop snapshots.
  static func isActiveLibrary(_ library: URL, defaults: UserDefaults = .standard) -> Bool {
    guard let activePath = defaults.string(forKey: "notesDirectory"), !activePath.isEmpty else { return false }
    let active = URL(fileURLWithPath: activePath, isDirectory: true)
    return active.standardizedFileURL.resolvingSymlinksInPath().path ==
      library.standardizedFileURL.resolvingSymlinksInPath().path
  }

  static func publishDayPlan(_ tasks: [DayTask], library: URL, carryDecisions: [DayPlanCarryDecision] = []) {
    guard isActiveLibrary(library) else { return }
    write(DayPlanSnapshot(libraryKey: libraryKey(library), tasks: tasks,
      carryDecisions: carryDecisions.isEmpty ? nil : carryDecisions, profileID: activatedOwner,
      libraryInstance: ProfileActivityStore.widgetInstance(library: library)), snapshot: .dayPlan, library: library)
  }

  static func dayPlanCarryDecisions(library: URL) -> [DayPlanCarryDecision] {
    guard available, let directory else { return [] }
    let folder = directory.appendingPathComponent("day-plan-carry", isDirectory: true)
      .appendingPathComponent(libraryKey(library), isDirectory: true)
    return DayPlanCarryFiles.decisions(in: folder)
  }

  // The host and WidgetKit use the same immutable per-day decision when
  // publishing is enabled. Always reread decisions to resolve a racing tap.
  @discardableResult
  static func recordDayPlanCarryDecision(_ decision: DayPlanCarryDecision, library: URL) throws -> Bool {
    guard UserDefaults.standard.bool(forKey: "widgetEnabled"), available, isActiveLibrary(library), let directory else { return false }
    let datePattern = #"^[0-9]{4}-[0-9]{2}-[0-9]{2}$"#
    guard decision.fromDay.range(of: datePattern, options: .regularExpression) != nil,
      decision.toDay.range(of: datePattern, options: .regularExpression) != nil,
      decision.fromDay < decision.toDay else {
      throw CocoaError(.fileWriteInvalidFileName)
    }
    let folder = directory.appendingPathComponent("day-plan-carry", isDirectory: true)
      .appendingPathComponent(libraryKey(library), isDirectory: true)
    try DayPlanCarryFiles.record(decision, in: folder)
    Snapshot.dayPlan.reload()
    return true
  }

  static func dayPlanCompletions(library: URL) -> [UUID: DayCompletion] {
    guard available, let directory else { return [:] }
    let folder = directory.appendingPathComponent("day-plan-completions", isDirectory: true)
      .appendingPathComponent(libraryKey(library), isDirectory: true)
    guard let files = try? FileManager.default.contentsOfDirectory(at: folder,
      includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { return [:] }
    var result: [UUID: DayCompletion] = [:]
    let instance = ProfileActivityStore.widgetInstance(library: library)
    let owner = activatedOwner
    for url in files {
      guard url.pathExtension == "json", let id = UUID(uuidString: url.deletingPathExtension().lastPathComponent),
        let bytes = try? Data(contentsOf: url), let change = try? JSONDecoder().decode(DayCompletion.self, from: bytes),
        (change.profileID == nil || change.profileID == owner),
        (change.libraryInstance == nil || change.libraryInstance == instance) else { continue }
      result[id] = change
    }
    return result
  }

  static func dayPlanCompletion(for taskID: UUID, library: URL) -> DayCompletion? {
    dayPlanCompletions(library: library)[taskID]
  }

  static func requestRefresh() {
    guard available else { return }
    Snapshot.allCases.forEach { $0.reload() }
  }

  static func clearSnapshots() {
    guard available, let directory, let author = activatedOwner else { return }
    try? ProfileSecurityWidgetGate.withVisible(at: directory, writing: true) { directory, gate in
      guard gate.owner == author else { return }
      for snapshot in Snapshot.allCases {
        let url = directory.appendingPathComponent(snapshot.rawValue)
        do { try FileManager.default.removeItem(at: url) }
        catch let error as CocoaError where error.code == .fileNoSuchFile { /* already absent */ }
      }
    }
    Snapshot.allCases.forEach { $0.reload() }
  }

  private static func write<Value: Encodable>(_ value: Value, snapshot: Snapshot, library: URL) {
    guard UserDefaults.standard.bool(forKey: "widgetEnabled"), available, let directory, let author = activatedOwner else { return }
    do {
      let changed = try ProfileSecurityWidgetGate.withVisible(at: directory, writing: true) { directory, gate -> Bool in
        guard gate.owner == author, gate.libraryKey == libraryKey(library) else { return false }
        let url = directory.appendingPathComponent(snapshot.rawValue)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let data = try encoder.encode(value)
        guard (try? Data(contentsOf: url)) != data else { return false }
        try data.write(to: url, options: .atomic)
        return true
      }
      if changed { snapshot.reload() }
    } catch { /* Missing, private, or unavailable: do not publish or log content. */ }
  }
}
