import Foundation
import Darwin

/// A device-local identity, not an account, credential or authorization proof.
struct LocalProfile: Codable, Equatable {
  let schemaVersion: Int
  let id: UUID
  fileprivate(set) var revision: Int
  var displayName: String
  var avatar: String
  var accent: String
  var lockEnabled: Bool
  var autoLockMinutes: Int

  static let avatars = ["person.crop.circle", "book.closed.fill", "leaf.fill", "moon.stars.fill",
                        "sparkles", "mountain.2.fill", "pawprint.fill", "pencil"]
  fileprivate mutating func normalize() throws {
    displayName = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
    guard schemaVersion == 1, revision >= 0, !displayName.isEmpty, displayName.count <= 64,
          !displayName.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
          Self.avatars.contains(avatar), (0...1440).contains(autoLockMinutes) else {
      throw LocalProfileError.invalid
    }
    if accent.hasPrefix("#") {
      let digits = accent.dropFirst().utf8
      guard digits.count == 6, digits.allSatisfy({ (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }) else {
        throw LocalProfileError.invalid
      }
      accent = accent.uppercased()
    } else if !["default", "system", "violet", "blue", "teal", "orange", "pink"].contains(accent) {
      throw LocalProfileError.invalid
    }
  }
}

struct LocalProfileLibraryBinding: Codable, Equatable {
  let schemaVersion: Int
  let profileID: UUID
  /// A portable collection/lineage ID. A Finder copy keeps this ID; it is never
  /// used to route a write. The user's explicitly selected root is the handle.
  let libraryID: UUID
  let migrationID: UUID
}

enum LocalProfileBindingState: Equatable {
  case unbound, owned(LocalProfileLibraryBinding), foreign(LocalProfileLibraryBinding)
}

enum LocalProfileError: LocalizedError {
  case invalid, inaccessible, conflict, confirmationRequired, foreignOwner, noProfile, backupFailed
  var errorDescription: String? {
    switch self {
    case .invalid: return "Профиль или его данные имеют неверный формат либо неподдерживаемую версию. Исходные данные не заменены."
    case .inaccessible: return "Не удалось безопасно открыть папку или файл. Проверьте доступ и выбранное расположение."
    case .conflict: return "Данные изменились во время операции. Обновите окно и повторите."
    case .confirmationRequired: return "Для подключения библиотеки требуется ваше подтверждение."
    case .foreignOwner: return "Библиотека уже принадлежит другому локальному профилю. Привязка не изменена."
    case .noProfile: return "Текущий локальный профиль недоступен."
    case .backupFailed: return "Не удалось проверить резервную копию. Библиотека не подключена."
    }
  }
}

extension Notification.Name {
  static let knotaLocalProfileDidChange = Notification.Name("knota.localProfile.didChange")
}

struct LocalProfileStore {
  let directory: URL
  init(directory: URL) { self.directory = directory.standardizedFileURL }
  static func applicationStore() throws -> Self {
    guard let bundle = Bundle.main.bundleIdentifier, !bundle.isEmpty,
      bundle.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 46 }),
      bundle != ".", bundle != ".." else { throw LocalProfileError.inaccessible }
    let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
      appropriateFor: nil, create: false)
    return Self(directory: support.appendingPathComponent(bundle, isDirectory: true)
      .appendingPathComponent("LocalProfile", isDirectory: true))
  }

  /// Read-only, including first use. Missing and malformed are not equivalents.
  func load() throws -> LocalProfile? {
    try withDirectory(create: false) { fd in
      guard let fd, let data = try Self.read(fd, name: "profile.json") else { return nil }
      return try decode(data)
    }
  }

  private func decode(_ data: Data) throws -> LocalProfile {
    var p = try JSONDecoder().decode(LocalProfile.self, from: data)
    try p.normalize()
    return p
  }

  @discardableResult func create(displayName: String, avatar: String = "person.crop.circle") throws -> LocalProfile {
    try mutate { current in
      if let current { return current }
      var p = LocalProfile(schemaVersion: 1, id: UUID(), revision: 0, displayName: displayName,
        avatar: avatar, accent: "default", lockEnabled: false, autoLockMinutes: 0)
      try p.normalize()
      return p
    }
  }

  /// Set just the edited fields under the cross-process lock. Sheets that expose
  /// an older snapshot can supply its revision to reject a stale save entirely.
  @discardableResult func update(id: UUID, expectedRevision: Int? = nil,
    _ change: (inout LocalProfile) throws -> Void) throws -> LocalProfile {
    try mutate { current in
      guard var next = current, next.id == id else { throw LocalProfileError.noProfile }
      if let expectedRevision, next.revision != expectedRevision { throw LocalProfileError.conflict }
      let revision = next.revision
      try change(&next)
      guard next.id == id, revision == next.revision else { throw LocalProfileError.invalid }
      try next.normalize()
      guard next != current else { return next }
      guard next.revision < Int.max else { throw LocalProfileError.invalid }
      next.revision += 1
      return next
    }
  }

  private func mutate(_ operation: (LocalProfile?) throws -> LocalProfile) throws -> LocalProfile {
    let (result, changed) = try withDirectory(create: true) { fd -> (LocalProfile, Bool) in
      guard let fd else { throw LocalProfileError.inaccessible }
      return try Self.lock(fd, name: "profile.lock") {
        let bytes = try Self.read(fd, name: "profile.json")
        let current = try bytes.map(decode)
        let result = try operation(current)
        if result == current { return (result, false) }
        let data = try Self.encode(result)
        guard try Self.read(fd, name: "profile.json") == bytes else { throw LocalProfileError.conflict }
        try Self.write(fd, name: "profile.json", data: data, exclusive: bytes == nil)
        return (result, true)
      }
    }
    if changed { NotificationCenter.default.post(name: .knotaLocalProfileDidChange, object: result.id) }
    return result
  }

  static func encode<T: Encodable>(_ value: T) throws -> Data {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    return try encoder.encode(value)
  }

  func withDirectory<T>(create: Bool, _ block: (Int32?) throws -> T) throws -> T {
    guard directory.isFileURL, directory.path != "/" else { throw LocalProfileError.inaccessible }
    if create {
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
        attributes: [.posixPermissions: 0o700])
    }
    let fd = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    if fd < 0 {
      if !create && errno == ENOENT { return try block(nil) }
      throw Self.posix()
    }
    defer { close(fd) }
    return try block(fd)
  }

  static func posix(_ code: Int32 = errno) -> NSError { NSError(domain: NSPOSIXErrorDomain, code: Int(code)) }

  static func lock<T>(_ dir: Int32, name: String, operation: () throws -> T) throws -> T {
    let fd = openat(dir, name, O_RDWR | O_CREAT | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC, 0o600)
    guard fd >= 0 else { throw posix() }
    defer { close(fd) }
    var info = stat()
    guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw LocalProfileError.inaccessible }
    while flock(fd, LOCK_EX) != 0 { if errno != EINTR { throw posix() } }
    defer { _ = flock(fd, LOCK_UN) }
    return try operation()
  }

  static func read(_ dir: Int32, name: String, maxBytes: Int = 64 * 1024) throws -> Data? {
    let fd = openat(dir, name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
    if fd < 0 {
      if errno == ENOENT { return nil }
      throw posix()
    }
    let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    defer { try? handle.close() }
    var info = stat()
    guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size <= maxBytes else {
      throw LocalProfileError.invalid
    }
    let bytes = try handle.read(upToCount: maxBytes + 1) ?? Data()
    guard bytes.count <= maxBytes else { throw LocalProfileError.invalid }
    return bytes
  }

  // The staged file is private from the first byte; both temp and final are
  // relative to the same pinned directory, and ownership claims never replace.
  static func write(_ dir: Int32, name: String, data: Data, exclusive: Bool) throws {
    let temp = ".profile-" + UUID().uuidString
    let fd = openat(dir, temp, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0o600)
    guard fd >= 0 else { throw posix() }
    defer { _ = unlinkat(dir, temp, 0) }
    let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    defer { try? handle.close() }
    try handle.write(contentsOf: data); try handle.synchronize()
    let status = exclusive
      ? renameatx_np(dir, temp, dir, name, UInt32(RENAME_EXCL))
      : renameat(dir, temp, dir, name)
    guard status == 0 else { throw posix() }
  }
}
