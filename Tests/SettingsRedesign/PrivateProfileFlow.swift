import Cocoa
import WebKit

/// Native acceptance independent of Settings seed/cold. Same compiled
/// executable, different script-created fixture; no real user profile,
/// files, image chooser, Keychain or widget extension is accessed.
private struct ExpectedPrivateProfile:Codable {
  let profileID:UUID
  let displayName:String
  let preferences:ProfilePagePreferences
  let processID:Int32
  let originalNoteBytes:Data
  let createdNoteID:UUID
  let taskID:UUID
  let createdPath:String
  let materialIDs:[UUID]
}
/// Opt-in continuous capture of the actual synthetic native content view.
/// No desktop pixels, OS screen capture API, pointer, window-server state or
/// other apps are accessed. Timestamped frames preserve the real timing of
/// UI transitions; they are not a composed montage of acceptance screenshots.
@MainActor private final class ProfileNativeSampler {
  private struct Frame:Codable {let file:String;let seconds:Double}
  private weak var content:NSView?
  private let directory:URL
  private let started=ProcessInfo.processInfo.systemUptime
  private var timer:Timer?
  private var frames:[Frame]=[]
  private var failure:String?
  init?(content:NSView) {
    guard let raw=ProcessInfo.processInfo.environment["KNOTA_PROFILE_RECORD_DIR"] else{return nil}
    let dest=URL(fileURLWithPath:raw,isDirectory:true).standardizedFileURL.resolvingSymlinksInPath()
    let tmp=URL(fileURLWithPath:"/tmp",isDirectory:true).resolvingSymlinksInPath()
    precondition(dest.path.hasPrefix(tmp.path+"/knota-"),"Recording directory must be synthetic QA scratch")
    directory=dest;self.content=content
    do{try fm.createDirectory(at:dest,withIntermediateDirectories:true)}catch{fatalError("Cannot create synthetic recording directory: \(error)")}
    precondition((try? fm.contentsOfDirectory(atPath:dest.path))?.isEmpty==true,"Recording directory must begin empty")
    capture()
    let sample=Timer(timeInterval:1.0/6.0,repeats:true){[weak self] _ in
      MainActor.assumeIsolated{self?.capture()}
    }
    timer=sample;RunLoop.current.add(sample,forMode:.common)
  }
  private func capture() {
    guard failure==nil,let view=content,view.window?.isVisible==true,!view.bounds.isEmpty else{return}
    let elapsed=ProcessInfo.processInfo.systemUptime-started
    // Safeguard disk/time in the optional capture; normal CI never runs it.
    guard elapsed<90,frames.count<540 else{failure="Native content sampling exceeded 90 seconds";timer?.invalidate();return}
    view.layoutSubtreeIfNeeded();view.displayIfNeeded()
    guard let bitmap=view.bitmapImageRepForCachingDisplay(in:view.bounds) else{failure="Native view bitmap unavailable";return}
    view.cacheDisplay(in:view.bounds,to:bitmap)
    guard let jpeg=bitmap.representation(using:.jpeg,properties:[.compressionFactor:0.65]) else{failure="Native JPEG encoding unavailable";return}
    let name=String(format:"%06d-%010lld.jpg",frames.count,Int64(elapsed*1000))
    do {try jpeg.write(to:directory.appendingPathComponent(name));frames.append(Frame(file:name,seconds:elapsed))}
    catch{failure=error.localizedDescription;timer?.invalidate()}
  }
  func stop() {
    timer?.invalidate();timer=nil;capture()
    verified(failure==nil && frames.count>=2,"Opt-in real in-app native content sampling: \(frames.count) timestamped frames")
    do{try JSONEncoder().encode(frames).write(to:directory.appendingPathComponent("frames.json"),options:.atomic)}
    catch{fatalError("Cannot write real capture timestamps: \(error)")}
    print("CONTINUOUS NATIVE CONTENT CAPTURE",frames.count,"frames",frames.last?.seconds ?? 0,"seconds",directory.path)
  }
}
private final class FixtureAuthentication:ProfileSecurityAuthenticating {
  var cancel=false
  func authorize(profileID:UUID,enrolling:Bool) async throws {
    if cancel { throw ProfileSecurityFailure.cancelled }
  }
}
@MainActor private func profileDropdown(_ title:String){
  let rows=NSApp.windows.filter(\.isVisible).compactMap(\.contentView).flatMap(views).compactMap{$0 as? NSButton}
    .filter{String(describing:type(of:$0))=="DropdownRow" && $0.isEnabled && $0.accessibilityLabel()==title}
  verified(rows.count==1,"Actual profile menu action "+title)
  rows[0].performClick(nil);spin()
}
@MainActor private func profileText(_ id:String,_ value:String,in root:NSView){
  guard let input=find(id,root),let window=input.window else{fatalError("Missing profile field "+id)}
  _=input.scrollToVisible(input.bounds);window.makeFirstResponder(input);spin()
  if let field=input as? NSTextField {
    verified(field.isEditable,"Real editable profile field "+id)
    field.stringValue=value;field.currentEditor()?.string=value
    field.delegate?.controlTextDidChange?(Notification(name:NSControl.textDidChangeNotification,object:field))
    if let action=field.action{_ = NSApp.sendAction(action,to:field.target,from:field)}
  }else if let editor=input as? NSTextView {
    editor.insertText(value,replacementRange:NSRange(location:0,length:(editor.string as NSString).length))
  }else{fatalError("Unknown native profile input "+id)}
  spin()
}
@MainActor private func profileChoice(_ id:String,_ value:String,in root:NSView){
  guard let widget=find(id,root) else{fatalError("Missing profile selector "+id)}
  if widget is ModernPopUpButton{choose(id,value,root);return}
  if let control=widget as? NSSegmentedControl {
    guard let index=(0..<control.segmentCount).first(where:{control.label(forSegment:$0)==value}),
      let action=control.action else{fatalError("Missing actual profile choice "+value)}
    control.setSelected(true,forSegment:index)
    verified(NSApp.sendAction(action,to:control.target,from:control),"Actual segmented choice "+value);spin()
    verified(control.selectedSegment==index,"Selected actual profile segment");return
  }
  fatalError("Unknown profile choice control "+id)
}
@MainActor private func metric(_ id:String,in root:NSView)->Int? {
  guard let control=find(id,root) else{return nil}
  let source=[control.accessibilityValue() as? String,control.accessibilityLabel(),
    (control as? NSButton)?.title].compactMap{$0}
  let childValues=views(control).compactMap{($0 as? NSTextField)?.stringValue}
  // Metrics display a count, not a random title-derived figure. Prefer the
  // explicit AX value/count text, with the current drawn label as fallback.
  let candidate=source+childValues
  for label in candidate {
    let parts=label.components(separatedBy:CharacterSet.decimalDigits.inverted).filter{!$0.isEmpty}
    if parts.count==1,let number=Int(parts[0]){return number}
  }
  return nil
}
@MainActor private func strings(_ root:NSView)->[String] {
  views(root).filter{!$0.isHiddenOrHasHiddenAncestor}.flatMap { element -> [String] in
    [element.accessibilityLabel(),(element as? NSTextField)?.stringValue,(element as? NSButton)?.title].compactMap{$0}
  }
}
@MainActor func runPrivateProfile(cold:Bool) throws {
  let expectedURL=fixture.appendingPathComponent("private-expected.json")
  let second=library.appendingPathComponent("Второй материал.md")
  let moved=library.appendingPathComponent("Перенос QA/Переименованный материал.md")
  let originalNoteID:UUID
  if !cold {
    let empty=try fm.contentsOfDirectory(atPath:fixture.path).isEmpty
    precondition(empty)
    defaults.removePersistentDomain(forName:domain)
    try fm.createDirectory(at:library,withIntermediateDirectories:true)
    try text.write(to:note,atomically:true,encoding:.utf8)
    originalNoteID=try NoteLinkIdentity.ensure(for:note,root:library)
    try "Второй синтетический материал.".write(to:second,atomically:true,encoding:.utf8)
    let secondID=try NoteLinkIdentity.ensure(for:second,root:library)
    let local=try registry.create(displayName:"Учебный профиль QA",avatar:"leaf.fill")
    _=try registry.attach(library:library,profileID:local.id,confirmed:true)
    let maps=ConnectionsMapStore(root:library)
    let map=try maps.create(name:"Синтетическая карта профиля")
    let session=try ConnectionsMapSession(root:library,mapID:map.id)
    let first=try session.add(noteID:originalNoteID,at:CGPoint(x:20,y:20))
    let next=try session.add(noteID:secondID,at:CGPoint(x:260,y:20))
    _=try session.connect(from:first,to:next)
    defaults.set(library.path,forKey:"notesDirectory");defaults.set(false,forKey:"startupShowHome")
    defaults.set("dark",forKey:"appearance");defaults.set(false,forKey:"notificationsEnabled")
    defaults.set(false,forKey:"widgetEnabled");defaults.set(false,forKey:"calendarIntegrationEnabled")
  } else {
    let saved=try JSONDecoder().decode(ExpectedPrivateProfile.self,from:Data(contentsOf:expectedURL))
    let profile=try registry.load()
    precondition(defaults.string(forKey:"notesDirectory")==library.path && profile?.id==saved.profileID)
    verified(saved.processID != ProcessInfo.processInfo.processIdentifier,"Private profile cold check uses a genuinely different process")
    originalNoteID=try NoteLinkIdentity.ensure(for:note,root:library)
  }
  let original=try Data(contentsOf:note)
  let app=NotesApp(), auth=FixtureAuthentication()
  app.profileStore=registry;app.profileAuthenticationOverride=auth
  // The persisted fixture deliberately leaves lock disabled; the auth path
  // below exercises only the injected result after explicit test enrollment.
  app.pendingRegularWindow=true;app.applicationDidFinishLaunching(Notification(name:NSApplication.didFinishLaunchingNotification))
  wait("Actual private-profile fixture indexed"){app.findNode(note,in:app.allNotes) != nil}
  let w=app.window!, ws=app.floatingWorkspace!, host=w.contentView!
  NSApp.activate(ignoringOtherApps:true);w.makeKeyAndOrderFront(nil)
  w.setContentSize(NSSize(width:1160,height:760));app.openNote(note);ws.setSidebarVisible(true);spin()
  func openProfile()->NSView {
    click("libraryProfile",host)
    profileDropdown("Мой профиль")
    wait("Real profile page opens in workspace without modal"){find("profile.page",host) != nil && NSApp.modalWindow==nil}
    return find("profile.page",host)!
  }
  func back(){
    click("profile.page.back",host)
    wait("Profile Back returns to actual note workspace"){find("profile.page",host)==nil && find("noteDocumentTitle",host) != nil}
  }
  if cold {
    let saved=try JSONDecoder().decode(ExpectedPrivateProfile.self,from:Data(contentsOf:expectedURL))
    let reloaded=try registry.load()
    verified(reloaded?.displayName==saved.displayName && reloaded?.page==saved.preferences && reloaded?.id==saved.profileID,
      "Cold profile retains the actual saved name, avatar presentation, blocks, period and curated ordering")
    let persistedNote=library.appendingPathComponent(saved.createdPath)
    let persistedID=try NoteLinkIdentity.ensure(for:persistedNote,root:library)
    verified(persistedID==saved.createdNoteID && original==saved.originalNoteBytes,"Cold documents retain their stable identities and bytes")
    let profile=openProfile()
    // The test changes no profile-visible block controlling the aggregate
    // counters. Current persisted period contains today's synthetic actions.
    wait("Cold profile has one created note and one unique completed task"){
      metric("profile.page.metric.notes",in:profile)==1 && metric("profile.page.metric.tasks",in:profile)==1
    }
    verified(strings(profile).contains{$0.contains(saved.displayName)},"Cold live page shows the renamed profile")
    verified(reloaded?.page.materials.map(\.id)==saved.materialIDs && saved.materialIDs.count==2,
      "Cold real curated order and stable references survive")
    wait("Renamed curated item remains a real accessible row after cold start"){
      (find("profile.page.material."+saved.materialIDs[1].uuidString,profile) as? NSButton)?.isEnabled==true &&
      strings(profile).contains("Переименованный материал")
    }
    output(host,"private-cold-page")
    defaults.removePersistentDomain(forName:domain);defaults.synchronize();w.orderOut(nil)
    print("PRIVATE PROFILE COLD RESULT: \(count) passed; 0 failed");return
  }
  // Existing library and map are not new activity. Open Profile from a real
  // reading position with a live bottom map, then return without replacing it.
  if app.mode.selectedSegment==0 {click("noteReadingToggle",host)}
  wait("Actual reader is ready"){app.previewReady && app.preview != nil}
  let reader=app.preview!, script="document.querySelectorAll('#body h2')[18]"
  _=eval(script+"?.scrollIntoView({block:'start'});true",reader)
  spin()
  click("noteBottomMapToggle",host)
  wait("Bottom map visible before profile"){ws.isBottomMapVisible}
  let anchor=eval(script+"?.getBoundingClientRect().top",reader) as! Double
  let mapCanvas=find("bottomConnectionsMapCanvas",host) as! ConnectionsMapCanvas
  let map=ws.bottomMapView, camera=mapCanvas.viewport, mapHeight=ws.bottomMapFrame.height
  let oldURL=app.currentURL,oldScope=app.nativeLibraryNavigation?.scope
  let oldWidth=ws.sidebar.frame.width,oldSelection=app.outline.selectedRow
  let listOrigin=app.outline.enclosingScrollView?.contentView.bounds.origin
  var profile=openProfile()
  verified(!ws.sidebar.isHidden && abs(ws.sidebar.frame.width-oldWidth)<1 &&
    app.nativeLibraryNavigation?.scope==oldScope && app.currentURL==oldURL &&
    app.outline.selectedRow==oldSelection && app.outline.enclosingScrollView?.contentView.bounds.origin==listOrigin,
    "Private profile retains library width, filter, selection, scroll and source document")
  wait("Imported/migrated/scanned fixture files do not invent activity"){
    metric("profile.page.metric.notes",in:profile)==0 && metric("profile.page.metric.tasks",in:profile)==0
  }
  let heroName=find("profile.page.name",profile) as! NSTextField
  let titleFont=heroName.font!
  let singleWidth=(heroName.stringValue as NSString).size(withAttributes:[.font:titleFont]).width
  let lineHeight=NSLayoutManager().defaultLineHeight(for:titleFont)
  print("PROFILE HERO GEOMETRY",heroName.bounds,"single width",singleWidth,"line height",lineHeight)
  verified(heroName.bounds.width>=singleWidth-1 && heroName.bounds.height<2*lineHeight,
    "Short profile name fits on one line next to avatar in actual wide workspace")
  output(host,"private-empty")
  back()
  verified(app.currentURL==oldURL && app.preview===reader && ws.bottomMapView===map &&
    mapCanvas.viewport==camera && abs(ws.bottomMapFrame.height-mapHeight)<2,
    "Private Profile Back restores exact original reader and map instance/camera/height")
  wait("Private Profile Back preserves actual reading paragraph"){
    guard let restored=eval(script+"?.getBoundingClientRect().top",reader) as? Double else{return false}
    return abs(restored-anchor)<6
  }
  // The actual app-menu route remains available while the Library is hidden.
  ws.setSidebarVisible(false);spin()
  app.showPersonalProfile();spin()
  wait("App-menu route opens actual profile with hidden library"){
    ws.isPersonalProfileVisible && ws.sidebar.isHidden && find("profile.page",host) != nil
  }
  back()
  verified(ws.sidebar.isHidden && app.currentURL==oldURL && app.preview===reader,
    "Hidden-library profile visit restores hidden library and the live original reader")
  ws.setSidebarVisible(true);spin()
  let sampler=ProfileNativeSampler(content:host)
  // During optional evidence capture only, leave the live UI enough time to
  // show the actual state changes. CI/default test behavior remains as fast.
  func recordHold(_ seconds:Double=0.8){if sampler != nil {spin(seconds)}}
  recordHold()
  // Real note command and writer. Repeated saves on the already identified
  // document do not transform one creation into several.
  click("noteBottomMapToggle",host)
  click("libraryNewNote",host)
  app.editor.insertText("Созданная заметка QA\n\nРабота над профилем.",replacementRange:NSRange(location:0,length:0))
  verified(app.dirty && app.saveCurrent(),"Actual new-note action and successful file write")
  let created=app.currentURL!
  let createdBytes=try String(contentsOf:created,encoding:.utf8)
  guard let createdID=try NoteLinkIdentity.read(from:createdBytes) else{fatalError("Authored note has no stable ID")}
  for index in 0..<3 {
    app.editor.insertText("\nДополнение \(index)",replacementRange:NSRange(location:(app.editor.string as NSString).length,length:0))
    verified(app.saveCurrent(preservingExistingFile:true),"Successful repeat save of same authored note")
  }
  let repeatedID=try NoteLinkIdentity.read(from:String(contentsOf:created,encoding:.utf8))
  verified(app.currentURL==created && repeatedID==createdID,
    "Repeat saves retain a single authored-note identity")
  recordHold(0.9)
  try "Импорт извне, не новое действие пользователя.".write(to:library.appendingPathComponent("Импорт QA.md"),atomically:true,encoding:.utf8)
  app.refreshTree();spin()
  profile=openProfile()
  wait("Exactly one created note after saves and external scan"){metric("profile.page.metric.notes",in:profile)==1}
  recordHold(0.9)
  back()
  // Actual DayPlan controller and its production mutation methods (the same
  // path used by the task checkbox). No synthetic rows are injected into UI.
  app.showDayPlan();spin()
  let model=app.dateBoardController!.sharedDayPlanController().model
  let task=DayPlanTask(day:DateBoardCard.day(Date()),text:"Выполненное дело QA")
  wait("Real DayPlan model loaded its selected library"){model.ready}
  recordHold(0.6)
  verified(model.add(task),"Real day-plan task persisted")
  recordHold(0.9)
  verified(model.setCompleted(true,id:task.id),"Real task completion persisted")
  recordHold(1.0)
  app.openNote(created);spin()
  profile=openProfile()
  wait("Successful task completion appears on actual profile"){
    metric("profile.page.metric.tasks",in:profile)==1 && strings(profile).contains{$0.contains(task.text)}
  }
  output(host,"private-activity")
  recordHold(1.0)
  sampler?.stop()
  back()
  verified(model.setCompleted(false,id:task.id),"Actual task completion can be cancelled")
  profile=openProfile()
  wait("Undo completion removes current task from completed count"){metric("profile.page.metric.tasks",in:profile)==0}
  back()
  verified(model.setCompleted(true,id:task.id) && model.setCompleted(true,id:task.id),"Re-complete and duplicate true write")
  profile=openProfile()
  wait("Re-completion remains a single completed task"){
    metric("profile.page.metric.tasks",in:profile)==1 && metric("profile.page.metric.notes",in:profile)==1
  }
  profileChoice("profile.page.period","Всё время",in:profile)
  wait("All-time period contains the same actual current authored/completed identities"){
    metric("profile.page.metric.notes",in:profile)==1 && metric("profile.page.metric.tasks",in:profile)==1
  }
  let actualProfileID=try registry.load()!.id
  let activity=ProfileActivityStore(library:library,profileID:actualProfileID)
  let journal=try activity.snapshot(period:.allTime,completedTaskIDs:[task.id])
  verified(journal.created.map(\.id)==[createdID] && journal.completed.map(\.id)==[task.id] &&
    !journal.activeDays.isEmpty && metric("profile.page.metric.days",in:profile)==journal.activeDays.count,
    "Profile totals match real journal identities and active days rather than scanned files")
  let createdEvent=journal.created[0], completedEvent=journal.completed[0]
  click("profile.page.metric.notes",host)
  let eventID="profile.page.activity."+createdEvent.eventID.uuidString
  wait("Created metric reveals the actual authored note"){find(eventID,profile) != nil}
  click(eventID,host)
  wait("Created activity opens exact note identity"){!ws.isPersonalProfileVisible && app.currentURL==created}
  profile=openProfile()
  wait("Actual counters refreshed on profile return"){metric("profile.page.metric.days",in:profile)==journal.activeDays.count}
  click("profile.page.metric.days",host)
  click("profile.page.activeDay."+createdEvent.day,host)
  let dayEvent="profile.page.calendar.event."+createdEvent.eventID.uuidString
  wait("Selected activity day displays its actual recorded note and completion"){
    find(dayEvent,profile) != nil && (createdEvent.day != completedEvent.day ||
      find("profile.page.calendar.event."+completedEvent.eventID.uuidString,profile) != nil)
  }
  click("profile.page.day."+createdEvent.day,host)
  verified(find(dayEvent,profile) != nil,"Actual calendar cell reveals the same exact dated event")
  let dayRow=find(dayEvent,profile)!
  _=dayRow.scrollToVisible(dayRow.bounds);spin()
  output(host,"private-calendar-day")
  click(dayEvent,host)
  wait("Calendar event opens exact recorded note"){!ws.isPersonalProfileVisible && app.currentURL==created}
  profile=openProfile()
  wait("Actual profile loaded for edit"){metric("profile.page.metric.notes",in:profile)==1}
  // The main edit route previews drafts; save is the only persistent
  // boundary. Cancellation must leave the entire profile record unchanged.
  let before=try registry.load()!
  click("profile.page.edit",host)
  let editor=find("profile.edit",host)!
  profileText("profile.edit.name","Несохранённый черновик QA",in:editor)
  profileText("profile.edit.bio","Несохранённое описание QA",in:editor)
  verified(try registry.load()==before,"Live profile draft has not written the registry")
  click("profile.edit.cancel",host)
  verified(try registry.load()==before && find("profile.edit",host)==nil,"Cancel discards entire actual edit draft")
  click("profile.page.edit",host)
  let actualEdit=find("profile.edit",host)!
  profileText("profile.edit.name","Обновлённый учебный профиль QA",in:actualEdit)
  profileText("profile.edit.bio","Описание для проверки сохранения.",in:actualEdit)
  profileChoice("profile.edit.avatar.mode","Инициалы",in:actualEdit)
  profileChoice("profile.edit.period","Месяц",in:actualEdit)
  profileChoice("profile.edit.avatar.shape","Квадрат",in:actualEdit)
  let recent=find("profile.edit.block.continueWork",host) as! NSSwitch
  recent.state = .off
  verified(NSApp.sendAction(recent.action!,to:recent.target,from:recent),"Actual profile block switch")
  spin()
  // Search actual library candidates through the production chooser and use
  // its native Return handler. No selection is installed directly in a draft.
  func addMaterial(_ title:String) {
    click("profile.edit.materials.add",host)
    let containers=NSApp.windows.filter(\.isVisible).compactMap(\.contentView)
    guard let search=containers.compactMap({find("connectionsChoiceSearch",$0) as? NSSearchField}).first,
          let table=containers.compactMap({find("connectionsChoiceResults",$0) as? NSTableView}).first,
          let popup=search.window else{fatalError("Missing actual material picker")}
    popup.makeFirstResponder(search);spin()
    search.stringValue=title;search.currentEditor()?.string=title
    search.delegate?.controlTextDidChange?(Notification(name:NSControl.textDidChangeNotification,object:search));spin()
    verified(table.numberOfRows==1 && table.selectedRow==0,"Real material search finds exactly one existing material: "+title)
    let cell=table.view(atColumn:0,row:0,makeIfNecessary:true)!
    verified(strings(cell).contains{$0.contains(title)},"Actual chooser labels exact material")
    guard let fieldEditor=search.currentEditor() as? NSTextView,let delegate=search.delegate else{fatalError("Missing material chooser editor")}
    verified(delegate.control?(search,textView:fieldEditor,doCommandBy:NSSelectorFromString("insertNewline:"))==true,
      "Native Return adds existing selected material to draft")
    spin()
  }
  let secondID=try NoteLinkIdentity.ensure(for:second,root:library)
  let mapID=try ConnectionsMapStore(root:library).load().catalog.maps.first!.id
  addMaterial(note.deletingPathExtension().lastPathComponent)
  addMaterial(second.deletingPathExtension().lastPathComponent)
  addMaterial("Синтетическая карта профиля")
  click("profile.edit.material."+mapID.uuidString+".up",host)
  click("profile.edit.material."+mapID.uuidString+".up",host)
  click("profile.edit.material."+originalNoteID.uuidString+".remove",host)
  verified(try registry.load()!.page.materials.isEmpty,"Selecting/reordering/removing actual material rows remains unsaved until Save")
  output(host,"private-edit")
  click("profile.edit.save",host)
  let savedProfile=try registry.load()!
  verified(savedProfile.id==before.id && savedProfile.displayName=="Обновлённый учебный профиль QA" &&
    savedProfile.page.bio=="Описание для проверки сохранения." && savedProfile.page.avatarMode == .initials &&
    savedProfile.page.period == .month && savedProfile.page.avatarShape == .square &&
    !savedProfile.page.visibleBlocks.contains(.continueWork),"Actual Save updates same identity and avatar/bio/period/block presentation")
  verified(savedProfile.page.materials.map(\.id)==[mapID,secondID] &&
    savedProfile.page.materials.map(\.kind)==[.map,.note] && fm.fileExists(atPath:note.path) && fm.fileExists(atPath:second.path),
    "Actual ordered curated selection persists existing exact references without deleting documents")
  profile=find("profile.page",host)!
  verified(strings(profile).contains{$0.contains(savedProfile.displayName)} &&
    (find("libraryProfile",host)?.accessibilityLabel() ?? "").contains(savedProfile.displayName),
    "Live page and Library footer reflect same saved name")
  output(host,"private-curated")
  // Exercise physical rename/move, absence, and same-name replacement in a
  // disposable library. Curated routing must never guess from a title.
  back()
  try fm.createDirectory(at:moved.deletingLastPathComponent(),withIntermediateDirectories:true)
  try fm.moveItem(at:second,to:moved)
  app.refreshTree()
  wait("External fixture move indexed by its real identity"){app.findNode(moved,in:app.allNotes)?.noteID==secondID}
  profile=openProfile()
  let curated="profile.page.material."+secondID.uuidString
  wait("Renamed exact material is displayed and remains available"){
    strings(profile).contains("Переименованный материал") && (find(curated,profile) as? NSButton)?.isEnabled==true
  }
  click(curated,host)
  wait("Curated renamed item opens exact moved file"){!ws.isPersonalProfileVisible && app.currentURL==moved}
  app.openNote(created);spin()
  let temporarilyAbsent=fixture.appendingPathComponent("Материал вне библиотеки.md")
  try fm.moveItem(at:moved,to:temporarilyAbsent)
  try "Другой синтетический документ с тем же именем.".write(to:moved,atomically:true,encoding:.utf8)
  let replacementID=try NoteLinkIdentity.ensure(for:moved,root:library)
  verified(replacementID != secondID,"Replacement fixture deliberately has a different identity")
  app.refreshTree()
  wait("Replacement file indexed"){app.findNode(moved,in:app.allNotes)?.noteID==replacementID}
  profile=openProfile()
  wait("Exact missing reference is disabled, not redirected to same-name file"){
    guard let unavailable=find(curated,profile) as? NSButton else{return false}
    return !unavailable.isEnabled && unavailable.title=="Недоступно"
  }
  let stillSavedIDs=try registry.load()!.page.materials.map(\.id)
  verified(app.currentURL==created && stillSavedIDs==[mapID,secondID],
    "Missing target retains saved reference and current note")
  output(host,"private-unavailable-material")
  back();try fm.removeItem(at:moved);try fm.moveItem(at:temporarilyAbsent,to:moved)
  app.refreshTree()
  wait("Restored existing identity indexed"){app.findNode(moved,in:app.allNotes)?.noteID==secondID}
  profile=openProfile()
  wait("Restored exact curated target is available"){(find(curated,profile) as? NSButton)?.isEnabled==true}
  click("profile.page.account",host)
  wait("Real Account opens in actual settings"){
    ws.isSettingsVisible && (app.settingsController?.workspaceTabs?.selectedTabViewItem?.identifier as? String)=="Профиль"
  }
  verified(app.settingsController?.workspaceTabs?.selectedTabViewItem?.label=="Учётная запись" &&
    strings(host).contains{$0.contains(savedProfile.displayName)},"Account shows same profile and local identity")
  output(host,"private-account")
  click("settings.account.edit",host)
  wait("Account identity edit opens the very same nonmodal editor"){find("profile.edit",host) != nil && NSApp.modalWindow==nil}
  click("profile.edit.cancel",host)
  wait("Account-editor Cancel returns the profile without changes"){find("profile.page",host) != nil}
  verified(try registry.load()==savedProfile,"Shared account edit cancellation leaves actual saved profile unchanged")
  click("profile.page.account",host)
  wait("Account page reopens"){ws.isSettingsVisible && (app.settingsController?.workspaceTabs?.selectedTabViewItem?.identifier as? String)=="Профиль"}
  let protection=find("settings.account.protectionToggle",host) as! NSSwitch
  let timeout=find("settings.account.lockTimeout",host) as! ModernPopUpButton
  verified(protection.isEnabled && protection.state == .off && !timeout.isEnabled,
    "Actual local protection off; dependent timeout unavailable")
  func setProtection(_ enabled:Bool){
    protection.state=enabled ? .on : .off
    verified(NSApp.sendAction(protection.action!,to:protection.target,from:protection),"Actual Account protection switch action")
  }
  auth.cancel=true;setProtection(true)
  wait("Cancellation restores unchanged real protection switch"){protection.isEnabled && protection.state == .off &&
    !app.localProfileLockEnabled && find("settings.account.protectionError",host) != nil}
  verified(try registry.load()?.lockEnabled==false,"Cancelled test authentication did not persist protection")
  auth.cancel=false;setProtection(true)
  wait("Successful injected authentication enables protection through Account"){protection.isEnabled && protection.state == .on &&
    app.localProfileLockEnabled && timeout.isEnabled}
  verified(try registry.load()?.lockEnabled==true,"Account protection writes actual profile options")
  choose("settings.account.lockTimeout","5 мин",host)
  verified(try registry.load()?.autoLockMinutes==5,"Actual timeout selector writes five minutes")
  click("settings.returnToApp",host)
  wait("Back from Account returns to the same personal page"){find("profile.page",host) != nil && !ws.isSettingsVisible}
  // The actual profile is visible when locking from its unchanged footer.
  // This is the real UI lock gate; only the Apple-auth result is injected.
  click("libraryProfile",host);profileDropdown("Заблокировать профиль")
  wait("Locked profile window hides private page"){app.profileAccessBlocked && !w.isVisible && app.profileLockWindow?.isVisible==true}
  verified(NSApp.windows.filter(\.isVisible).compactMap(\.contentView).allSatisfy{find("profile.page",$0)==nil},
    "No visible window exposes private profile content during lock")
  guard let unlock=app.profileLockButton else{fatalError("Missing real unlock control")}
  unlock.performClick(nil);spin()
  wait("Injected unlock returns actual private page"){!app.profileAccessBlocked && w.isVisible && find("profile.page",host) != nil}
  click("profile.page.account",host)
  wait("Restored Account still shows actual protection"){ws.isSettingsVisible && protection.isEnabled && protection.state == .on}
  setProtection(false)
  wait("Disable through Account restores dependent state"){protection.isEnabled && protection.state == .off && !timeout.isEnabled}
  let disabled=try registry.load()!
  verified(!disabled.lockEnabled && disabled.autoLockMinutes==5,"Disabling protection preserves chosen timeout for later use")
  click("settings.account.openPage",host)
  wait("Actual Account My Profile link returns to private page"){!ws.isSettingsVisible && find("profile.page",host) != nil}
  profile=find("profile.page",host)!
  output(host,"private-final")
  // Capture the same saved profile in a minimum-size window, then change
  // the actual theme through settings and test the profile/editor again.
  func checkProfileGeometry(_ page:NSView) {
    page.layoutSubtreeIfNeeded()
    for row in views(page).compactMap({$0 as? SettingsFormRow}) where !row.isHiddenOrHasHiddenAncestor && !row.controls.isEmpty {
      let label=row.titleField.convert(row.titleField.bounds,to:row), controls=row.controlContainer.convert(row.controlContainer.bounds,to:row)
      verified(!label.intersects(controls) && row.bounds.contains(controls.insetBy(dx:0.5,dy:0.5)),
        "Actual profile row remains readable at its current width: "+row.titleField.stringValue)
      if !row.isStacked {
        verified(abs(controls.maxX-row.bounds.maxX)<=1.1,"Profile action aligns with trailing edge: "+row.titleField.stringValue)
      }
    }
  }
  func actualTheme(_ index:Int,_ key:String) {
    click("profile.page.account",host)
    wait("Profile Account settings visible for theme adjustment"){ws.isSettingsVisible}
    click("settings.section.Оформление",host)
    click("settings.appearance.\(index)",host)
    verified(defaults.string(forKey:"appearance")==key,"Actual theme selected for profile baseline: "+key)
    click("settings.returnToApp",host)
    wait("Theme visit returns the same real profile page"){!ws.isSettingsVisible && find("profile.page",host) != nil}
    profile=find("profile.page",host)!
  }
  w.setContentSize(NSSize(width:640,height:430));spin(0.3)
  verified(host.bounds.width<=641,"Profile really uses minimum-width window")
  checkProfileGeometry(profile);output(host,"private-dark-narrow")
  actualTheme(1,"light")
  w.setContentSize(NSSize(width:1160,height:760));spin(0.3)
  checkProfileGeometry(profile);output(host,"private-light-wide")
  w.setContentSize(NSSize(width:640,height:430));spin(0.3)
  checkProfileGeometry(profile);output(host,"private-light-narrow")
  let beforeNarrow=try registry.load()!
  click("profile.page.edit",host)
  guard let smallEdit=find("profile.edit",host),let save=find("profile.edit.save",host),let cancel=find("profile.edit.cancel",host) else{fatalError("Missing live narrow edit and controls")}
  checkProfileGeometry(profile)
  let saveFrame=save.convert(save.bounds,to:host),cancelFrame=cancel.convert(cancel.bounds,to:host)
  verified(host.bounds.contains(saveFrame) && host.bounds.contains(cancelFrame) && !saveFrame.intersects(cancelFrame),
    "Actual narrow editor footer shows reachable nonoverlapping Save/Cancel without scrolling")
  profileText("profile.edit.bio","Черновик узкого окна",in:smallEdit)
  output(host,"private-light-narrow-edit")
  click("profile.edit.cancel",host)
  verified(try registry.load()==beforeNarrow,"Narrow inline editor cancellation preserves persisted profile")
  actualTheme(2,"dark")
  w.setContentSize(NSSize(width:1160,height:760));spin(0.3)
  output(host,"private-final-wide")
  let final=try registry.load()!
  verified(try Data(contentsOf:note)==original,"Original test document remains byte-for-byte unchanged")
  let expected=ExpectedPrivateProfile(profileID:final.id,displayName:final.displayName,preferences:final.page,
    processID:ProcessInfo.processInfo.processIdentifier,originalNoteBytes:original,createdNoteID:createdID,
    taskID:task.id,createdPath:created.lastPathComponent,materialIDs:final.page.materials.map(\.id))
  try JSONEncoder().encode(expected).write(to:expectedURL,options:.atomic)
  defaults.synchronize();w.orderOut(nil)
  print("PRIVATE PROFILE SEED RESULT: \(count) passed; 0 failed")
}
