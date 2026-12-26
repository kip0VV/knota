import Darwin
import Foundation

/// Shared by the host and BOTH widget extensions. A missing, corrupt, or
/// inaccessible gate means that no content may be read or published.
/// The lock has a stable inode (never rename its file); the policy is replaced
/// atomically. No Keychain capability, path, title, or note text is stored here.
enum ProfileSecurityWidgetGate {
  struct Policy: Codable, Equatable {
    let owner: UUID
    let libraryKey: String
    let hidden: Bool
    var legacy: Bool? = nil
  }
  enum Failure: LocalizedError {
    case unavailable, denied
    var errorDescription: String? {
      switch self {
      case .unavailable: return "Не удалось подтвердить доступ knota к хранилищу виджетов. Нужна сборка с действующей подписью и общей группой приложения."
      case .denied: return "Содержимое профиля скрыто. Действия виджета недоступны."
      }
    }
  }
  static let snapshots = ["favorites.json", "date-board.json", "day-plan.json"]
  private static let name = "widget-privacy.v1.json"

  private static func withLock<T>(_ root: URL?, exclusive: Bool, _ work: (URL) throws -> T) throws -> T {
    guard let root else { throw Failure.unavailable }
    let fd = open(root.appendingPathComponent(".widget-privacy.lock").path, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
    guard fd >= 0 else { throw Failure.unavailable }
    defer { close(fd) }
    var outcome: Int32
    repeat { outcome = flock(fd, exclusive ? LOCK_EX : LOCK_SH) } while outcome == -1 && errno == EINTR
    guard outcome == 0 else { throw Failure.unavailable }
    defer { _ = flock(fd, LOCK_UN) }
    return try work(root)
  }

  private static func policy(_ root: URL) throws -> Policy {
    try JSONDecoder().decode(Policy.self, from: Data(contentsOf: root.appendingPathComponent(name)))
  }

  // Named ownership outlives a missing/corrupted policy. Never resurrect
  // an already claimed App Group as a new legacy library.
  private static let claimName = "widget-profile-owner.v1.json"
  private static func claim(_ root: URL) throws -> UUID? {
    do { return try JSONDecoder().decode(UUID.self, from: Data(contentsOf: root.appendingPathComponent(claimName))) }
    catch let error as CocoaError where error.code == .fileReadNoSuchFile { return nil }
  }
  private static func verifiedPolicy(_ root: URL) throws -> Policy {
    let gate = try policy(root), ownerClaim = try claim(root)
    guard gate.legacy == true ? ownerClaim == nil : ownerClaim == gate.owner else { throw Failure.denied }
    return gate
  }

  static func isHidden(at root: URL?) -> Bool {
    (try? withLock(root, exclusive: false) { try verifiedPolicy($0).hidden }) ?? true
  }

  static func withVisible<T>(at root: URL?, writing: Bool = false,
                             _ body: (URL, Policy) throws -> T) throws -> T {
    try withLock(root, exclusive: writing) { directory in
      let p = try verifiedPolicy(directory)
      guard !p.hidden else { throw Failure.denied }
      return try body(directory, p)
    }
  }

  /// Exactly the data loader consumed by both BoardProvider kinds and by
  /// FavoritesProvider. Testing the returned payload, not just file deletion,
  /// also covers previously rendered or stale files reappearing on disk.
  static func snapshot<Value: Decodable>(_ name: String, as type: Value.Type, at root: URL?) -> (value: Value?, hidden: Bool) {
    (try? withVisible(at: root) { directory, _ in
      guard snapshots.contains(name) else { throw Failure.denied }
      let bytes = try? Data(contentsOf: directory.appendingPathComponent(name))
      return (bytes.flatMap { try? JSONDecoder().decode(type, from: $0) }, false)
    }) ?? (nil, true)
  }

  /// If cleaning fails, the restrictive marker is already committed. Never
  /// reveal previous-profile snapshots when changing the principal or root.
  @discardableResult
  static func configure(_ next: Policy, at root: URL?) throws -> Bool {
    try withLock(root, exclusive: true) { directory in
      guard next.legacy != true else { throw Failure.denied }
      let previous = try? verifiedPolicy(directory)
      if (try? claim(directory)) != next.owner {
        // If interrupted here the old manifest no longer matches the claim.
        try JSONEncoder().encode(next.owner).write(to: directory.appendingPathComponent(claimName), options: .atomic)
      }
      return try replace(previous, with: next, at: directory)
    }
  }

  /// The host may call this only after a successful nil registry lookup.
  static func configureLegacy(libraryKey: String, at root: URL?) throws -> (owner: UUID, changed: Bool) {
    try withLock(root, exclusive: true) { directory in
      guard try claim(directory) == nil else { throw Failure.denied }
      let previous: Policy?
      do { previous = try policy(directory) }
      catch let error as CocoaError where error.code == .fileReadNoSuchFile { previous = nil }
      guard previous == nil || previous?.legacy == true else { throw Failure.denied }
      let id = previous?.owner ?? UUID()
      let next = Policy(owner: id, libraryKey: libraryKey, hidden: false, legacy: true)
      return (id, try replace(previous, with: next, at: directory))
    }
  }

  private static func replace(_ old: Policy?, with next: Policy, at directory: URL) throws -> Bool {
    if old == next && !next.hidden { return false }
    let marker = directory.appendingPathComponent(name)
    let restricted = Policy(owner: next.owner, libraryKey: next.libraryKey, hidden: true, legacy: next.legacy)
    try JSONEncoder().encode(restricted).write(to: marker, options: .atomic)
    for name in snapshots {
      let url = directory.appendingPathComponent(name)
      do { try FileManager.default.removeItem(at: url) }
      catch let e as CocoaError where e.code == .fileNoSuchFile { /* already absent */ }
    }
    if !next.hidden { try JSONEncoder().encode(next).write(to: marker, options: .atomic) }
    return old != next
  }
}
