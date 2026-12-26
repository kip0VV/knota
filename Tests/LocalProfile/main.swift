import Foundation
import Darwin

let fm = FileManager.default
let args = CommandLine.arguments
if args.count == 6, args[1] == "--child" {
  do {
    let store = LocalProfileStore(directory: URL(fileURLWithPath: args[2]))
    let p = try store.create(displayName: "Первый")
    switch args[3] {
    case "name": try store.update(id: p.id) { $0.displayName = args[4] }
    case "accent": try store.update(id: p.id) { $0.accent = args[4] }
    case "attach": try store.attach(library: URL(fileURLWithPath: args[4]), profileID: p.id, confirmed: true)
    default: exit(2)
    }
    exit(0)
  } catch { fputs("Child failed: \(error)\n", stderr); exit(1) }
}
struct Check: Error { let message: String }
var checks = 0
func ok(_ name: String, _ condition: @autoclosure () throws -> Bool) throws {
  guard try condition() else { throw Check(message: name) }
  checks += 1; print("PASS \(name)")
}
func fails(_ name: String, _ action: () throws -> Void) throws {
  do { try action() } catch { checks += 1; print("PASS \(name)"); return }
  throw Check(message: name)
}
func dir(_ parent: URL, _ name: String) throws -> URL {
  let u = parent.appendingPathComponent(name, isDirectory: true)
  try fm.createDirectory(at: u, withIntermediateDirectories: true); return u
}
func put(_ p: URL, _ string: String) throws { try Data(string.utf8).write(to: p) }
func child(_ dir: URL, _ cmd: String, _ value: String) throws -> Process {
  let p = Process(); p.executableURL = URL(fileURLWithPath: args[0])
  p.arguments = ["--child",dir.path,cmd,value,"synthetic"]; try p.run(); return p
}
func test() throws {
  let t = try dir(fm.temporaryDirectory, "knota-profile-test-" + UUID().uuidString)
  defer { try? fm.removeItem(at: t) }
  let store = LocalProfileStore(directory: t.appendingPathComponent("SyntheticApp/LocalProfile"))
  let lib = try dir(t,"Library")
  let folder = try dir(lib, "Курс")
  let meta = try dir(lib, ".simplenotes")
  let history = try dir(lib,".simplenotes-history/versions")
  let assets = try dir(lib, ".simplenotes-canvases/images")
  let noteID = UUID(), id = noteID.uuidString, folderRel = "Курс/А.md"
  let payloads = [folderRel: "# Пример\n\n<!-- simplenotes:id=\(id) -->\n",
    ".simplenotes/maps.json": "{\"map\":\"\(id)\"}", ".simplenotes/planning.json": "{\"task\":\"\(id)\"}",
    ".simplenotes/attachments.json": "{\"target\":\"\(id)\"}", ".simplenotes-history/versions/one.json": "{\"id\":\"\(id)\"}",
    ".simplenotes-canvases/images/test.png": "sample binary bytes\u{0}\u{1}"]
  _ = [history, assets]
  for (rel,value) in payloads { try put(lib.appendingPathComponent(rel),value) }
  let canvasAttribute = "io.github.kip0vv.SimpleNotes.canvas-id", boardID = UUID().uuidString
  let boardBytes = Data(boardID.utf8)
  guard boardBytes.withUnsafeBytes({ setxattr(lib.appendingPathComponent(folderRel).path,canvasAttribute,$0.baseAddress,$0.count,0,XATTR_NOFOLLOW) }) == 0 else { throw LocalProfileStore.posix() }
  try fm.createSymbolicLink(atPath: lib.appendingPathComponent("link").path, withDestinationPath: "Курс/А.md")
  func unchanged(_ root: URL) throws -> Bool {
    for (rel,value) in payloads {
      if try Data(contentsOf: root.appendingPathComponent(rel)) != Data(value.utf8) { return false }
    }
    var bytes = Data(count: 64)
    let count = bytes.withUnsafeMutableBytes { getxattr(root.appendingPathComponent(folderRel).path,canvasAttribute,$0.baseAddress,$0.count,0,XATTR_NOFOLLOW) }
    guard count == boardBytes.count, bytes.prefix(count) == boardBytes else { return false }
    return try fm.destinationOfSymbolicLink(atPath: root.appendingPathComponent("link").path) == "Курс/А.md"
  }
  try ok("lookup on first use performs no writes", try store.load() == nil && !fm.fileExists(atPath:store.directory.path))
  let p = try store.create(displayName:" Кирилл ")
  try ok("offline persistent UUID/name/avatar/version", try store.load() == p && p.displayName == "Кирилл" && p.schemaVersion == 1 && p.avatar == "person.crop.circle")
  try ok("first profile idempotent", try store.create(displayName:"Другое имя") == p)
  try fails("invalid accent rejects write") { try store.update(id:p.id) { $0.accent = "#ff" } }
  try fails("invalid name rejects write") { try store.update(id:p.id) { $0.displayName = " \n " } }
  let left = try child(store.directory,"name","Два окна"), right = try child(store.directory,"accent","#abcdef")
  left.waitUntilExit(); right.waitUntilExit()
  guard let updated = try store.load() else { throw Check(message:"load") }
  try ok("two processes preserve disjoint fields", left.terminationStatus == 0 && right.terminationStatus == 0 && updated.displayName == "Два окна" && updated.accent == "#ABCDEF" && updated.revision == 2)
  try fails("stale revision from open sheet rejected") { try store.update(id:p.id,expectedRevision:0) { $0.avatar = "pencil" } }
  try ok("binding lookup read-only", try store.binding(at:lib, profileID:p.id) == .unbound)
  try fails("decline does not create backup/owner") { try store.attach(library:lib,profileID:p.id,confirmed:false) }
  try ok("still unmodified", !fm.fileExists(atPath:store.backupDirectory.path) && (try unchanged(lib)))
  let suite = "knota.profile.qa." + UUID().uuidString
  let defaults = UserDefaults(suiteName:suite)!
  defer { defaults.removePersistentDomain(forName:suite) }
  let rootPath = lib.resolvingSymlinksInPath().path
  defaults.set(rootPath,forKey:"notesDirectory"); defaults.set("synthetic",forKey:"draftTitle")
  defaults.set([rootPath:Data("correct".utf8),"/not/this/library":Data("wrong".utf8)],forKey:"dateBoards")
  let settings = try LocalProfileStore.legacySettings(defaults:defaults,library:lib,libraryKeys:["draftTitle"])
  try ok("only current legacy state captured", settings["dateBoards"] as? Data == Data("correct".utf8) && (settings["activeLibraryState"] as? [String:String])?["draftTitle"] == "synthetic")
  try fails("legacy migration failure leaves no owner") {
    try store.attach(library:lib,profileID:p.id,confirmed:true,legacySettings:settings) { throw Check(message:"synthetic error") }
  }
  let backups = try fm.contentsOfDirectory(at:store.backupDirectory,includingPropertiesForKeys:nil)
  try ok("complete backup exists before mutation", backups.count == 1 && (try unchanged(backups[0].appendingPathComponent("Library"))) && (try store.binding(at:lib,profileID:p.id)) == .unbound)
  let binding = try store.attach(library:lib,profileID:p.id,confirmed:true,legacySettings:settings)
  try ok("all source UUIDs and bytes preserved", try unchanged(lib) && binding.profileID == p.id)
  try ok("retry reuses verified original backup", try fm.contentsOfDirectory(at:store.backupDirectory,includingPropertiesForKeys:nil).count == 1)
  try ok("reopen idempotent", try store.attach(library:lib,profileID:p.id,confirmed:false) == binding)
  let foreign = LocalProfileStore(directory: t.appendingPathComponent("Foreign",isDirectory:true))
  try ok("fresh Mac sees existing owner before creating any profile", try foreign.load() == nil && (try foreign.existingOwner(at:lib)) == binding && !fm.fileExists(atPath:foreign.directory.path))
  let fp = try foreign.create(displayName:"Другой")
  try ok("foreign ownership visible explicitly", try foreign.binding(at:lib,profileID:fp.id) == .foreign(binding))
  try fails("foreign claim denied even with confirmation") { try foreign.attach(library:lib,profileID:fp.id,confirmed:true) }
  let copy = t.appendingPathComponent("Copy",isDirectory:true); try fm.copyItem(at:lib,to:copy)
  try ok("copy retains portable IDs", try store.binding(at:copy,profileID:p.id) == .owned(binding) && (try unchanged(copy)))
  try put(copy.appendingPathComponent(folderRel),"изменена только копия")
  try ok("copy write not routed to original",try unchanged(lib))
  let fake = try dir(t,"SyntheticTrash")
  let trash = LocalProfileTrash(store:store), document = folder.appendingPathComponent("А.md"), trashed = fake.appendingPathComponent("moved.md")
  try fm.moveItem(at:document,to:trashed)
  try trash.recordMoved(original:document,result:trashed,library:lib,profileID:p.id,documentID:noteID)
  try trash.recordMoved(original:document,result:trashed,library:lib,profileID:p.id,documentID:noteID)
  let receipts = try trash.entries(library:lib,profileID:p.id)
  try ok("trash receipt truthful, scoped and idempotent", receipts.count == 1 && receipts[0].documentID == noteID && receipts[0].originalRelativePath == folderRel && receipts[0].availableURL?.path == trashed.path)
  try ok("copy has independent trash",try trash.entries(library:copy,profileID:p.id).isEmpty)
  let moved = t.appendingPathComponent("Moved"); try fm.moveItem(at:lib,to:moved)
  try ok("move maintains owner and same-volume trash",try store.binding(at:moved,profileID:p.id) == .owned(binding) && (try trash.entries(library:moved,profileID:p.id)).count == 1)
  try fm.moveItem(at:trashed,to:fake.appendingPathComponent("moved-away")); try put(trashed,"unrelated")
  try ok("trash path reuse never opens wrong file",try trash.entries(library:moved,profileID:p.id).first?.availableURL == nil)
  try fm.removeItem(at:trashed)
  try ok("empty system trash is not recreated",try trash.entries(library:moved,profileID:p.id).first?.availableURL == nil && !fm.fileExists(atPath:trashed.path))
  let owner = copy.appendingPathComponent(".simplenotes/profile-owner.json"); try put(owner,"broken")
  try fails("corrupt owner never overwritten") { try store.attach(library:copy,profileID:p.id,confirmed:true) }
  try ok("malformed original preserved",try Data(contentsOf:owner) == Data("broken".utf8))
  let blocked = try dir(t,"Unsafe")
  try fm.createSymbolicLink(at:blocked.appendingPathComponent(".simplenotes"),withDestinationURL:meta)
  try fails("symlink hidden folder rejected") { try store.attach(library:blocked,profileID:p.id,confirmed:true) }
  let lock = try dir(t,"WriteFailure"); try put(lock.appendingPathComponent("notes.md"),"original")
  let badStore = LocalProfileStore(directory:try dir(t,"BadStore"))
  let bp = try badStore.create(displayName:"Test")
  try put(badStore.backupDirectory, "not a directory")
  try fails("backup write error prevents claim") { try badStore.attach(library:lock,profileID:bp.id,confirmed:true) }
  try ok("write failure leaves source untouched",try badStore.binding(at:lock,profileID:bp.id) == .unbound && (try Data(contentsOf:lock.appendingPathComponent("notes.md"))) == Data("original".utf8))
  let race = try dir(t,"Race")
  let a = try child(store.directory,"attach",race.path), b = try child(store.directory,"attach",race.path)
  a.waitUntilExit(); b.waitUntilExit()
  try ok("two concurrent migrators single owner",a.terminationStatus == 0 && b.terminationStatus == 0 && (try store.binding(at:race,profileID:p.id)) != .unbound)
  let restored = t.appendingPathComponent("Restored without overwriting", isDirectory: true)
  try fm.copyItem(at: backups[0].appendingPathComponent("Library"), to: restored)
  try ok("rollback into fresh folder restores pre-migration snapshot", try store.binding(at:restored,profileID:p.id) == .unbound && (try unchanged(restored)))
  try ok("restore does not overwrite changed copy",try Data(contentsOf:copy.appendingPathComponent(folderRel)) == Data("изменена только копия".utf8))
  let profileURL = store.directory.appendingPathComponent("profile.json"); try put(profileURL,"corrupt")
  try fails("corrupt profile does not silently reset") { try store.create(displayName:"Reset") }
  try ok("corrupt profile bytes unchanged",try Data(contentsOf:profileURL) == Data("corrupt".utf8))
}
do { try test(); print("LOCAL PROFILE PASS \(checks)") }
catch { fputs("FAIL \(error)\n",stderr); exit(1) }
