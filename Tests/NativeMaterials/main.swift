import Cocoa
setbuf(stdout, nil)
let application = NSApplication.shared
let domain = "io.github.kip0vv.knota.native-materials-tests"
precondition(Bundle.main.bundleIdentifier == domain)
let defaults = UserDefaults.standard, manager = FileManager.default
var checks = 0
func check(_ value: @autoclosure () throws -> Bool, _ why: String, line: UInt = #line) {
  do { guard try value() else { fatalError("FAIL NativeMaterials \(line): \(why)") }; checks += 1 }
  catch { fatalError("FAIL NativeMaterials \(line): \(why): \(error)") }
}
func spin(_ duration: Double = 0.2) { RunLoop.current.run(until: Date().addingTimeInterval(duration)) }
func waitUntil(_ why: String, timeout: Double = 5, _ predicate: () -> Bool) {
  let end = Date().addingTimeInterval(timeout)
  while !predicate() && Date() < end { spin(0.05) }
  check(predicate(), why)
}
func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }
func find(_ id: String, in window: NSWindow) -> NSView? {
  let content = window.contentView.map(views) ?? []
  let title = window.titlebarAccessoryViewControllers.flatMap { views($0.view) }
  return (content + title).first { $0.identifier?.rawValue == id && !$0.isHiddenOrHasHiddenAncestor && $0.window === window }
}
func click(_ id: String, in window: NSWindow) {
  guard let button = find(id, in: window) as? NSButton else { fatalError("Missing actual native button " + id) }
  check(button.isEnabled, "Enabled action: " + id)
  button.performClick(nil); spin()
}
func attachmentWindow() -> NSWindow? { NSApp.windows.first { $0.isVisible && find("attachments.list", in:$0) != nil } }
func pickerSelect(owner:NSWindow, title:String, confirm:String, cancel:Bool = false) {
  waitUntil("Actual searchable picker sheet appears") { owner.attachedSheet != nil }
  let sheet=owner.attachedSheet!
  if cancel { click("noteLinkPicker.cancel",in:sheet); waitUntil("Picker cancels") { owner.attachedSheet == nil }; return }
  let field=find("noteLinkPicker.search",in:sheet) as! NSSearchField
  field.stringValue=title
  check(NSApp.sendAction(field.action!,to:field.target,from:field),"Actual picker search action")
  spin()
  let table=find("noteLinkPicker.results",in:sheet) as! NSTableView
  check(table.numberOfRows==1,"Picker identifies exactly one target: "+title)
  table.selectRowIndexes(IndexSet(integer:0),byExtendingSelection:false)
  let insert=find("noteLinkPicker.insert",in:sheet) as! NSButton
  check(insert.title==confirm && insert.isEnabled,"Actual picker confirmation: "+confirm)
  insert.performClick(nil);waitUntil("Picker completed") {owner.attachedSheet==nil}
}
func body(_ url:URL) throws->String {try NoteLinkIdentity.strip(from:String(contentsOf:url,encoding:.utf8))}
func identity(_ url:URL)throws->UUID? {try NoteLinkIdentity.read(from:String(contentsOf:url,encoding:.utf8))}
func openMaterials(_ app:NotesApp) {
  guard let item=NSApp.mainMenu?.item(withTitle:"Заметка")?.submenu?.items.first(where:{$0.action == #selector(NotesApp.showNoteAttachments)}) else{fatalError("Missing actual materials menu command")}
  check(NSApp.sendAction(item.action!,to:item.target,from:item),"Actual menu action opens note materials")
  waitUntil("Actual native materials panel visible"){attachmentWindow() != nil}
}
if CommandLine.arguments.contains("--reopen-materials") {
  let env=ProcessInfo.processInfo.environment
  guard let path=env["KNOTA_MATERIALS_ROOT"],let mapID=env["KNOTA_MATERIALS_MAP"].flatMap(UUID.init(uuidString:)),
        let sourceID=env["KNOTA_MATERIALS_SOURCE"].flatMap(UUID.init(uuidString:)),
        let targetID=env["KNOTA_MATERIALS_TARGET"].flatMap(UUID.init(uuidString:)),
        path.components(separatedBy:"/").contains(where:{$0.hasPrefix("KnotaNativeMaterials-")}) else{fatalError("Refuse unisolated portable material restart")}
  let root=URL(fileURLWithPath:path,isDirectory:true)
  defaults.set(root.path,forKey:"notesDirectory");defaults.set(false,forKey:"startupShowHome");defaults.set(false,forKey:"notificationsEnabled")
  let app=NotesApp();app.pendingRegularWindow=true;app.applicationDidFinishLaunching(Notification(name:NSApplication.didFinishLaunchingNotification))
  waitUntil("Fresh application resolves exported or moved attachment identities"){app.noteLinkGraph?.resolve(id:sourceID) != nil && app.noteLinkGraph?.resolve(id:targetID) != nil}
  let sourceURL=app.noteLinkGraph!.resolve(id:sourceID)!,targetURL=app.noteLinkGraph!.resolve(id:targetID)!
  app.openNote(sourceURL);spin();openMaterials(app)
  let pane=attachmentWindow()!
  check((find("attachments.list",in:pane) as? NSTableView)?.numberOfRows==1,"Cold actual material list contains the persisted relationship")
  click("attachments.open",in:pane);waitUntil("Cold actual attached note opens by exact portable identity"){app.currentURL==targetURL}
  app.showNoteMap();waitUntil("Fresh real graph opens in the current full workspace"){app.floatingWorkspace?.isFullGraphVisible==true}
  let graph=app.ensureConnectionsMapController()
  check(graph.selectMap(mapID),"Select exact persisted graph in the fresh application")
  let record=try ConnectionsMapStore(root:root).load().catalog.maps.first{$0.id==mapID}!
  check(graph.canvas.document==record.document && graph.canvas.viewport==record.document.viewport && !record.document.cards.isEmpty,
    "Cold actual graph restores exact composition, coordinates, viewport and identity")
  check(try AttachmentStore(root:root).list(for:AttachmentSource(kind:.note,id:sourceID)).first?.target==targetID,
    "Reopened portable library's relationship was not inferred by filename")
  app.window.orderOut(nil);print("PASS NativeMaterials cold reopen: \(checks) checks")
  exit(0)
}
let parent=manager.temporaryDirectory.appendingPathComponent("KnotaNativeMaterials-"+UUID().uuidString).resolvingSymlinksInPath()
let fixture=parent.appendingPathComponent("Notes",isDirectory:true)
try manager.createDirectory(at:fixture,withIntermediateDirectories:true)
defaults.removePersistentDomain(forName:domain)
defer{defaults.removePersistentDomain(forName:domain);try? manager.removeItem(at:parent)}
let a=fixture.appendingPathComponent("Идеи.md"),b=fixture.appendingPathComponent("Материал.md"),c=fixture.appendingPathComponent("Ещё заметка.md"),d=fixture.appendingPathComponent("Другая заметка.md")
let original=[a:"Первая заметка.\n\nТекст и формула $a^2$.",b:"Материал проекта.\n\n- [ ] Проверить",c:"Ещё заметка.",d:"Обычная запись."]
for (url,text) in original {try text.write(to:url,atomically:true,encoding:.utf8)}
let day=DateBoardCard.day(Date()),task=DayPlanTask(day:day,text:"Проверить материалы")
defaults.set(fixture.path,forKey:"notesDirectory");defaults.set(false,forKey:"startupShowHome");defaults.set(false,forKey:"notificationsEnabled")
_ = try DateDayPlanStore(defaults:defaults).save([task],library:fixture)
let app=NotesApp();app.pendingRegularWindow=true;app.applicationDidFinishLaunching(Notification(name:NSApplication.didFinishLaunchingNotification))
waitUntil("Native note index ready"){app.findNode(a,in:app.allNotes) != nil && app.findNode(b,in:app.allNotes) != nil}
let main=app.window!;main.setContentSize(NSSize(width:930,height:650));app.openNote(a);spin()
openMaterials(app)
var materials=attachmentWindow()!
let attachmentStore=AttachmentStore(root:fixture)
check(try identity(a)==nil && identity(b)==nil && attachmentStore.all().isEmpty,"Opening materials never assigns identifiers or writes relations")
click("attachments.add",in:materials);pickerSelect(owner:materials,title:"Материал",confirm:"Прикрепить",cancel:true)
check(try identity(a)==nil && identity(b)==nil && attachmentStore.all().isEmpty,"Cancelling picker has zero writes")
click("attachments.add",in:materials);pickerSelect(owner:materials,title:"Материал",confirm:"Прикрепить")
let aID=try identity(a)!,bID=try identity(b)!,source=AttachmentSource(kind:.note,id:aID)
waitUntil("Attachment identities indexed") {app.noteLinkGraph?.resolve(id:aID) == a && app.noteLinkGraph?.resolve(id:bID) == b}
let noteRelation=try attachmentStore.list(for:source)
check(noteRelation.count==1 && noteRelation[0].target==bID,"Explicit attach creates one stable relationship")
check(try body(a)==original[a]! && body(b)==original[b]!,"Attachment writes no Markdown body content")
click("attachments.add",in:materials);pickerSelect(owner:materials,title:"Материал",confirm:"Прикрепить")
check(try attachmentStore.list(for:source).count==1,"Duplicate attachment is idempotent")
click("attachments.open",in:materials);waitUntil("Actual attachment opens exact note") {app.currentURL==b}
openMaterials(app);materials=attachmentWindow()!
let mode=find("attachments.mode",in:materials) as! NSSegmentedControl
check(mode.label(forSegment:1)=="Где используется","Usage tab replaces directional relationship labels")
mode.selectedSegment=1;check(NSApp.sendAction(mode.action!,to:mode.target,from:mode),"Actual usage mode action");spin()
let usage=find("attachments.list",in:materials) as! NSTableView
check(usage.numberOfRows==1,"Target shows note attachment usage")
click("attachments.open",in:materials);waitUntil("Usage opens source note") {app.currentURL==a}
// Day task route is the same public production callback used by SwiftUI row.
let taskSource=AttachmentSource(kind:.dayTask,id:task.id)
app.showAttachments(for:taskSource,title:task.text,owner:main,validateSource:{
  (try? DateDayPlanStore(defaults:defaults).previewTasks(fixture).contains{$0.id==task.id}) == true
})
waitUntil("Task material panel appears") {attachmentWindow() != nil};materials=attachmentWindow()!
click("attachments.add",in:materials);pickerSelect(owner:materials,title:"Материал",confirm:"Прикрепить")
check(try attachmentStore.list(for:taskSource).first?.target==bID,"Day task materials persist by task UUID")
click("attachments.open",in:materials);waitUntil("Task attachment opens target note") {app.currentURL==b}
app.showNoteAttachments();waitUntil("Actual target usage panel") {attachmentWindow() != nil};materials=attachmentWindow()!
let taskMode=find("attachments.mode",in:materials) as! NSSegmentedControl
taskMode.selectedSegment=1;check(NSApp.sendAction(taskMode.action!,to:taskMode.target,from:taskMode),"Actual combined usage mode");spin()
check((find("attachments.list",in:materials) as? NSTableView)?.numberOfRows==2,"Usage lists both note and task relationships")
click("attachments.close",in:materials)
// Create a portable composition through its actual storage model; the
// independent native graph suite exercises mouse drag/connect/undo and CAS.
let cID=try NoteLinkIdentity.ensure(for:c,root:fixture)
let mapStore=ConnectionsMapStore(root:fixture),createdMap=try mapStore.create(name:"Материалы")
let composition=try ConnectionsMapSession(root:fixture,mapID:createdMap.id)
let firstCard=try composition.add(noteID:aID,at:CGPoint(x:100,y:100))
let otherCard=try composition.add(noteID:cID,at:CGPoint(x:390,y:200))
_ = try composition.connect(from:firstCard,to:otherCard)
try composition.setViewport(ConnectionsMapViewport(offset:CGPoint(x:42,y:71),zoom:1.6))
let renamed=fixture.appendingPathComponent("Переименованный материал.md");try app.moveEntry(b,to:renamed)
waitUntil("Renamed material resolved by same ID"){app.noteLinkGraph?.resolve(id:bID)==renamed}
check(try attachmentStore.list(for:source).first?.target==bID && body(renamed)==original[b]!,"Rename doesn't rewrite attachment or Markdown body")
let exported=parent.appendingPathComponent("Exported",isDirectory:true)
let identities=try app.freshMaterialIdentities(library:fixture)
let exportResult=try ConnectionsMapExport.write(record:composition.record,root:fixture,destination:exported,resolve:{identities[$0]})
let exportedRelation=try AttachmentStore(root:exported).list(for:source)
check(exportResult.missingNotes.isEmpty && exportResult.copiedNotes==3 && exportedRelation.first?.target==bID,
  "Map package exports selected documents plus attached real material")
let copied=parent.appendingPathComponent("Copied",isDirectory:true);try manager.copyItem(at:fixture,to:copied)
check(try AttachmentStore(root:copied).all()==attachmentStore.all(),"Copy retains portable material records without editing original")
let moved=parent.appendingPathComponent("Moved",isDirectory:true);try manager.moveItem(at:copied,to:moved)
check(!manager.fileExists(atPath:copied.path) && manager.fileExists(atPath:fixture.path),"Real library move is distinct from original copy")
check(try AttachmentStore(root:moved).all()==attachmentStore.all(),"Move retains all attachment identities")
check(try DateDayPlanStore(defaults:defaults).previewTasks(moved).contains{$0.id==task.id},"Move retains attached task identity")
check(try ConnectionsMapStore(root:moved).load().catalog.maps.first{$0.id==createdMap.id}?.document==composition.document,
  "Whole library move keeps map coordinates and edges")
for root in [exported,moved] {
  defaults.synchronize();let child=Process();child.executableURL=URL(fileURLWithPath:CommandLine.arguments[0]);child.arguments=["--reopen-materials"]
  var env=ProcessInfo.processInfo.environment
  env["KNOTA_MATERIALS_ROOT"]=root.path;env["KNOTA_MATERIALS_MAP"]=createdMap.id.uuidString;env["KNOTA_MATERIALS_SOURCE"]=aID.uuidString;env["KNOTA_MATERIALS_TARGET"]=bID.uuidString
  child.environment=env;try child.run();child.waitUntilExit()
  check(child.terminationStatus==0,"Actual fresh application opens portable material and graph: "+root.lastPathComponent)
}
defaults.set(fixture.path,forKey:"notesDirectory")
// Missing and ambiguous target never opens or silently rebinds. Remove only relationship.
app.openNote(a);spin();let rawMaterial=try String(contentsOf:renamed,encoding:.utf8)
let duplicate=fixture.appendingPathComponent("Дубликат UUID.md");try rawMaterial.write(to:duplicate,atomically:true,encoding:.utf8)
check(try app.freshMaterialIdentities(library:fixture)[bID] == nil,"Fresh explicit identity scan rejects external duplicate before index refresh")
do { _=try app.ensureMaterialNoteID(renamed,library:fixture);check(false,"External duplicate must reject explicit identity ensure") }
catch {check(try identity(renamed)==bID && identity(duplicate)==bID,"Duplicate rejection preserves both raw identities")}
app.refreshTree()
waitUntil("Duplicate target ambiguity indexed") {app.noteLinkGraph?.ambiguousIDs.contains(bID)==true}
app.showNoteAttachments();waitUntil("Actual material panel") {attachmentWindow() != nil};materials=attachmentWindow()!
check((find("attachments.open",in:materials) as? NSButton)?.isEnabled==false,"Ambiguous material cannot be opened")
click("attachments.close",in:materials)
try manager.removeItem(at:duplicate);app.refreshTree();waitUntil("Target resolves after duplicate removed") {app.noteLinkGraph?.resolve(id:bID)==renamed}
try original[b]!.write(to:renamed,atomically:true,encoding:.utf8);app.refreshTree();waitUntil("Missing marker becomes unresolved") {app.noteLinkGraph?.resolve(id:bID)==nil}
app.showNoteAttachments();waitUntil("Actual missing materials panel") {attachmentWindow() != nil};materials=attachmentWindow()!
check((find("attachments.open",in:materials) as? NSButton)?.isEnabled==false,"Missing material cannot be opened by name")
click("attachments.remove",in:materials);check(try attachmentStore.list(for:source).isEmpty && manager.fileExists(atPath:renamed.path),"Remove attachment preserves actual file")
click("attachments.close",in:materials)
// Source replacement while modeless panel remains open: first confirmation cannot bind to replacement.
app.openNote(d);spin();check(try identity(d)==nil,"Safety fixture starts without identity")
app.showNoteAttachments();waitUntil("Modeless material panel for replacement test") {attachmentWindow() != nil};materials=attachmentWindow()!
let replaced="Внешняя атомарная замена исходного файла."
try replaced.write(to:d,atomically:true,encoding:.utf8)
click("attachments.add",in:materials);pickerSelect(owner:materials,title:"Идеи",confirm:"Прикрепить")
check(try identity(d)==nil && body(d)==replaced,"First attachment confirmation refuses atomically replaced source without assigning UUID")
check(try attachmentStore.all().allSatisfy{$0.source.kind != .note || $0.source.id==aID},"Stale source confirmation writes no relationship")
click("attachments.close",in:materials)
try original[d]!.write(to:d,atomically:true,encoding:.utf8);app.openNote(a);app.refreshTree();spin()
app.openNote(d);spin()
let dirtyEditor=app.editor,beforeDirtyOriginal=dirtyEditor.string
dirtyEditor.setSelectedRange(NSRange(location:(dirtyEditor.string as NSString).length,length:0))
dirtyEditor.insertText("\nНесохранённое изменение",replacementRange:dirtyEditor.selectedRange())
let dirtyText=dirtyEditor.string,dirtyRange=dirtyEditor.selectedRange(),dirtyUndo=dirtyEditor.undoManager?.canUndo
check(app.dirty && dirtyUndo==true,"Actual editor insertion registers dirty state and undo")
let dirtyID=try app.ensureMaterialNoteID(d,library:fixture)
check(app.editor === dirtyEditor && app.dirty,"Identity allocation preserves same dirty editor")
check(dirtyEditor.string == dirtyText && dirtyEditor.selectedRange() == dirtyRange,"Identity allocation preserves unsaved text and selection")
check(dirtyEditor.undoManager?.canUndo == dirtyUndo,"Identity allocation preserves native undo")
check(NoteLinkIdentity.displayContent(app.loadedContent ?? "") == original[d]!,"Identity allocation advances disk baseline only")
check(try body(d)==original[d]! && identity(d)==dirtyID,"Dirty editor text not written during explicit identity allocation")
dirtyEditor.undoManager?.undo()
check(dirtyEditor.string==beforeDirtyOriginal,"Actual undo remains functional after allocating identity")
app.dirty=false;app.persistDraft()
for (url,text) in original where url != b {check(try body(url)==text,"Original Markdown body unchanged: "+url.lastPathComponent)}
app.window.orderOut(nil)
print("PASS NativeMaterials: \(checks) checks; real attachment routes, stale identity guards, cold export/move")
