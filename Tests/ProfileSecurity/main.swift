import Foundation

private final class FakeAuth: ProfileSecurityAuthenticating {
  var failure: Error?
  var checked: [UUID] = []
  func authorize(profileID: UUID, enrolling: Bool) async throws {
    checked.append(profileID)
    if let failure { throw failure }
  }
}

@main
struct ProfileSecurityTests {
  @MainActor static func main() async throws {
    var count = 0
    func expect(_ value: Bool, _ why: String) {
      precondition(value, why)
      print("PASS: " + why)
      count += 1
    }
    let id = UUID(), otherID = UUID(), fake = FakeAuth()
    let security = ProfileSecurityController(profileID: id, enabled: true, autoLockMinutes: 5, auth: fake)
    var events = [String](), flushError = false, autoFailures = 0
    security.setWidgetPrivacy = { events.append("widgets:\($0)") }
    security.stateChanged = { events.append(security.isLocked ? "cover" : "show") }
    security.persistOptions = { enabled, mins in events.append("save:\(enabled):\(mins)") }
    security.prepareToLock = {
      events.append("flush")
      if flushError { throw CocoaError(.fileWriteNoPermission) }
    }
    security.onAutomaticLockFailure = { _ in autoFailures += 1 }
    try security.activate()
    expect(security.isLocked && events == ["widgets:true"] && fake.checked.isEmpty, "cold entry locked without reading Keychain or requesting UI")
    fake.failure = ProfileSecurityFailure.cancelled
    do { try await security.unlock(); fatalError("cancel accepted") } catch ProfileSecurityFailure.cancelled {}
    expect(security.isLocked && events == ["widgets:true"], "cancel does not reveal contents")
    fake.failure = ProfileSecurityFailure.credentialUnavailable
    do { try await security.unlock(); fatalError("missing item accepted") } catch ProfileSecurityFailure.credentialUnavailable {}
    expect(security.isLocked, "unavailable Keychain credential does not reveal contents")
    fake.failure = nil
    try await security.unlock()
    expect(!security.isLocked && fake.checked.allSatisfy { $0 == id }, "successful system adapter unlocks this profile only")
    flushError = true
    do { try security.lock(); fatalError("dirty failure ignored") } catch {}
    expect(!security.isLocked && events.last == "flush", "write failure retains dirty editor, without publishing an empty screen")
    let t = Date()
    security.userDidInteract(at: t)
    security.checkInactivity(at: t.addingTimeInterval(299))
    expect(!security.isLocked, "no early auto-lock")
    security.checkInactivity(at: t.addingTimeInterval(301))
    expect(!security.isLocked && autoFailures == 1, "failed automatic save reported, dirty contents retained")
    security.userDidInteract(at: t.addingTimeInterval(302))
    security.checkInactivity(at: t.addingTimeInterval(302))
    expect(!security.isLocked && autoFailures == 1, "overdue lock retries without losing deadline or spamming failure")
    flushError = false
    security.checkInactivity(at: t.addingTimeInterval(303))
    expect(security.isLocked && events.suffix(2) == ["flush", "cover"], "auto-lock covers immediately after save/modal release, not after another five minutes")
    try await security.unlock()
    try security.setAutoLockMinutes(0)
    security.userDidInteract(at: t)
    security.checkInactivity(at: t.addingTimeInterval(90000))
    expect(!security.isLocked, "manual-only policy never auto-locks")
    try security.lock()
    expect(security.isLocked, "explicit lock works independently of idle policy")
    fake.failure = ProfileSecurityFailure.cancelled
    do { try await security.setEnabled(false); fatalError("cancel disabled") } catch ProfileSecurityFailure.cancelled {}
    expect(security.isEnabled && security.isLocked, "disabling protection requires successful authentication")
    fake.failure = nil
    try await security.setEnabled(false)
    expect(!security.isEnabled && !security.isLocked && events.suffix(2) == ["widgets:false", "show"], "authenticated disable releases widget gate before refreshing content")
    try await security.setEnabled(true)
    expect(events.suffix(3) == ["widgets:true", "save:true:0", "show"], "opt-in scrubs widget data before storing policy")
    security.deactivate()
    do { try await security.unlock(); fatalError("inactive profile unlocked") } catch ProfileSecurityFailure.inactive {}
    expect(security.isLocked, "inactive owner cannot unlock")
    // These are plain files in a synthetic temp directory, never entitlement
    // resolution to the user's real App Group or any real Keychain access.
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("knota-privacy-tests-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: root) }
    let key = String(repeating: "a", count: 64)
    let visible = ProfileSecurityWidgetGate.Policy(owner: id, libraryKey: key, hidden: false)
    let hidden = ProfileSecurityWidgetGate.Policy(owner: id, libraryKey: key, hidden: true)
    expect(ProfileSecurityWidgetGate.isHidden(at: root), "missing gate hides legacy snapshots")
    let stale = root.appendingPathComponent("favorites.json")
    try Data("OLD_TITLE".utf8).write(to: stale)
    let legacy = try ProfileSecurityWidgetGate.configureLegacy(libraryKey: key, at: root)
    expect(legacy.changed && !FileManager.default.fileExists(atPath: stale.path), "explicit legacy activation clears unknown old snapshots")
    let again = try ProfileSecurityWidgetGate.configureLegacy(libraryKey: key, at: root)
    expect(again.owner == legacy.owner && !again.changed, "legacy identity survives reopening without an account or profile")
    let moved = try ProfileSecurityWidgetGate.configureLegacy(libraryKey: String(repeating: "b", count: 64), at: root)
    expect(moved.owner == legacy.owner && moved.changed, "legacy library switch preserves principal and changes scope")
    try ProfileSecurityWidgetGate.configure(visible, at: root)
    let task = WidgetDayTask(id: UUID(), day: "2026-12-26", text: "PRIVATE_FIXTURE", time: "09:00", completed: false, priority: nil, fontSize: nil)
    let snapshot = DayPlanSnapshot(libraryKey: key, tasks: [task], profileID: id)
    for name in ProfileSecurityWidgetGate.snapshots {
      try JSONEncoder().encode(snapshot).write(to: root.appendingPathComponent(name))
    }
    try DayPlanWidgetFiles.setCompletion(libraryKey: key, id: task.id, completed: true, root: root, profileID: id.uuidString)
    expect(DayPlanWidgetFiles.read(DayPlanCompletion.self, from: DayPlanWidgetFiles.completionFile(key, task.id, root: root))?.completed == true, "valid same-owner closed-host completion works")
    do { try DayPlanWidgetFiles.setCompletion(libraryKey: key, id: task.id, completed: false, root: root, profileID: otherID.uuidString); fatalError("wrong owner") }
    catch DayPlanWidgetFailure.libraryChanged {}
    expect(try !DayPlanWidgetFiles.setNavigation(libraryKey: key, tomorrow: true, root: root, profileID: otherID.uuidString), "old profile intent cannot change another owner's navigation")
    try ProfileSecurityWidgetGate.configure(hidden, at: root)
    expect(ProfileSecurityWidgetGate.snapshots.allSatisfy { !FileManager.default.fileExists(atPath: root.appendingPathComponent($0).path) }, "all four kinds' three payloads removed")
    // Old/copied bytes must still not reach any newly requested timeline.
    for name in ProfileSecurityWidgetGate.snapshots {
      try JSONEncoder().encode(snapshot).write(to: root.appendingPathComponent(name))
    }
    for (name, kinds) in [("date-board.json", "date list and canvas"), ("favorites.json", "favorites")] {
      let payload = ProfileSecurityWidgetGate.snapshot(name, as: DayPlanSnapshot.self, at: root)
      expect(payload.hidden && payload.value == nil, kinds + " provider input contains no content even if old bytes reappear")
    }
    expect(DayPlanWidgetFiles.snapshot(in: root) == nil, "day plan provider input contains neither tasks nor owner key while private")
    do { try DayPlanWidgetFiles.setCompletion(libraryKey: key, id: task.id, completed: false, root: root, profileID: id.uuidString); fatalError("private edit") }
    catch ProfileSecurityWidgetGate.Failure.denied {}
    do { _ = try DayPlanWidgetFiles.setNavigation(libraryKey: key, tomorrow: true, root: root); fatalError("private nav") }
    catch ProfileSecurityWidgetGate.Failure.denied {}
    do { _ = try DayPlanWidgetFiles.decideCarry(libraryKey: key, shownDay: task.day, accept: true, root: root); fatalError("private carry") }
    catch ProfileSecurityWidgetGate.Failure.denied {}
    expect(DayPlanWidgetFiles.read(DayPlanCompletion.self, from: DayPlanWidgetFiles.completionFile(key, task.id, root: root))?.completed == true, "all stale intents denied; pending journal not lost")
    // Writer already inside gate is serialized ahead of privacy transition;
    // a later writer is denied. No outcome leaves a text snapshot on disk.
    try ProfileSecurityWidgetGate.configure(visible, at: root)
    func finishRacingPublication() throws {
      let entered = DispatchSemaphore(value: 0), done = DispatchGroup()
      done.enter()
      DispatchQueue.global().async {
        defer { done.leave() }
        try! ProfileSecurityWidgetGate.withVisible(at: root, writing: true) { directory, _ in
          entered.signal()
          Thread.sleep(forTimeInterval: 0.05)
          try Data("PRIVATE_FIXTURE".utf8).write(to: directory.appendingPathComponent("favorites.json"), options: .atomic)
        }
      }
      entered.wait()
      try ProfileSecurityWidgetGate.configure(hidden, at: root)
      done.wait()
    }
    try finishRacingPublication()
    expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent("favorites.json").path), "racing publisher cannot retain its snapshot after opt-in")
    try Data("bad".utf8).write(to: root.appendingPathComponent("widget-privacy.v1.json"))
    expect(ProfileSecurityWidgetGate.isHidden(at: root), "corrupt policy fails closed")
    try ProfileSecurityWidgetGate.configure(.init(owner: otherID, libraryKey: key, hidden: false), at: root)
    expect(try ProfileSecurityWidgetGate.withVisible(at: root) { _, policy in policy.owner == otherID }, "new owner can start only with clean snapshots")
    do { _ = try ProfileSecurityWidgetGate.configureLegacy(libraryKey: key, at: root); fatalError("downgraded owner") }
    catch ProfileSecurityWidgetGate.Failure.denied {}
    try FileManager.default.removeItem(at: root.appendingPathComponent("widget-privacy.v1.json"))
    do { _ = try ProfileSecurityWidgetGate.configureLegacy(libraryKey: key, at: root); fatalError("lost history downgraded owner") }
    catch ProfileSecurityWidgetGate.Failure.denied {}
    expect(ProfileSecurityWidgetGate.isHidden(at: root), "named profile cannot downgrade to legacy, even if its manifest disappears")
    print("PROFILE SECURITY: \(count) behavioral checks; system credential dialog and WidgetKit desktop delivery NOT exercised.")
  }
}
