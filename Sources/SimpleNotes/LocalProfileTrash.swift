import Foundation
import Darwin

struct LocalProfileTrashEntry {
  let id: UUID
  let documentID: UUID?
  let originalRelativePath: String
  let removedAt: Date
  /// nil when emptied, moved, inaccessible or replaced. Never guess by title.
  let availableURL: URL?
}

/// A device-local receipt, not a second recycle bin. Finder still owns the
/// actual deletion, restoration and emptying. Never enumerate ~/.Trash.
struct LocalProfileTrash {
  let store: LocalProfileStore

  private struct Identity: Codable, Equatable {
    let device: Int64, inode: UInt64, birthSecond: Int64, birthNanosecond: Int64
    init(_ url: URL, directory: Bool = false) throws {
      var info = stat()
      guard lstat(url.path, &info) == 0 else { throw LocalProfileStore.posix() }
      guard !directory || info.st_mode & S_IFMT == S_IFDIR else { throw LocalProfileError.inaccessible }
      device = Int64(info.st_dev); inode = UInt64(info.st_ino)
      birthSecond = Int64(info.st_birthtimespec.tv_sec); birthNanosecond = Int64(info.st_birthtimespec.tv_nsec)
    }
  }
  private struct Scope: Equatable, Codable {
    let profileID: UUID, libraryID: UUID, directory: Identity
    var fileName: String {
      "trash-\(profileID.uuidString)-\(libraryID.uuidString)-\(directory.device)-\(directory.inode)-\(directory.birthSecond)-\(directory.birthNanosecond).json"
    }
  }
  private struct Receipt: Codable {
    let id: UUID, documentID: UUID?, originalRelativePath: String, removedAt: Date, systemTrashPath: String, item: Identity
  }
  private struct Journal: Codable {
    var schemaVersion = 1
    let scope: Scope
    var entries: [Receipt]
  }
  private let maxBytes = 16 * 1024 * 1024
  private func location(_ library: URL, _ profileID: UUID) throws -> Scope {
    guard try store.load()?.id == profileID else { throw LocalProfileError.noProfile }
    guard case let .owned(binding) = try store.binding(at: library, profileID: profileID) else {
      throw LocalProfileError.foreignOwner
    }
    return try Scope(profileID: profileID, libraryID: binding.libraryID,
      directory: Identity(library.standardizedFileURL.resolvingSymlinksInPath(), directory: true))
  }
  private func journal(_ fd: Int32, _ scope: Scope) throws -> Journal {
    guard let bytes = try LocalProfileStore.read(fd, name: scope.fileName, maxBytes: maxBytes) else {
      return Journal(scope: scope, entries: [])
    }
    let journal = try JSONDecoder().decode(Journal.self, from: bytes)
    guard journal.schemaVersion == 1, journal.scope == scope else { throw LocalProfileError.invalid }
    return journal
  }

  /// 'result' must be the URL actually returned by a successful system trash
  /// operation, not a path fabricated from the document's old name.
  func recordMoved(original: URL, result: URL, library: URL, profileID: UUID, documentID: UUID? = nil) throws {
    let scope = try location(library, profileID)
    let root = library.standardizedFileURL.resolvingSymlinksInPath().pathComponents
    // Resolve only the source parent: the item itself no longer exists there.
    let old = original.deletingLastPathComponent().resolvingSymlinksInPath().appendingPathComponent(original.lastPathComponent).standardizedFileURL.pathComponents
    guard original.isFileURL, result.isFileURL, old.count > root.count, old.starts(with: root),
          !result.standardizedFileURL.resolvingSymlinksInPath().pathComponents.starts(with: root) else {
      throw LocalProfileError.inaccessible
    }
    let relative = old.dropFirst(root.count).joined(separator: "/")
    let actual = result.standardizedFileURL
    let item = try Identity(actual)
    try store.withDirectory(create: false) { fd in
      guard let fd else { throw LocalProfileError.noProfile }
      try LocalProfileStore.lock(fd, name: "trash.lock") {
        var current = try journal(fd, scope)
        if current.entries.contains(where: {
          $0.item == item && $0.originalRelativePath == relative && $0.systemTrashPath == actual.path
        }) { return }
        current.entries.append(Receipt(id: UUID(), documentID: documentID, originalRelativePath: relative,
          removedAt: Date(), systemTrashPath: actual.path, item: item))
        let data = try LocalProfileStore.encode(current)
        guard data.count <= maxBytes else { throw LocalProfileError.invalid }
        try LocalProfileStore.write(fd, name: scope.fileName, data: data, exclusive: false)
      }
    }
  }

  func entries(library: URL, profileID: UUID) throws -> [LocalProfileTrashEntry] {
    let scope = try location(library, profileID)
    return try store.withDirectory(create: false) { fd in
      guard let fd else { throw LocalProfileError.noProfile }
      return try journal(fd, scope).entries.reversed().map { entry in
        let actual = URL(fileURLWithPath: entry.systemTrashPath)
        let available = (try? Identity(actual)) == entry.item
        return LocalProfileTrashEntry(id: entry.id, documentID: entry.documentID,
          originalRelativePath: entry.originalRelativePath, removedAt: entry.removedAt, availableURL: available ? actual : nil)
      }
    }
  }
}
