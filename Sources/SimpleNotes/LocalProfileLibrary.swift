import Foundation
import CryptoKit
import Darwin

extension LocalProfileStore {
  private static let ownerName = "profile-owner.json"

  static func legacySettings(defaults: UserDefaults, library: URL, libraryKeys: [String]) throws -> [String: Any] {
    let path = library.standardizedFileURL.resolvingSymlinksInPath().path
    var captured: [String: Any] = [:]
    for key in ["dateBoards", "simpleNotesDayPlans", "simpleNotesLocalDayPlanCarry", "libraryStates"] {
      guard let object = defaults.object(forKey: key) else { continue }
      guard let perRoot = object as? [String: Any] else { throw LocalProfileError.invalid }
      if let value = perRoot[path] { captured[key] = value }
    }
    if let selected = defaults.string(forKey: "notesDirectory"),
       URL(fileURLWithPath: selected).standardizedFileURL.resolvingSymlinksInPath().path == path {
      var live: [String: Any] = [:]
      for key in libraryKeys { live[key] = defaults.object(forKey: key) }
      if !live.isEmpty { captured["activeLibraryState"] = live }
    }
    return captured
  }

  /// Looking at an unclaimed library must not create even a lock file there.
  func existingOwner(at library: URL) throws -> LocalProfileLibraryBinding? {
    try withMetadata(library, create: false) { meta in
      guard let meta, let raw = try Self.read(meta, name: Self.ownerName) else { return nil }
      let binding = try JSONDecoder().decode(LocalProfileLibraryBinding.self, from: raw)
      guard binding.schemaVersion == 1 else { throw LocalProfileError.invalid }
      return binding
    }
  }

  func binding(at library: URL, profileID: UUID) throws -> LocalProfileBindingState {
    guard let binding = try existingOwner(at: library) else { return .unbound }
    return binding.profileID == profileID ? .owned(binding) : .foreign(binding)
  }

  /// Call only after a visible explanation and explicit consent. The optional
  /// preparation promotes the app's *existing* legacy planner via its existing
  /// writer, after backup. No documents get moved or rewritten by this store.
  @discardableResult func attach(library: URL, profileID: UUID, confirmed: Bool,
    legacySettings: [String: Any] = [:], preparePortableData: () throws -> Void = {}) throws -> LocalProfileLibraryBinding {
    guard try load()?.id == profileID else { throw LocalProfileError.noProfile }
    let root = library.standardizedFileURL.resolvingSymlinksInPath()
    switch try binding(at: root, profileID: profileID) {
    case let .owned(binding): return binding
    case .foreign: throw LocalProfileError.foreignOwner
    case .unbound: guard confirmed else { throw LocalProfileError.confirmationRequired }
    }
    guard !Self.contains(directory, root), !Self.contains(root, directory), root.path != "/" else {
      throw LocalProfileError.inaccessible
    }
    return try withDirectory(create: false) { profileDir in
      guard let profileDir else { throw LocalProfileError.noProfile }
      return try Self.lock(profileDir, name: "attach.lock") {
        switch try binding(at: root, profileID: profileID) {
        case let .owned(binding): return binding
        case .foreign: throw LocalProfileError.foreignOwner
        case .unbound: break
        }
        let rootFD = open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard rootFD >= 0 else { throw Self.posix() }
        defer { close(rootFD) }
        // Different local stores/processes must not simultaneously prepare an
        // unclaimed library. A lock on the directory inode creates no files.
        while flock(rootFD, LOCK_EX) != 0 { if errno != EINTR { throw Self.posix() } }
        defer { _ = flock(rootFD, LOCK_UN) }
        switch try binding(at: root, profileID: profileID) {
        case let .owned(binding): return binding
        case .foreign: throw LocalProfileError.foreignOwner
        case .unbound: break
        }
        var original = stat()
        guard fstat(rootFD, &original) == 0 else { throw Self.posix() }
        let assertSameRoot = {
          var current = stat()
          guard lstat(root.path, &current) == 0, current.st_dev == original.st_dev,
            current.st_ino == original.st_ino else { throw LocalProfileError.conflict }
        }
        // Full copy happens before the first write to the source directory.
        let binding = try verifiedBackup(root: root, owner: profileID, original: original, legacySettings: legacySettings)
        try assertSameRoot()
        try preparePortableData()
        try assertSameRoot()
        return try withMetadata(root, create: true) { meta in
          guard let meta else { throw LocalProfileError.inaccessible }
          try assertSameRoot()
          do { try Self.write(meta, name: Self.ownerName, data: Self.encode(binding), exclusive: true) }
          catch let error as NSError where error.domain == NSPOSIXErrorDomain && error.code == Int(EEXIST) {
            switch try self.binding(at: root, profileID: profileID) {
            case let .owned(existing): return existing
            case .foreign: throw LocalProfileError.foreignOwner
            case .unbound: throw LocalProfileError.conflict
            }
          }
          return binding
        }
      }
    }
  }

  private func withMetadata<T>(_ library: URL, create: Bool, operation: (Int32?) throws -> T) throws -> T {
    guard library.isFileURL else { throw LocalProfileError.inaccessible }
    let root = library.standardizedFileURL.resolvingSymlinksInPath()
    let fd = open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    guard fd >= 0 else { throw Self.posix() }
    defer { close(fd) }
    if create, mkdirat(fd, ".simplenotes", 0o700) != 0, errno != EEXIST { throw Self.posix() }
    let meta = openat(fd, ".simplenotes", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    if meta < 0 {
      if !create && errno == ENOENT { return try operation(nil) }
      throw Self.posix()
    }
    defer { close(meta) }
    return try operation(meta)
  }

  private static func contains(_ parent: URL, _ item: URL) -> Bool {
    let p = parent.standardizedFileURL.resolvingSymlinksInPath().pathComponents
    return item.standardizedFileURL.resolvingSymlinksInPath().pathComponents.starts(with: p)
  }

  private struct BackupEntry: Codable, Equatable {
    let path: String, kind: String, digest: String
    var canvasAttribute: String? = nil
  }
  // Existing FreeCanvasStore uses this xattr to resolve older drawings. Do
  // not synthesize or change it: verify its exact bytes traveled in the copy.
  private static func canvasAttribute(_ fd: Int32) throws -> String? {
    let name = "io.github.kip0vv.SimpleNotes.canvas-id"
    let count = fgetxattr(fd, name, nil, 0, 0, 0)
    if count < 0 {
      if errno == ENOATTR || errno == ENOTSUP { return nil }
      throw posix()
    }
    guard count <= 64 * 1024 else { throw LocalProfileError.invalid }
    if count == 0 { return "" }
    var data = Data(count: count)
    let actual = data.withUnsafeMutableBytes { fgetxattr(fd, name, $0.baseAddress, count, 0, 0) }
    guard actual == count else { throw LocalProfileError.conflict }
    return data.base64EncodedString()
  }
  private struct BackupReceipt: Codable {
    let binding: LocalProfileLibraryBinding
    let snapshotKey: String
  }

  var backupDirectory: URL { directory.appendingPathComponent("Migration Backups", isDirectory: true) }

  private func verifiedBackup(root: URL, owner: UUID, original: stat, legacySettings: [String: Any]) throws -> LocalProfileLibraryBinding {
    let fm = FileManager.default
    let before = try Self.contents(of: root)
    let manifest = try Self.encode(before)
    let settings = try PropertyListSerialization.data(fromPropertyList: legacySettings, format: .xml, options: 0)
    var hash = SHA256()
    hash.update(data: Data("\(owner.uuidString):\(original.st_dev):\(original.st_ino):".utf8))
    hash.update(data: manifest); hash.update(data: settings)
    let key = hash.finalize().map { String(format: "%02x", $0) }.joined()
    let backup = backupDirectory.appendingPathComponent(key, isDirectory: true)
    if mkdir(backupDirectory.path, 0o700) != 0, errno != EEXIST { throw Self.posix() }
    let isPlainDirectory: (URL) throws -> Bool = { url in
      let info = try fm.attributesOfItem(atPath: url.path)
      return info[.type] as? FileAttributeType == .typeDirectory
    }
    guard try isPlainDirectory(backupDirectory) else { throw LocalProfileError.inaccessible }
    let checkBackup: (URL) throws -> LocalProfileLibraryBinding = { folder in
      guard try isPlainDirectory(folder),
        try Self.contents(of: folder.appendingPathComponent("Library")) == before,
        try Data(contentsOf: folder.appendingPathComponent("legacy-settings.plist")) == settings,
        try Data(contentsOf: folder.appendingPathComponent("manifest.json")) == manifest else {
        throw LocalProfileError.backupFailed
      }
      let receipt = try JSONDecoder().decode(BackupReceipt.self, from: Data(contentsOf: folder.appendingPathComponent("receipt.json")))
      guard receipt.binding.profileID == owner, receipt.binding.schemaVersion == 1, receipt.snapshotKey == key else {
        throw LocalProfileError.backupFailed
      }
      return receipt.binding
    }
    if fm.fileExists(atPath: backup.path) {
      let binding = try checkBackup(backup)
      guard try Self.contents(of: root) == before else { throw LocalProfileError.conflict }
      return binding
    }
    let stage = backupDirectory.appendingPathComponent(".staging-" + UUID().uuidString, isDirectory: true)
    try fm.createDirectory(at: stage, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? fm.removeItem(at: stage) }
    try fm.copyItem(at: root, to: stage.appendingPathComponent("Library", isDirectory: true))
    try settings.write(to: stage.appendingPathComponent("legacy-settings.plist"), options: .withoutOverwriting)
    try manifest.write(to: stage.appendingPathComponent("manifest.json"), options: .withoutOverwriting)
    let receipt = BackupReceipt(binding: LocalProfileLibraryBinding(schemaVersion: 1, profileID: owner,
      libraryID: UUID(), migrationID: UUID()), snapshotKey: key)
    try Self.encode(receipt).write(to: stage.appendingPathComponent("receipt.json"), options: .withoutOverwriting)
    let binding = try checkBackup(stage)
    guard try Self.contents(of: root) == before else { throw LocalProfileError.conflict }
    guard renamex_np(stage.path, backup.path, UInt32(RENAME_EXCL)) == 0 else { throw Self.posix() }
    return binding
  }

  /// No following symlinks or special files, no unbounded in-memory read of a
  /// document/attachment. Relative names, empty directories, link targets and
  /// byte digests let us verify that the copy really matches the selected tree.
  private static func contents(of root: URL) throws -> [BackupEntry] {
    var result: [BackupEntry] = []
    let fm = FileManager.default
    let attrs = try fm.attributesOfItem(atPath: root.path)
    guard attrs[.type] as? FileAttributeType == .typeDirectory else { throw LocalProfileError.inaccessible }
    func walk(_ directory: URL, _ prefix: String) throws {
      for name in try fm.contentsOfDirectory(atPath: directory.path).sorted() {
        let path = prefix + name
        let child = directory.appendingPathComponent(name)
        let attrs = try fm.attributesOfItem(atPath: child.path)
        switch attrs[.type] as? FileAttributeType {
        case .typeDirectory:
          result.append(.init(path: path, kind: "directory", digest: ""))
          try walk(child, path + "/")
        case .typeSymbolicLink:
          let target = try fm.destinationOfSymbolicLink(atPath: child.path)
          result.append(.init(path: path, kind: "symlink", digest: target))
        case .typeRegular:
          let fd = open(child.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
          guard fd >= 0 else { throw posix() }
          let stream = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
          var info = stat()
          guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
            try? stream.close(); throw LocalProfileError.conflict
          }
          let boardMetadata = try canvasAttribute(fd)
          var hash = SHA256()
          do {
            while let chunk = try stream.read(upToCount: 256 * 1024), !chunk.isEmpty { hash.update(data: chunk) }
            try stream.close()
          } catch { try? stream.close(); throw error }
          let digest = hash.finalize().map { String(format: "%02x", $0) }.joined()
          result.append(.init(path: path, kind: "file", digest: digest, canvasAttribute: boardMetadata))
        default: throw LocalProfileError.inaccessible
        }
      }
    }
    try walk(root, "")
    return result
  }
}
