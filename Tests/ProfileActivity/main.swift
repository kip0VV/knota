import Foundation

let fm = FileManager.default
let base = fm.temporaryDirectory.appendingPathComponent("knota-activity-synthetic-" + UUID().uuidString)
try fm.createDirectory(at: base, withIntermediateDirectories: true)
defer { try? fm.removeItem(at: base) }
let library = base.appendingPathComponent("Library")
try fm.createDirectory(at: library, withIntermediateDirectories: false)
let ownerStore = LocalProfileStore(directory: base.appendingPathComponent("Profile"))
let profile = try ownerStore.create(displayName: "Тестовый профиль")
try ownerStore.attach(library: library, profileID: profile.id, confirmed: true)
let activity = ProfileActivityStore(library: library, profileID: profile.id)
let otherWindow = ProfileActivityStore(library: library, profileID: profile.id)
var checks = 0
func check(_ value: Bool, _ title: String) {
  precondition(value, title); checks += 1; print("PASS: " + title)
}
var rejects = 0
func rejected(_ title: String, _ block: () throws -> Void) {
  do { try block(); fatalError("Expected failure: " + title) }
  catch { rejects += 1; print("PASS: " + title) }
}
let zone = TimeZone(secondsFromGMT: 5 * 3600)!
var calendar = Calendar(identifier: .gregorian); calendar.timeZone = zone
func date(_ d: Int, _ hour: Int = 12) -> Date {
  calendar.date(from: DateComponents(year: 2026, month: 12, day: d, hour: hour))!
}
let now = date(26), before = date(10)
try activity.start(at: before)
let legacy = UUID(), note = UUID(), old = UUID(), task = UUID()
let baseline = try activity.snapshot(period: .allTime, completedTaskIDs: [legacy], now: now, timeZone: zone)
check(baseline.startedAt == before && baseline.activities.isEmpty && baseline.completed.isEmpty,
  "No previous activity is fabricated from already completed records")
try activity.recordNote(id: old, created: true, at: before, timeZone: zone)
try activity.recordNote(id: note, created: true, at: date(24), timeZone: zone)
try otherWindow.recordNote(id: note, created: true, at: date(24,13), timeZone: zone)
try activity.recordNote(id: note, created: false, at: date(25), timeZone: zone)
try otherWindow.recordNote(id: note, created: false, at: date(25,13), timeZone: zone)
let first = try activity.snapshot(period: .week, completedTaskIDs: [], now: now, timeZone: zone)
check(first.created.map(\.id) == [note] && first.activities.count == 2, "Two instances/autosaves dedupe creation and same-day edits")
let month = try activity.snapshot(period: .month, completedTaskIDs: [], now: now, timeZone: zone)
check(month.created.count == 2 && month.activeDays == ["2026-12-10","2026-12-24","2026-12-25"], "Local rolling month and local day grouping use events, not files")
check(ProfileActivityStore.day(date(24, 0).addingTimeInterval(-1), timeZone: zone) == "2026-12-23", "Boundary before local midnight")
try activity.recordTask(id: task, completed: true, at: date(24), timeZone: zone)
try otherWindow.recordTask(id: task, completed: false, at: date(25), timeZone: zone)
let undone = try activity.snapshot(period: .week, completedTaskIDs: [], now: now, timeZone: zone)
check(undone.completed.isEmpty && undone.calendar["2026-12-24"]?.contains(where: { $0.id == task && $0.kind == .taskCompleted }) == true,
  "Reopen removes current completed credit while retaining truthful historical event")
try activity.recordTask(id: task, completed: true, at: date(26, 1), timeZone: zone)
let replayID = UUID()
try activity.recordTask(id: task, completed: true, at: date(26, 2), timeZone: zone, eventID: replayID)
try otherWindow.recordTask(id: task, completed: true, at: date(26, 2), timeZone: zone, eventID: replayID)
try activity.recordTask(id: task, targetKind: .dateCard, completed: true, at: date(26, 2), timeZone: zone)
let completed = try activity.snapshot(period: .week, completedTaskIDs: [task,legacy], completedDateCardIDs: [task], now: now, timeZone: zone)
check(completed.completed.count == 2 && completed.completed.allSatisfy{ $0.day == "2026-12-26" },
  "Same ID across actual task types remains independent, repeated completion is counted once per task")
let removed = try activity.snapshot(period: .week, completedTaskIDs: [], completedDateCardIDs: [], now: now, timeZone: zone)
check(removed.completed.isEmpty && removed.created.count == 1, "Deleted task is not a current completion, historic creation still resolves or shows unavailable")

// Exercise the real WidgetKit file action against a synthetic app group.
let group = base.appendingPathComponent("SyntheticGroup")
try fm.createDirectory(at: group, withIntermediateDirectories: false)
let key = String(repeating: "a", count: 64)
let widgetID = UUID()
let instance = ProfileActivityStore.widgetInstance(library: library)!
let row = WidgetDayTask(id: widgetID, day: DayPlanWidgetFiles.day(Date()), text: "Синтетическое дело", time: "",
  completed: false, priority: nil, fontSize: nil)
let widgetSnapshot = DayPlanSnapshot(libraryKey: key, tasks: [row], profileID: profile.id, libraryInstance: instance)
try ProfileSecurityWidgetGate.configure(.init(owner: profile.id, libraryKey: key, hidden: false), at: group)
try JSONEncoder().encode(widgetSnapshot).write(to: group.appendingPathComponent("day-plan.json"))
try DayPlanWidgetFiles.setCompletion(libraryKey: key, id: widgetID, completed: true, root: group, profileID: profile.id.uuidString)
let file = DayPlanWidgetFiles.completionFile(key, widgetID, root: group)!
let one = try JSONDecoder().decode(DayPlanCompletion.self, from: Data(contentsOf: file))
try DayPlanWidgetFiles.setCompletion(libraryKey: key, id: widgetID, completed: true, root: group, profileID: profile.id.uuidString)
let duplicate = try JSONDecoder().decode(DayPlanCompletion.self, from: Data(contentsOf: file))
check(one.generation == duplicate.generation && duplicate.activity?.count == 1, "Repeated WidgetKit same-state action has no second generation or history")
try DayPlanWidgetFiles.setCompletion(libraryKey: key, id: widgetID, completed: false, root: group, profileID: profile.id.uuidString)
try DayPlanWidgetFiles.setCompletion(libraryKey: key, id: widgetID, completed: true, root: group, profileID: profile.id.uuidString)
let last = try JSONDecoder().decode(DayPlanCompletion.self, from: Data(contentsOf: file))
check(last.completed && last.activity?.map(\.completed) == [true,false,true], "Actual closed-host widget action preserves true/false/true transition stamps")
try activity.ingestWidgetCompletions([widgetID:last, legacy:DayPlanCompletion(generation: UUID(), completed: true)])
try otherWindow.ingestWidgetCompletions([widgetID:last])
let verificationNow = max(Date(), date(31))
let final = try activity.snapshot(period: .allTime, completedTaskIDs: [widgetID,legacy], now: verificationNow)
check(final.completed.count == 1 && final.completed.first?.id == widgetID,
  "Import real timestamp once, never infer a date for legacy widget files")
check(final.calendar.values.flatMap{$0}.filter{$0.id == widgetID && $0.kind == .taskCompleted}.count == 1,
  "Widget toggles in one day do not artificially increase calendar intensity")
rejected("Foreign profile cannot read/write activity") {
  try ProfileActivityStore(library: library, profileID: UUID()).recordNote(id: UUID(), created: true)
}
let copied = base.appendingPathComponent("Copy")
try fm.copyItem(at: library, to: copied)
let copyStore = ProfileActivityStore(library: copied, profileID: profile.id)
try copyStore.ingestWidgetCompletions([widgetID:last])
let copy = try copyStore.snapshot(period: .allTime, completedTaskIDs: [widgetID], now: verificationNow)
check(copy.activities.isEmpty && copy.completed.isEmpty, "Finder copy has no inherited activity credit or old widget transition")
let moved = base.appendingPathComponent("Moved")
try fm.moveItem(at: library, to: moved)
let movedStore = ProfileActivityStore(library: moved, profileID: profile.id)
let afterMove = try movedStore.snapshot(period: .allTime, completedTaskIDs: [widgetID], now: verificationNow)
check(afterMove.created.count == final.created.count && afterMove.completed == final.completed,
  "Rename/move of same physical library preserves history")
let metadata = moved.appendingPathComponent(".simplenotes")
let journal = try fm.contentsOfDirectory(at: metadata, includingPropertiesForKeys: nil).first {
  $0.lastPathComponent.hasPrefix("profile-activity-") && $0.pathExtension == "json"
}!
let corrupted = Data("corrupt journal".utf8)
try corrupted.write(to: journal)
rejected("Unreadable journal cannot be replaced by an empty one") {
  try movedStore.recordNote(id: UUID(), created: true)
}
check(try Data(contentsOf: journal) == corrupted, "Corrupt bytes remain untouched")
print("PASS profile activity: \(checks + rejects) focused checks")
