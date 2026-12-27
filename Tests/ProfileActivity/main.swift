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
try activity.start(at: before,timeZone:zone)
let legacy = UUID(), note = UUID(), old = UUID(), task = UUID()
let baseline = try activity.snapshot(period: .allTime, completedTaskIDs: [legacy], now: now, timeZone: zone)
check(baseline.startedAt == before && baseline.activities.isEmpty && baseline.completed.isEmpty,
  "No previous activity is fabricated from already completed records")
check(baseline.trackingStartDay == "2026-12-10" && baseline.daySummary(for:"2026-12-09").state == .beforeTracking &&
  baseline.daySummary(for:"2026-12-10").state == .known && baseline.daySummary(for:"2026-12-11").total == 0 &&
  baseline.daySummary(for:"2026-12-27").state == .future,
  "Pre-tracking unknown, tracked zero and future cells are distinguishable")
func sourceJournal(_ root: URL) throws -> URL {
  guard let file=try fm.contentsOfDirectory(at:root.appendingPathComponent(".simplenotes"),includingPropertiesForKeys:nil)
    .first(where:{ $0.lastPathComponent.hasPrefix("profile-activity-") && $0.pathExtension == "json" })
    else { throw LocalProfileError.inaccessible }
  return file
}
func rawEvents(_ root: URL) throws -> [[String:Any]] {
  let obj=try JSONSerialization.jsonObject(with:Data(contentsOf:sourceJournal(root))) as? [String:Any]
  return obj?["entries"] as? [[String:Any]] ?? []
}
try activity.recordNote(id: old, created: true, at: before, timeZone: zone)
try activity.recordNote(id: note, created: true, at: date(24), timeZone: zone)
try otherWindow.recordNote(id: note, created: true, at: date(24,13), timeZone: zone)
try activity.recordNote(id: note, created: false, at: date(24,14), timeZone: zone)
try otherWindow.recordNote(id: note, created: false, at: date(24,15), timeZone: zone)
try activity.recordNote(id: note, created: false, at: date(25), timeZone: zone)
try otherWindow.recordNote(id: note, created: false, at: date(25,13), timeZone: zone)
let first = try activity.snapshot(completedTaskIDs: [], now: now, timeZone: zone)
check(Set(first.created.map(\.id)) == [old,note] && first.edited.map(\.id) == [note] && first.activities.count == 3,
  "Two instances/autosaves dedupe creation and same-day edits")
let creationDay = first.daySummary(for:"2026-12-24"), nextDay = first.daySummary(for:"2026-12-25")
check(creationDay.total == 1 && creationDay.created.first?.id == note && creationDay.edited.isEmpty &&
  nextDay.total == 1 && nextDay.edited.first?.id == note,
  "Creation excludes same-day editing while allowing editing on later days")
check(first.periodStartDay == "2025-12-27" && first.todayDay == "2026-12-26",
  "Rolling year contains today plus 364 previous local calendar dates")
let oldWeek = try activity.snapshot(period: .week, completedTaskIDs: [], now: now, timeZone: zone)
let oldMonth = try activity.snapshot(period: .month, completedTaskIDs: [], now: now, timeZone: zone)
let oldAll = try activity.snapshot(period: .allTime, completedTaskIDs: [], now: now, timeZone: zone)
check([oldWeek,oldMonth,oldAll].allSatisfy{ $0.activities == first.activities &&
  $0.calendar == first.calendar && $0.periodStartDay == first.periodStartDay },
  "All legacy period values map to the same rolling year, not a shorter or unlimited view")
check(first.activeDays == ["2026-12-10","2026-12-24","2026-12-25"],
  "Local day grouping uses actual event records, not file dates")
try activity.recordNote(id:note,created:false,at:date(26,9),timeZone:zone)
try activity.recordNote(id:old,created:false,at:date(26,10),timeZone:zone)
let laterEdits = try activity.snapshot(period:.week,completedTaskIDs:[],now:now,timeZone:zone)
check(laterEdits.edited.count == 3 && laterEdits.daySummary(for:"2026-12-26").edited.count == 2,
  "A note can earn one edit credit again on each subsequent day")
check(laterEdits.activities.count == laterEdits.created.count + laterEdits.edited.count + laterEdits.completed.count &&
  laterEdits.activeDays.reduce(0){ $0 + laterEdits.daySummary(for:$1).total } == laterEdits.activities.count,
  "Overview and daily heatmap totals use identical credit units")
check(laterEdits.daySummary(for:"2026-12-10").created.first?.id == old &&
  laterEdits.created.contains(where:{$0.id==old}),
  "Grid and overview include the same annual credit, even when tracking started recently")
check(ProfileActivityStore.day(date(24, 0).addingTimeInterval(-1), timeZone: zone) == "2026-12-23", "Boundary before local midnight")
try activity.recordTask(id: task, completed: true, at: date(24), timeZone: zone)
try otherWindow.recordTask(id: task, completed: false, at: date(25), timeZone: zone)
let undone = try activity.snapshot(period: .week, completedTaskIDs: [], now: now, timeZone: zone)
check(undone.completed.isEmpty && undone.daySummary(for:"2026-12-24").completed.isEmpty &&
  undone.calendar.values.flatMap{$0}.allSatisfy{ $0.kind != .taskReopened },
  "Reopen removes current completed credit from both totals and past-day cells")
let journalTransitions = try rawEvents(library).filter { ($0["id"] as? String) == task.uuidString }
check(journalTransitions.compactMap{$0["kind"] as? String} == ["taskCompleted","taskReopened"],
  "Raw historical transitions are preserved on disk, never shown as extra activity")
try activity.recordTask(id: task, completed: true, at: date(26, 1), timeZone: zone)
let replayID = UUID()
try activity.recordTask(id: task, completed: true, at: date(26, 2), timeZone: zone, eventID: replayID)
try otherWindow.recordTask(id: task, completed: true, at: date(26, 2), timeZone: zone, eventID: replayID)
try activity.recordTask(id: task, targetKind: .dateCard, completed: true, at: date(26, 2), timeZone: zone)
let completed = try activity.snapshot(period: .week, completedTaskIDs: [task,legacy], completedDateCardIDs: [task], now: now, timeZone: zone)
check(completed.completed.count == 2 && completed.completed.allSatisfy{ $0.day == "2026-12-26" },
  "Same ID across actual task types remains independent, repeated completion is counted once per task")
check(completed.daySummary(for:"2026-12-24").completed.isEmpty &&
  completed.daySummary(for:"2026-12-26").completed.count == 2 &&
  completed.daySummary(for:"2026-12-26").total == 4,
  "Final recompletion credits only its latest run day; mixed activity has one sum")
try otherWindow.recordTask(id:task,completed:true,at:date(27,1),timeZone:zone)
let repeated = try activity.snapshot(period:.week,completedTaskIDs:[task],completedDateCardIDs:[task],now:date(27),timeZone:zone)
check(repeated.completed.count == 2 && repeated.daySummary(for:"2026-12-27").completed.isEmpty &&
  repeated.daySummary(for:"2026-12-26").completed.count == 2,
  "Consecutive same-state observations across midnight neither add nor shift credit")
let removed = try activity.snapshot(period: .week, completedTaskIDs: [], completedDateCardIDs: [], now: now, timeZone: zone)
check(removed.completed.isEmpty && removed.created.count == 2 && removed.calendar.values.flatMap{$0}.allSatisfy{ $0.kind != .taskCompleted },
  "Deleted task is not credited in either overview or day detail; historic note creation still resolves or shows unavailable")
// Retain a v1 legacy journal's full event payload while deriving its missing
// first tracked local day; no timestamps are manufactured for past files.
let legacyJournal=try sourceJournal(library)
var oldJSON=try JSONSerialization.jsonObject(with:Data(contentsOf:legacyJournal)) as! [String:Any]
oldJSON.removeValue(forKey:"startedDay")
let originalEvents=oldJSON["entries"] as! [[String:Any]]
try JSONSerialization.data(withJSONObject:oldJSON).write(to:legacyJournal,options:.atomic)
let upgraded=try activity.snapshot(period:.allTime,completedTaskIDs:[task],completedDateCardIDs:[task],now:date(27),timeZone:zone)
let upgradedEvents=try rawEvents(library)
check(upgraded.trackingStartDay=="2026-12-10" && NSDictionary(dictionary:["entries":originalEvents]).isEqual(to:["entries":upgradedEvents]),
  "Legacy start-day migration retains every historical transition and stable ID")

// A separate synthetic scope exercises exact annual, clock and leap/DST boundaries.
let boundaries=base.appendingPathComponent("BoundaryLibrary")
try fm.createDirectory(at:boundaries,withIntermediateDirectories:false)
try ownerStore.attach(library:boundaries,profileID:profile.id,confirmed:true)
let boundaryStore=ProfileActivityStore(library:boundaries,profileID:profile.id)
let utc=TimeZone(secondsFromGMT:0)!
var utcCal=Calendar(identifier:.gregorian);utcCal.timeZone=utc
func utcDate(_ year:Int,_ month:Int,_ day:Int,_ hour:Int=12)->Date {
  utcCal.date(from:DateComponents(year:year,month:month,day:day,hour:hour))!
}
let beforeYear=utcDate(2025,12,26,23), firstDay=utcDate(2025,12,27,0)
let boundaryNow=utcDate(2026,12,26), todayEarly=utcDate(2026,12,26,1)
try boundaryStore.start(at:beforeYear,timeZone:utc)
let expiredNote=UUID(),firstNote=UUID(),middleNote=UUID(),futureNote=UUID(),futureTask=UUID()
let expiredTask=UUID(),renewedTask=UUID(),boundaryTask=UUID()
for (id,stamp) in [(expiredNote,beforeYear),(firstNote,firstDay),
  (middleNote,utcDate(2026,6,1)),(futureNote,utcDate(2026,12,26,23))] {
  try boundaryStore.recordNote(id:id,created:true,at:stamp,timeZone:utc)
}
try boundaryStore.recordNote(id:expiredNote,created:false,at:beforeYear,timeZone:utc)
try boundaryStore.recordNote(id:expiredNote,created:false,at:utcDate(2026,6,2),timeZone:utc)
try boundaryStore.recordNote(id:firstNote,created:false,at:utcDate(2025,12,27,10),timeZone:utc)
try boundaryStore.recordNote(id:firstNote,created:false,at:utcDate(2026,6,2),timeZone:utc)
try boundaryStore.recordTask(id:expiredTask,completed:true,at:beforeYear,timeZone:utc)
try boundaryStore.recordTask(id:expiredTask,completed:true,at:utcDate(2026,1,1),timeZone:utc)
try boundaryStore.recordTask(id:renewedTask,completed:true,at:beforeYear,timeZone:utc)
try boundaryStore.recordTask(id:renewedTask,completed:false,at:utcDate(2026,1,1),timeZone:utc)
try boundaryStore.recordTask(id:renewedTask,completed:true,at:utcDate(2026,1,2),timeZone:utc)
try boundaryStore.recordTask(id:boundaryTask,completed:true,at:firstDay,timeZone:utc)
try boundaryStore.recordTask(id:futureTask,completed:true,at:todayEarly,timeZone:utc)
try boundaryStore.recordTask(id:futureTask,completed:false,at:utcDate(2026,12,26,23),timeZone:utc)
let liveTasks:Set<UUID>=[expiredTask,renewedTask,boundaryTask,futureTask]
let historicalBytes=try Data(contentsOf:sourceJournal(boundaries))
let annual=try boundaryStore.snapshot(completedTaskIDs:liveTasks,now:boundaryNow,timeZone:utc)
check(annual.periodStartDay=="2025-12-27" && annual.todayDay=="2026-12-26" &&
  Set(annual.created.map(\.id)) == [firstNote,middleNote] &&
  Set(annual.edited.map(\.id)) == [expiredNote,firstNote],
  "Exact annual cutoff keeps first-day creation, later edits of older notes, and excludes expired/future events")
check(annual.daySummary(for:"2025-12-26").state == .outsidePeriod &&
  annual.daySummary(for:"2025-12-26").total == 0 &&
  annual.calendar["2025-12-26"] == nil && annual.daySummary(for:"2025-12-27").total == 2,
  "Expired days are absent from calendar/detail; first eligible day counts creation and completion once")
check(Set(annual.completed.map(\.id)) == [renewedTask,boundaryTask,futureTask] &&
  annual.calendar.values.flatMap{$0}.allSatisfy{$0.id != expiredTask},
  "An old completed task cannot be credited again by a repeated state; a real renewed task counts")
check(annual.daySummary(for:"2026-12-26").total==1 && annual.completed.contains(where:{$0.id==futureTask}),
  "Future same-day reopen cannot suppress a completion that already occurred")
check(annual.activities.count == annual.created.count + annual.edited.count + annual.completed.count &&
  annual.activeDays.reduce(0){ $0 + annual.daySummary(for:$1).total }==annual.activities.count,
  "Annual totals, intensity and task lists all use the same bounded credit")
check(try Data(contentsOf:sourceJournal(boundaries)) == historicalBytes,
  "Reading the annual snapshot never truncates the permanent older journal")
let tomorrow=try boundaryStore.snapshot(completedTaskIDs:liveTasks,now:utcDate(2026,12,27,0),timeZone:utc)
check(tomorrow.periodStartDay=="2025-12-28" && tomorrow.calendar["2025-12-27"]==nil &&
  !tomorrow.created.contains(where:{$0.id==firstNote}) && !tomorrow.completed.contains(where:{$0.id==boundaryTask}) &&
  tomorrow.edited.contains(where:{$0.id==firstNote}),
  "A local midnight expires the oldest date while subsequent real edits remain")
check(try Data(contentsOf:sourceJournal(boundaries)) == historicalBytes,
  "Expiry and period rollover do not delete stored event identities")
let shiftedZone=TimeZone(secondsFromGMT:-8*3600)!
let shifted=try boundaryStore.snapshot(completedTaskIDs:liveTasks,now:utcDate(2026,12,27),timeZone:shiftedZone)
check(shifted.trackingStartDay=="2025-12-26" && shifted.daySummary(for:"2026-06-01").created.first?.id==middleNote,
  "Changing time zone preserves recorded local action dates and known start day")
let ny=TimeZone(identifier:"America/New_York")!
var nyCal=Calendar(identifier:.gregorian);nyCal.timeZone=ny
let dstNow=nyCal.date(from:DateComponents(year:2027,month:3,day:14,hour:12))!
let dst=try boundaryStore.snapshot(completedTaskIDs:[],now:dstNow,timeZone:ny)
let expectedStart=nyCal.date(byAdding:.day,value:-364,to:nyCal.startOfDay(for:dstNow))!
check(dst.todayDay=="2027-03-14" && dst.periodStartDay==ProfileActivityStore.day(expectedStart,timeZone:ny),
  "Rolling year uses 365 calendar dates across DST, not fixed 24-hour durations")
let leapNow=utcDate(2028,2,29)
let leap=try boundaryStore.snapshot(completedTaskIDs:[],now:leapNow,timeZone:utc)
check(leap.todayDay=="2028-02-29" && leap.periodStartDay=="2027-03-02" &&
  leap.activities.isEmpty && leap.calendar.isEmpty,
  "Leap day still has exactly 365 local dates and cannot expose expired activity")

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
