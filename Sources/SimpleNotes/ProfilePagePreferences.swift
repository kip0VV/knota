import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import Darwin

/// Separate presentation metadata, not copies of documents or activity records.
enum ProfileAvatarMode: String, Codable, CaseIterable {
  case symbol, initials, photo
}

enum ProfileAvatarShape: String, Codable, CaseIterable {
  case circle, roundedSquare, square
}

enum ProfileOverviewPeriod: String, Codable, CaseIterable {
  case week, month, allTime
}

enum ProfilePageBlock: String, Codable, CaseIterable {
  case overview, completed, materials, calendar, continueWork
}

/// A library copy retains document and portable collection UUIDs. Include the
/// selected physical directory's identity so the copy cannot silently claim
/// the original's activity/curated entries. Same-volume rename/move is stable.
struct ProfileLibraryScope: Codable, Equatable, Hashable {
  let profileID: UUID
  let libraryID: UUID
  let device: Int64
  let inode: UInt64
  let birthSecond: Int64
  let birthNanosecond: Int64
}

enum ProfileMaterialKind: String, Codable, Hashable, CaseIterable {
  case note, board, map
}

struct ProfileMaterialReference: Codable, Equatable, Hashable, Identifiable {
  let libraryScope: ProfileLibraryScope
  let kind: ProfileMaterialKind
  let id: UUID
  /// Use this full value as the identifier in cross-library lists.
  var scopedID: Self { self }
}

struct ProfilePagePreferences: Codable, Equatable {
  var bio = ""
  var avatarMode: ProfileAvatarMode = .symbol
  var avatarShape: ProfileAvatarShape = .circle
  var avatarColor = "#8B77C8"
  var photoID: UUID? = nil
  var visibleBlocks: [ProfilePageBlock] = ProfilePageBlock.allCases
  var period: ProfileOverviewPeriod = .week
  var materials: [ProfileMaterialReference] = []

  static let maximumMaterials = 200
  static let maximumBioLength = 180

  mutating func normalize(profileID: UUID) throws {
    bio = bio.trimmingCharacters(in: .whitespacesAndNewlines)
    guard bio.count <= Self.maximumBioLength,
      !bio.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
      Set(visibleBlocks).count == visibleBlocks.count,
      materials.count <= Self.maximumMaterials, Set(materials).count == materials.count,
      materials.allSatisfy({ $0.libraryScope.profileID == profileID }),
      avatarMode != .photo || photoID != nil else { throw LocalProfileError.invalid }
    let bytes = avatarColor.utf8
    guard bytes.count == 7, bytes.first == 35, bytes.dropFirst().allSatisfy({
      (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0)
    }) else { throw LocalProfileError.invalid }
    avatarColor = avatarColor.uppercased()
  }

  /// Display only entries for the currently authorized physical library.
  func materials(in scope: ProfileLibraryScope) -> [ProfileMaterialReference] {
    materials.filter { $0.libraryScope == scope }
  }

  /// Append without changing the order or touching the note's own favorite or
  /// pinned flag. An already-selected material is a successful no-op.
  mutating func addMaterial(_ reference: ProfileMaterialReference) throws {
    guard !materials.contains(reference) else { return }
    guard materials.count < Self.maximumMaterials else { throw LocalProfileError.invalid }
    materials.append(reference)
  }

  mutating func removeMaterial(_ reference: ProfileMaterialReference) {
    materials.removeAll { $0 == reference }
  }

  /// Reorder the active scope while leaving other libraries' entries and order
  /// intact. A stale/mismatched reorder is rejected rather than dropping refs.
  mutating func reorderMaterials(in scope: ProfileLibraryScope, to order: [ProfileMaterialReference]) throws {
    let existing = materials(in: scope)
    guard existing.count == order.count, Set(existing) == Set(order) else { throw LocalProfileError.conflict }
    var iterator = order.makeIterator()
    materials = materials.map { ref in
      ref.libraryScope == scope ? (iterator.next() ?? ref) : ref
    }
  }

  static func initials(for displayName: String) -> String {
    let words = displayName.split(whereSeparator: \.isWhitespace)
    let chars = words.prefix(2).compactMap(\.first)
    return chars.isEmpty ? "?" : String(chars).uppercased()
  }
}

/// Nothing in an editing/preview draft writes to disk. A cancellation simply
/// discards it, including any in-memory normalized photo.
enum ProfilePhotoChange: Equatable {
  case keep, remove, replace(Data)
}

struct ProfilePageDraft {
  let id: UUID
  let baseRevision: Int
  var displayName: String
  var avatar: String
  var preferences: ProfilePagePreferences
  var photoChange: ProfilePhotoChange = .keep

  init(profile: LocalProfile) {
    id = profile.id; baseRevision = profile.revision
    displayName = profile.displayName; avatar = profile.avatar
    preferences = profile.page
  }
  var initials: String { ProfilePagePreferences.initials(for: displayName) }
}

extension LocalProfileStore {
  func pageLibraryScope(library: URL, profileID: UUID) throws -> ProfileLibraryScope {
    guard try load()?.id == profileID else { throw LocalProfileError.noProfile }
    guard case let .owned(binding) = try binding(at: library, profileID: profileID) else {
      throw LocalProfileError.foreignOwner
    }
    let root = library.standardizedFileURL.resolvingSymlinksInPath()
    var info = stat()
    guard lstat(root.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else {
      throw LocalProfileError.inaccessible
    }
    return ProfileLibraryScope(profileID: profileID, libraryID: binding.libraryID,
      device: Int64(info.st_dev), inode: UInt64(info.st_ino),
      birthSecond: Int64(info.st_birthtimespec.tv_sec), birthNanosecond: Int64(info.st_birthtimespec.tv_nsec))
  }
}

enum ProfileAvatarError: LocalizedError {
  case unsupported, tooLarge, invalidCrop
  var errorDescription: String? {
    switch self {
    case .unsupported: return "Не удалось прочитать изображение. Выберите фотографию или поддерживаемый графический файл."
    case .tooLarge: return "Изображение слишком большое. Попробуйте уменьшить файл."
    case .invalidCrop: return "Не удалось применить масштаб и кадрирование фотографии."
    }
  }
}

/// Local, bounded ImageIO transforms. No EXIF/location metadata from the
/// original is copied into the managed JPEG. Prepared images remain in memory.
enum ProfileAvatarPhoto {
  static let maximumInputBytes = 25 * 1024 * 1024
  static let maximumStoredBytes = 1024 * 1024
  static let outputSide = 512

  static func prepare(url: URL) throws -> Data {
    guard url.isFileURL else { throw ProfileAvatarError.unsupported }
    let fd = open(url.path, O_RDONLY | O_CLOEXEC | O_NONBLOCK)
    guard fd >= 0 else { throw LocalProfileStore.posix() }
    let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    defer { try? handle.close() }
    var info = stat()
    guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw ProfileAvatarError.unsupported }
    guard info.st_size <= maximumInputBytes else { throw ProfileAvatarError.tooLarge }
    let bytes = try handle.read(upToCount: maximumInputBytes + 1) ?? Data()
    guard bytes.count <= maximumInputBytes else { throw ProfileAvatarError.tooLarge }
    let oriented = try thumbnail(bytes, maximum: 2048)
    return try encodeJPEG(oriented)
  }

  /// Offset values [-1, 1] choose the crop center from the available travel.
  /// A positive X/Y moves toward the right/bottom of the oriented photograph.
  static func crop(_ prepared: Data, zoom: Double, offsetX: Double = 0, offsetY: Double = 0) throws -> Data {
    guard zoom.isFinite, (1...4).contains(zoom), offsetX.isFinite, (-1...1).contains(offsetX),
      offsetY.isFinite, (-1...1).contains(offsetY) else { throw ProfileAvatarError.invalidCrop }
    let image = try thumbnail(prepared, maximum: 2048)
    let side = max(1, Int((Double(min(image.width, image.height)) / zoom).rounded(.down)))
    let travelX = image.width - side, travelY = image.height - side
    let x = min(travelX, max(0, Int((Double(travelX) * (offsetX + 1) / 2).rounded())))
    let y = min(travelY, max(0, Int((Double(travelY) * (offsetY + 1) / 2).rounded())))
    guard let cropped = image.cropping(to: CGRect(x: x, y: y, width: side, height: side)),
      let context = CGContext(data: nil, width: outputSide, height: outputSide, bitsPerComponent: 8,
        bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { throw ProfileAvatarError.invalidCrop }
    context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: outputSide, height: outputSide))
    context.interpolationQuality = .high
    context.draw(cropped, in: CGRect(x: 0, y: 0, width: outputSide, height: outputSide))
    guard let result = context.makeImage() else { throw ProfileAvatarError.invalidCrop }
    let data = try encodeJPEG(result)
    guard data.count <= maximumStoredBytes else { throw ProfileAvatarError.tooLarge }
    return data
  }

  private static func thumbnail(_ data: Data, maximum: Int) throws -> CGImage {
    guard data.count <= maximumInputBytes else { throw ProfileAvatarError.tooLarge }
    guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
      let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
      let width = properties[kCGImagePropertyPixelWidth] as? NSNumber,
      let height = properties[kCGImagePropertyPixelHeight] as? NSNumber,
      width.doubleValue > 0, height.doubleValue > 0 else { throw ProfileAvatarError.unsupported }
    guard width.doubleValue <= 40_000, height.doubleValue <= 40_000,
      width.doubleValue * height.doubleValue <= 120_000_000 else { throw ProfileAvatarError.tooLarge }
    guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceThumbnailMaxPixelSize: maximum,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceShouldCacheImmediately: true
    ] as CFDictionary) else { throw ProfileAvatarError.unsupported }
    return image
  }

  static func validateManaged(_ data: Data) throws {
    guard data.count <= maximumStoredBytes,
      let src = CGImageSourceCreateWithData(data as CFData, nil),
      CGImageSourceGetType(src) as String? == UTType.jpeg.identifier,
      let properties = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
      (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue == outputSide,
      (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue == outputSide,
      CGImageSourceCreateImageAtIndex(src, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary) != nil
      else { throw ProfileAvatarError.unsupported }
  }

  private static func encodeJPEG(_ image: CGImage) throws -> Data {
    let bytes = NSMutableData()
    guard let destination = CGImageDestinationCreateWithData(bytes as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil)
      else { throw ProfileAvatarError.unsupported }
    CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.86] as CFDictionary)
    guard CGImageDestinationFinalize(destination) else { throw ProfileAvatarError.unsupported }
    return bytes as Data
  }
}
