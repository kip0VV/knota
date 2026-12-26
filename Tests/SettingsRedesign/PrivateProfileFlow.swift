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
  guard let figure=find(id,root) as? ProfileFigureView,figure.accessibilityRole() == .staticText,
    !figure.acceptsFirstResponder,let value=figure.accessibilityValue() as? String else{return nil}
  return Int(value)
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
  let third=library.appendingPathComponent("Третья заметка QA.md"), fourth=library.appendingPathComponent("Четвёртая заметка QA.md")
  let board=library.appendingPathComponent("Доска QA.md")
  let extraRecent=(1...4).map{library.appendingPathComponent("Дополнительная запись QA \($0).md")}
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
    try "Третья тестовая заметка.".write(to:third,atomically:true,encoding:.utf8)
    _=try NoteLinkIdentity.ensure(for:third,root:library)
    // Deliberately legacy plain Markdown, with no identity assigned by fixture.
    try "Четвёртая обычная заметка без служебного ID.".write(to:fourth,atomically:true,encoding:.utf8)
    try NoteLinkIdentity.attachBoard(UUID(),to:"").write(to:board,atomically:true,encoding:.utf8)
    for (index,url) in extraRecent.enumerated(){
      try "Дополнительная вымышленная запись QA \(index).".write(to:url,atomically:true,encoding:.utf8)
      _=try NoteLinkIdentity.ensure(for:url,root:library)
    }
    let local=try registry.create(displayName:"Учебный профиль QA",avatar:"leaf.fill")
    _=try registry.attach(library:library,profileID:local.id,confirmed:true)
    let maps=ConnectionsMapStore(root:library)
    let map=try maps.create(name:"Синтетическая карта профиля")
    let session=try ConnectionsMapSession(root:library,mapID:map.id)
    let first=try session.add(noteID:originalNoteID,at:CGPoint(x:20,y:20))
    let next=try session.add(noteID:secondID,at:CGPoint(x:260,y:20))
    _=try session.connect(from:first,to:next)
    // Legacy user curation must survive the UI refinement unchanged, although
    // the profile must no longer render or offer its controls. Seed existing
    // exact references before launching this entirely synthetic library.
    let scope=try registry.pageLibraryScope(library:library,profileID:local.id)
    // attach() can change revision; always construct from latest persisted profile.
    var legacy=ProfilePageDraft(profile:try registry.load()!)
    // Deliberately outdated avatar choices: still stored, but the new fallback
    // must use a round first letter and the actual profile accent instead.
    legacy.preferences.avatarMode = .symbol
    legacy.preferences.avatarShape = .square
    legacy.preferences.avatarColor = "#D0B060"
    legacy.preferences.materials=[.init(libraryScope:scope,kind:.map,id:map.id),.init(libraryScope:scope,kind:.note,id:secondID)]
    _=try registry.savePage(legacy)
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
  func bitmap(_ image:NSImage)->NSBitmapImageRep {
    guard let data=image.tiffRepresentation,let rep=NSBitmapImageRep(data:data) else{fatalError("Missing actual native avatar bitmap")}
    return rep
  }
  func bitmapBytes(_ image:NSImage)->Data {
    let rep=bitmap(image)
    return Data(bytes:rep.bitmapData!,count:rep.bytesPerRow*rep.pixelsHigh)
  }
  @discardableResult func verifyLetterAvatar(_ id:String,_ name:String,in root:NSView,accent:String)->Data {
    guard let avatar=find(id,root) as? NSImageView,let image=avatar.image else{fatalError("Missing actual avatar "+id)}
    let initial=ProfilePageView.profileInitial(name)
    verified(avatar.accessibilityLabel()=="Аватар: "+initial,"Actual avatar exposes first nickname character: "+initial)
    let rep=bitmap(image)
    let corner=rep.colorAt(x:0,y:0)!,edge=rep.colorAt(x:rep.pixelsWide/2,y:max(2,rep.pixelsHigh/8))!
    let actual=edge.usingColorSpace(.sRGB)!
    let paletteAccent=ModernPalette.resolvedAccent(accent,dark:ModernPalette.dark,contrastEnhanced:ModernPalette.increasedContrast)
    // NSImage TIFF attaches a calibrated RGB profile; converting that raster
    // directly to sRGB does not match a raw NSColor numerically. Draw an
    // independent palette swatch through the SAME real color-managed path.
    let reference=NSImage(size:image.size,flipped:false){rect in paletteAccent.setFill();rect.fill();return true}
    let expectedRep=bitmap(reference)
    let expected=expectedRep.colorAt(x:expectedRep.pixelsWide/2,y:max(2,expectedRep.pixelsHigh/8))!.usingColorSpace(.sRGB)!
    verified(corner.alphaComponent<0.10 && edge.alphaComponent>0.95 &&
      abs(actual.redComponent-expected.redComponent)<0.025 && abs(actual.greenComponent-expected.greenComponent)<0.025 &&
      abs(actual.blueComponent-expected.blueComponent)<0.025,
      "Actual avatar raster is circular with transparent corner and resolved current profile accent, not old color/shape")
    return bitmapBytes(image)
  }

  if cold {
    let saved=try JSONDecoder().decode(ExpectedPrivateProfile.self,from:Data(contentsOf:expectedURL))
    let reloaded=try registry.load()
    verified(reloaded?.displayName==saved.displayName && reloaded?.page==saved.preferences && reloaded?.id==saved.profileID,
      "Cold profile retains saved identity, appearance, preferences and hidden legacy references")
    let persistedNote=library.appendingPathComponent(saved.createdPath)
    let persistedID=try NoteLinkIdentity.ensure(for:persistedNote,root:library)
    verified(persistedID==saved.createdNoteID && original==saved.originalNoteBytes,"Cold documents retain their stable identities and bytes")
    let profile=openProfile()
    // The test changes no profile-visible block controlling the aggregate
    // counters. Current persisted period contains today's synthetic actions.
    wait("Cold profile has one created, one edited and one unique completed task"){
      metric("profile.page.metric.created",in:profile)==1 && metric("profile.page.metric.edited",in:profile)==1 && metric("profile.page.metric.tasks",in:profile)==1
    }
    verified(strings(profile).contains{$0.contains(saved.displayName)},"Cold live page shows the renamed profile")
    verified(reloaded?.page.materials.map(\.id)==saved.materialIDs && saved.materialIDs.count==2,
      "Cold real curated order and stable references survive")
    let movedID=try NoteLinkIdentity.ensure(for:moved,root:library)
    let actualMapID=try ConnectionsMapStore(root:library).load().catalog.maps.first?.id
    verified(movedID==saved.materialIDs[1] && actualMapID==saved.materialIDs[0],
      "Cold original moved document and map still exist with the hidden reference identities")
    verified(find("profile.page.materials.add",profile)==nil && !strings(profile).contains("Мои материалы") &&
      !strings(profile).contains("Продолжить работу"),"Cold profile no longer renders legacy curation/recent-work block; new compact recent list is separate")
    output(host,"private-cold-page")
    defaults.removePersistentDomain(forName:domain);defaults.synchronize();w.orderOut(nil)
    print("PRIVATE PROFILE COLD RESULT: \(count) passed; 0 failed");return
  }
  func recentButtons(_ page:NSView)->[NSButton] {
    guard let section=find("profile.page.recent",page) else{return []}
    return views(section).compactMap{$0 as? NSButton}.filter{button in
      let id=button.identifier?.rawValue ?? button.accessibilityIdentifier()
      return id.hasPrefix("profile.page.recent.") && id != "profile.page.recent.all" && !button.isHiddenOrHasHiddenAncestor
    }
  }
  func completedButtons(_ page:NSView)->[NSButton] {
    guard let section=find("profile.page.completed",page) else{return []}
    return views(section).compactMap{$0 as? NSButton}.filter{button in
      (button.identifier?.rawValue ?? button.accessibilityIdentifier()).hasPrefix("profile.page.activity.") && !button.isHiddenOrHasHiddenAncestor
    }
  }
  // Actual nested scrolling and thin custom thumb use the same list views
  // as the running profile. Move the local viewport with the real thumb's
  // mouse handler, then focus/scroll the real target row into view.
  func listScroll(_ name:String,_ page:NSView)->OverlayThumbScrollView {
    guard let list=find("profile.page."+name+".scroll",page) as? OverlayThumbScrollView else{fatalError("Missing actual local \(name) scroll view")}
    return list
  }
  func verifyThumb(_ list:OverlayThumbScrollView,_ name:String){
    let clip=list.contentView
    verified(clip.documentRect.height>clip.bounds.height+1 && !list.overlayThumb.isHidden &&
      abs(list.overlayThumb.thumbRect.width-2.5)<0.01 && list.overlayThumb.isOpaque==false && !list.hasVerticalScroller &&
      abs(clip.frame.maxX-list.bounds.maxX)<=1,
      "Actual \(name) list overflows locally and draws only a 2.5pt transparent overlay thumb, no native track")
  }
  func inspectScrollAndReveal(_ button:NSButton,_ list:OverlayThumbScrollView,name:String,other:OverlayThumbScrollView?=nil){
    guard let document=list.documentView else{fatalError("Missing actual local list document")}
    // Bring the entire local viewport into the outer scrolling area first,
    // then verify that dragging its independent thumb does not move the
    // surrounding profile or the other list's own content position.
    _=list.scrollToVisible(list.bounds);spin(0.1)
    let clip=list.contentView
    let outer=list.enclosingScrollView
    let outerBefore=outer?.contentView.bounds.origin, otherBefore=other?.contentView.bounds.origin
    let target=button.convert(button.bounds,to:document)
    let scrollRange=clip.documentRect.height-clip.bounds.height
    verified(scrollRange>1,"Actual local list has real scrolling range: "+name)
    let minY=clip.documentRect.minY,maxY=minY+scrollRange
    clip.scroll(to:NSPoint(x:clip.bounds.minX,y:clip.isFlipped ? minY:maxY));list.reflectScrolledClipView(clip);spin()
    verifyThumb(list,name)
    let thumb=list.overlayThumb
    let before=clip.bounds.origin.y,thumbBefore=thumb.thumbRect.minY
    let startPoint=thumb.convert(NSPoint(x:thumb.thumbRect.midX,y:thumb.thumbRect.midY),to:nil)
    let endPoint=thumb.convert(NSPoint(x:thumb.thumbRect.midX,y:thumb.thumbRect.midY+thumb.bounds.height-thumb.thumbRect.height-4),to:nil)
    func event(_ type:NSEvent.EventType,_ location:NSPoint)->NSEvent {
      NSEvent.mouseEvent(with:type,location:location,modifierFlags:[],timestamp:0,windowNumber:w.windowNumber,
        context:nil,eventNumber:1,clickCount:1,pressure:1)!
    }
    thumb.mouseDown(with:event(.leftMouseDown,startPoint))
    thumb.mouseDragged(with:event(.leftMouseDragged,endPoint))
    thumb.mouseUp(with:event(.leftMouseUp,endPoint));spin()
    verified(abs(clip.bounds.origin.y-before)>1 && abs(thumb.thumbRect.minY-thumbBefore)>0.5,
      "Dragging the actual thin thumb moves its own clip and visible thumb position: "+name)
    verified(outer?.contentView.bounds.origin==outerBefore && other?.contentView.bounds.origin==otherBefore,
      "Local \(name) scrolling leaves the surrounding workspace and the other list stationary")
    // Ensure target isn't already fully in the current viewport: choose the
    // opposite real endpoint if needed, then ask AppKit to reveal its row.
    if list.documentVisibleRect.contains(target) {
      let opposite=abs(clip.bounds.minY-minY)<1 ? maxY:minY
      clip.scroll(to:NSPoint(x:clip.bounds.minX,y:opposite));list.reflectScrolledClipView(clip);spin()
    }
    let prior=clip.bounds.minY
    verified(!list.documentVisibleRect.contains(target),"Exact target row starts outside local visible viewport: "+name)
    _=button.scrollToVisible(button.bounds);list.reflectScrolledClipView(clip);spin()
    verified(list.documentVisibleRect.contains(target.insetBy(dx:0.5,dy:0.5)) && abs(clip.bounds.minY-prior)>0.5,
      "Native row scrolling reveals the exact previously hidden target: "+name)
    verified(w.makeFirstResponder(button) && w.firstResponder===button,"Real row retains keyboard focus inside independently scrolling list")
  }
  wait("Synthetic recent documents fully indexed with actual identity metadata"){
    app.indexedRoot==app.root && app.indexQueue.operationCount==0 && ([note,second,third,fourth,board]+extraRecent).allSatisfy{app.noteBodyCache[$0] != nil}
  }
  for url in extraRecent+[fourth,third,board,second,note] {app.openNote(url);spin(0.06)}
  let recentPage=openProfile()
  wait("Actual recent profile list immediately exposes all eight existing text-note visits"){
    recentButtons(recentPage).count==8 && find("profile.page.recent.all",recentPage)==nil
  }
  verified(recentButtons(recentPage).count<=10 && !strings(find("profile.page.recent",recentPage)!).contains{$0.contains("Доска QA")},
    "Recent list is capped at ten actual text notes and excludes pure Board, without All/Collapse")
  let fourthRows=recentButtons(recentPage).filter{($0.accessibilityLabel() ?? "").hasPrefix("Открыть Четвёртая заметка QA")}
  verified(fourthRows.count==1 && recentButtons(recentPage)[3]===fourthRows.first,
    "Fourth note action matches exact real fourth recent visit and its own AX label")
  guard let fourthButton=fourthRows.first else{fatalError("Missing actual fourth recent note action")}
  w.setContentSize(NSSize(width:1160,height:500));spin(0.3)
  let recentScroll=listScroll("recent",recentPage)
  inspectScrollAndReveal(fourthButton,recentScroll,name:"recent")
  output(host,"private-recent-scroll")
  fourthButton.performClick(nil);spin()
  wait("Actual fourth recent legacy note action opens exact existing URL after local scrolling"){!ws.isPersonalProfileVisible && app.currentURL==fourth}
  w.setContentSize(NSSize(width:1160,height:760));app.openNote(note);spin()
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
    metric("profile.page.metric.created",in:profile)==0 && metric("profile.page.metric.edited",in:profile)==0 && metric("profile.page.metric.tasks",in:profile)==0
  }
  let heroName=find("profile.page.name",profile) as! NSTextField
  let titleFont=heroName.font!
  let singleWidth=(heroName.stringValue as NSString).size(withAttributes:[.font:titleFont]).width
  let lineHeight=NSLayoutManager().defaultLineHeight(for:titleFont)
  print("PROFILE HERO GEOMETRY",heroName.bounds,"single width",singleWidth,"line height",lineHeight)
  verified(heroName.bounds.width>=singleWidth-1 && heroName.bounds.height<2*lineHeight,
    "Short profile name fits on one line next to avatar in actual wide workspace")
  verified(find("profile.page.materials.add",profile)==nil && !strings(profile).contains("Мои материалы") &&
    !strings(profile).contains("Продолжить работу"),"Legacy stored curation is not rendered as a profile section or action")
  let visualLabels=views(profile).compactMap{$0 as? NSTextField}.filter{!$0.isHiddenOrHasHiddenAncestor}.map(\.stringValue)
  verified(!visualLabels.contains("Локальный профиль") && !visualLabels.contains("Обзор деятельности") && !visualLabels.contains("Период"),
    "First profile screen omits redundant visible status, section heading and separate period row")
  let originalIdentity=try registry.load()!
  let originalLetter=verifyLetterAvatar("profile.page.avatar",originalIdentity.displayName,in:profile,accent:originalIdentity.accent)
  var sameFirstLetter=originalIdentity
  sameFirstLetter.displayName="Условный другой ник"
  sameFirstLetter.avatar="book.closed.fill"
  var changedLegacy=sameFirstLetter.page;changedLegacy.avatarMode = .initials;changedLegacy.avatarShape = .roundedSquare;changedLegacy.avatarColor="#AA00FF"
  sameFirstLetter.pagePreferences=changedLegacy
  let originalDrawing=bitmapBytes(ProfilePageView.avatarImage(profile:originalIdentity,photoData:nil,size:64))
  let sameDrawing=bitmapBytes(ProfilePageView.avatarImage(profile:sameFirstLetter,photoData:nil,size:64))
  verified(ProfilePageView.profileInitial("  Учебный профиль QA")=="У" && originalDrawing==sameDrawing,
    "Production avatar raster depends on first nickname letter and current accent, not remaining words, older symbol, shape or stored color")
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
  // Existing imported note is now genuinely edited through the common native
  // editor and writer. Two saves on one day yield one edited identity; same-
  // day edits of the newly created note above do not double count it.
  app.openNote(second);spin()
  if app.mode.selectedSegment != 0 {click("noteReadingToggle",host)}
  let editedID=try NoteLinkIdentity.ensure(for:second,root:library)
  for index in 0..<2 {
    app.editor.insertText("\nРеальная правка QA \(index)",replacementRange:NSRange(location:(app.editor.string as NSString).length,length:0))
    verified(app.dirty && app.saveCurrent(preservingExistingFile:true),"Actual preexisting note substantive save")
  }
  app.openNote(created);spin()
  try "Импорт извне, не новое действие пользователя.".write(to:library.appendingPathComponent("Импорт QA.md"),atomically:true,encoding:.utf8)
  app.refreshTree();spin()
  profile=openProfile()
  wait("Actual same-day created and distinct edited counts exclude repeated saves and imports"){
    metric("profile.page.metric.created",in:profile)==1 && metric("profile.page.metric.edited",in:profile)==1 && metric("profile.page.metric.tasks",in:profile)==0
  }
  verified(find("profile.page.completed",profile)==nil && !strings(profile).contains("За выбранный период завершённых задач нет."),
    "Empty completed list takes no space on the compact profile")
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
    metric("profile.page.metric.tasks",in:profile)==1 && metric("profile.page.metric.created",in:profile)==1 && metric("profile.page.metric.edited",in:profile)==1
  }
  verified(find("profile.page.period",profile,visible:false)==nil &&
    !strings(profile).contains(where:{$0.hasPrefix("Учёт с") || $0=="нет активности" || $0=="до начала учёта"}),
    "Annual activity has no period picker, tracking caption or permanent legend")
  wait("Annual view contains actual current authored/completed identities"){
    metric("profile.page.metric.created",in:profile)==1 && metric("profile.page.metric.tasks",in:profile)==1
  }
  let actualProfileID=try registry.load()!.id
  let activity=ProfileActivityStore(library:library,profileID:actualProfileID)
  let journal=try activity.snapshot(completedTaskIDs:[task.id])
  verified(journal.created.map(\.id)==[createdID] && journal.edited.map(\.id)==[editedID] &&
    journal.completed.map(\.id)==[task.id],"Actual period totals use exact created, edited and task IDs, no same-day duplicates")
  let createdEvent=journal.created[0],editedEvent=journal.edited[0],completedEvent=journal.completed[0]
  let day=createdEvent.day
  let summary=journal.daySummary(for:day)
  verified(summary.total==3 && Set(summary.entries.map(\.id))==Set([createdID,editedID,task.id]),
    "Actual one-day intensity is sum of unique created, edited and completed identities")
  for (id,caption) in [("created","Создано заметок"),("edited","Изменено заметок"),("tasks","Выполнено задач")] {
    guard let figure=find("profile.page.metric."+id,profile) as? ProfileFigureView else{fatalError("Missing static annual figure "+id)}
    verified(figure.accessibilityRole() == .staticText && figure.accessibilityLabel()==caption && !figure.acceptsFirstResponder &&
      figure.accessibilityValue() as? String == "1" && !views(figure).contains(where:{$0 is NSButton}),
      "Annual count is an accessible static figure, not a clickable annual list: "+caption)
  }
  verified(!views(profile).contains{($0.identifier?.rawValue ?? "").hasPrefix("profile.page.metric.event.")},"No annual metric list action exists; real day details remain separate")
  guard let heatmap=find("profile.page.heatmap",profile) as? ProfileHeatmapView,let dayCell=find("profile.page.day."+day,profile) as? NSButton else{fatalError("Missing real activity grid and today's cell")}
  let gridBounds=heatmap.convert(heatmap.bounds,to:host)
  verified(host.bounds.contains(gridBounds) && gridBounds.height<=220,
    "Actual compact activity grid appears on the first wide screen without scrolling")
  verified(find("profile.page.day.tooltip",profile)==nil && !strings(profile).contains("Выберите день"),
    "No permanent day instruction row or tooltip before hover/focus")
  wait("Calendar's real movement debounce settles before pointer inspection"){!heatmap.hoverSuppressed}
  func hoverDay(_ cell:NSButton){
    let hover=NSEvent.mouseEvent(with:.mouseMoved,location:cell.convert(NSPoint(x:cell.bounds.midX,y:cell.bounds.midY),to:nil),
      modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:w.windowNumber,context:nil,eventNumber:1,clickCount:0,pressure:0)!
    heatmap.mouseMoved(with:hover);spin()
  }
  hoverDay(dayCell)
  verified(heatmap.hoveredDayKey==day,"One viewport tracker recognizes the actual cell under the mouse")
  wait("Actual day hover presents a compact contextual tooltip"){
    find("profile.page.day.tooltip",profile) != nil || NSApp.windows.filter(\.isVisible).compactMap(\.contentView).contains{find("profile.page.day.tooltip",$0) != nil}
  }
  let tip=find("profile.page.day.tooltip",profile) ?? NSApp.windows.filter(\.isVisible).compactMap(\.contentView).compactMap{find("profile.page.day.tooltip",$0)}.first!
  let tipText=strings(tip).joined(separator:" ").lowercased()
  verified(tipText.contains("3 действия") && !tipText.contains("создан") &&
    !tipText.contains("измен") && !tipText.contains("выполн") && tip.bounds.height<=26,
    "Hover tooltip is a compact date/count bubble; exact categories remain accessible")
  let exit=NSEvent.enterExitEvent(with:.mouseExited,location:.zero,modifierFlags:[],timestamp:0,windowNumber:w.windowNumber,
    context:nil,eventNumber:2,trackingNumber:1,userData:nil)!
  let adjacentDay=ProfileActivityStore.day(Calendar.current.date(byAdding:.day,value:-1,to:createdEvent.date)!)
  guard let adjacent=find("profile.page.day."+adjacentDay,profile) as? NSButton else{fatalError("Missing adjacent actual calendar cell")}
  hoverDay(adjacent)
  verified(heatmap.hoveredDayKey==adjacentDay,"Pointer movement replaces the previous hovered day without needing a mouse-exit from each button")
  heatmap.mouseExited(with:exit);spin()
  verified(heatmap.hoveredDayKey==nil && find("profile.page.day.tooltip",profile)==nil,"Leaving the viewport clears the only pointer outline and tooltip")
  let description=(dayCell.accessibilityLabel() ?? "").lowercased()
  let help=(dayCell.accessibilityHelp() ?? "").lowercased()
  verified(description.contains("создан") && description.contains("измен") && description.contains("выполн") &&
    help.contains("создан") && help.contains("измен") && help.contains("выполн") && dayCell.toolTip==nil,
    "Actual day exposes exact activity through AX label/help and avoids duplicate native tooltip over contextual bubble")
  let cells=views(heatmap).compactMap{$0 as? NSButton}.filter{$0.identifier?.rawValue.hasPrefix("profile.page.day.")==true}
  verified(cells.count==365 && cells.allSatisfy{abs($0.bounds.width-14)<1 && abs($0.bounds.height-14)<1},
    "Real annual activity grid retains exactly 365 uniform 14pt day squares")
  if let scroll=heatmap as? OverlayThumbScrollView, let doc=scroll.documentView {
    let thumb=scroll.horizontalOverlayThumb
    let overflow=doc.bounds.width>scroll.contentView.bounds.width+0.5
    verified(!scroll.hasHorizontalScroller && thumb.superview===scroll && !thumb.isOpaque &&
      (overflow ? (!thumb.isHidden && abs(thumb.thumbRect.height-2.5)<0.01):thumb.isHidden) &&
      scroll.documentVisibleRect.intersects(dayCell.convert(dayCell.bounds,to:doc)),
      "Annual calendar uses a thin trackless horizontal accent thumb and starts at today's visible cell")
  } else {verified(false,"Annual calendar is a real horizontally scrollable native view")}
  let rows=Set(cells.map{Int(round($0.convert($0.bounds,to:heatmap).midY))})
  verified(rows.count==7,"Actual heatmap arranges days in exactly seven rows")
  // Guarantee a genuinely wide profile independent of the usual library
  // width. The full-year condition is evaluated with >=850pt available.
  ws.setSidebarVisible(false);spin(0.25)
  let expandedProfile=find("profile.page",host)!,expandedGrid=find("profile.page.heatmap",expandedProfile)!
  let yearCells=views(expandedGrid).compactMap{$0 as? NSButton}.filter{$0.identifier?.rawValue.hasPrefix("profile.page.day.")==true}
  verified(expandedProfile.bounds.width>=850 && yearCells.count==365 &&
    yearCells.allSatisfy{abs($0.bounds.width-14)<1 && abs($0.bounds.height-14)<1},
    "Wide profile preserves all 365 days at exactly the same readable size")
  ws.setSidebarVisible(true);spin(0.25)
  profile=find("profile.page",host)!
  guard let currentDayCell=find("profile.page.day."+day,profile) as? NSButton else{fatalError("Missing today's cell after library restoration")}
  // Drive the real native cell keyboard handlers, including the accessible
  // before-tracking explanation. Do not select a model index directly.
  let previousDate=Calendar.current.date(byAdding:.day,value:-7,to:createdEvent.date)!
  let previousDay=ProfileActivityStore.day(previousDate)
  guard let previousCell=find("profile.page.day."+previousDay,profile) as? NSButton else{fatalError("Missing previous week cell")}
  func cellKey(_ code:UInt16,_ characters:String,_ control:NSButton){
    let event=NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,
      windowNumber:w.windowNumber,context:nil,characters:characters,charactersIgnoringModifiers:characters,isARepeat:false,keyCode:code)!
    control.keyDown(with:event);spin()
  }
  verified(w.makeFirstResponder(currentDayCell),"Actual activity day accepts keyboard focus")
  cellKey(123,"\u{F702}",currentDayCell)
  verified(w.firstResponder===previousCell && (previousCell.accessibilityLabel() ?? "").contains("До начала учёта"),
    "Left moves a real week, before-tracking day explicitly has unknown history")
  cellKey(124,"\u{F703}",previousCell)
  verified(w.firstResponder===currentDayCell,"Right returns to the original real day")
  cellKey(36,"\r",currentDayCell)
  let dayEvent="profile.page.day.event."+createdEvent.eventID.uuidString
  let editEvent="profile.page.day.event."+editedEvent.eventID.uuidString
  let taskEvent="profile.page.day.event."+completedEvent.eventID.uuidString
  wait("Selected cell reveals grouped exact day actions"){
    find("profile.page.day.detail",profile) != nil && find(dayEvent,profile) != nil && find(editEvent,profile) != nil && find(taskEvent,profile) != nil
  }
  let detail=find("profile.page.day.detail",profile)!
  let details=strings(detail).joined(separator:" ").lowercased()
  verified(!details.contains("отметка снята") && !details.contains("событие зарегистрировано") &&
    views(detail).filter{$0.identifier?.rawValue==dayEvent}.count==1 && views(detail).filter{$0.identifier?.rawValue==editEvent}.count==1,
    "Day detail shows one row per credited note/action, not raw autosaves or task reopen events")
  let dayRow=find(dayEvent,profile)!
  _=dayRow.scrollToVisible(dayRow.bounds);spin()
  output(host,"private-calendar-day")
  click(dayEvent,host)
  wait("Grouped day event opens exact recorded note"){!ws.isPersonalProfileVisible && app.currentURL==created}
  profile=openProfile()
  wait("Actual profile loaded for edit"){
    metric("profile.page.metric.created",in:profile)==1 && metric("profile.page.metric.edited",in:profile)==1
  }
  // Populate eleven actual completed tasks to verify separate scrolls and
  // the ten-entry cap, while the actual metric remains eleven; remove disposable extras
  // afterward so cold expected metrics remain the one original task.
  back()
  let extras=(1...10).map{DayPlanTask(day:task.day,text:"Дополнительное выполненное дело QA \($0)")}
  for extra in extras {verified(model.add(extra) && model.setCompleted(true,id:extra.id),"Real additional completed synthetic task")}
  profile=openProfile()
  wait("Actual profile immediately contains up to ten available recent/completed list rows"){
    recentButtons(profile).count>=4 && recentButtons(profile).count<=10 && completedButtons(profile).count==10 &&
      find("profile.page.completed.all",profile)==nil && find("profile.page.recent.all",profile)==nil &&
      metric("profile.page.metric.tasks",in:profile)==11
  }
  let summaryView=find("profile.page.summary",profile)!,recentColumn=find("profile.page.recent",profile)!,doneColumn=find("profile.page.completed",profile)!
  let recentWide=recentColumn.convert(recentColumn.bounds,to:summaryView),doneWide=doneColumn.convert(doneColumn.bounds,to:summaryView)
  verified(recentWide.maxX<=doneWide.minX+1 && abs(recentWide.maxY-doneWide.maxY)<8 ||
    recentWide.maxX<=doneWide.minX+1 && abs(recentWide.minY-doneWide.minY)<8,
    "Actual wide recent and completed groups sit SIDE BY SIDE on one baseline")
  let gridView=find("profile.page.heatmap",profile)!
  let gridFrame=gridView.convert(gridView.bounds,to:profile), summaryFrame=summaryView.convert(summaryView.bounds,to:profile)
  verified(summaryFrame.minY-gridFrame.maxY>=ModernSpacing.md-1 && recentButtons(profile).allSatisfy{$0.bounds.height>=ModernSpacing.compactControl-1} && completedButtons(profile).allSatisfy{$0.bounds.height>=ModernSpacing.compactControl-1},
    "Actual profile uses breathing room between heatmap and summary with comfortable row heights")
  output(host,"private-two-columns")
  w.setContentSize(NSSize(width:640,height:430));spin(0.3)
  let narrowSummary=find("profile.page.summary",profile)!,narrowRecent=find("profile.page.recent",profile)!,narrowDone=find("profile.page.completed",profile)!
  let a=narrowRecent.convert(narrowRecent.bounds,to:narrowSummary),b=narrowDone.convert(narrowDone.bounds,to:narrowSummary)
  verified(abs(a.minX-b.minX)<8 && !a.intersects(b),"Actual narrow recent/completed groups stack vertically without overlap")
  output(host,"private-stacked-lists")
  w.setContentSize(NSSize(width:1160,height:500));spin(0.3)
  let expanded=try activity.snapshot(completedTaskIDs:Set([task.id]+extras.map(\.id)))
  verified(expanded.completed.count==11,"Journal exposes eleven actual tasks independent of capped list presentation")
  let exactExtra=expanded.completed[3]
  let expectedFourth="profile.page.activity."+exactExtra.eventID.uuidString
  let taskRow=completedButtons(profile)[3]
  verified((taskRow.identifier?.rawValue ?? taskRow.accessibilityIdentifier())==expectedFourth,
    "Displayed fourth completed row is the exact fourth credited current task, no artificial collapse")
  let doneScroll=listScroll("completed",profile),otherScroll=listScroll("recent",profile)
  inspectScrollAndReveal(taskRow,doneScroll,name:"completed",other:otherScroll)
  output(host,"private-task-scroll")
  let taskReturn=NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:[],timestamp:0,windowNumber:w.windowNumber,
    context:nil,characters:"\r",charactersIgnoringModifiers:"\r",isARepeat:false,keyCode:36)!
  taskRow.keyDown(with:taskReturn);spin()
  wait("Actual fourth completed row opens exact real DayPlan task highlight after local scrolling and keyboard Return"){
    !ws.isPersonalProfileVisible && model.profileReveal?.id==exactExtra.id
  }
  w.setContentSize(NSSize(width:1160,height:760));spin()
  for extra in extras {model.remove(extra)}
  app.openNote(created);spin()
  profile=openProfile()
  wait("Removing disposable completed tasks does not leave inflated profile totals"){
    metric("profile.page.metric.tasks",in:profile)==1 && completedButtons(profile).count==1
  }
  // The main edit route previews drafts; save is the only persistent
  // boundary. Cancellation must leave the entire profile record unchanged.
  let before=try registry.load()!
  click("profile.page.edit",host)
  let editor=find("profile.edit",host)!
  let nameInput=find("profile.edit.name",editor) as! NSTextField
  let bioInput=find("profile.edit.bio",editor) as! NSTextField
  verified(nameInput.currentEditor()==nil && bioInput.currentEditor()==nil && w.firstResponder !== nameInput && w.firstResponder !== bioInput,
    "Opening the actual profile editor does not focus or select the name or bio")
  // Explicit native focus remains possible; only accidental entry focus was removed.
  verified(w.makeFirstResponder(nameInput) && nameInput.currentEditor() != nil,"User-chosen focus still opens the native name field editor")
  profileText("profile.edit.name","Несохранённый черновик QA",in:editor)
  profileText("profile.edit.bio","Несохранённое описание QA",in:editor)
  let draftLetter=verifyLetterAvatar("profile.edit.avatar","Несохранённый черновик QA",in:editor,accent:before.accent)
  verified(draftLetter != originalLetter,"Actual draft nickname change updates rendered first letter before saving")
  let completionVisibility=find("profile.edit.block.completed",editor) as! NSSwitch
  completionVisibility.state = .off
  verified(NSApp.sendAction(completionVisibility.action!,to:completionVisibility.target,from:completionVisibility),
    "Actual compact completed-list visibility switch updates only draft")
  spin()
  verified(try registry.load()==before,"Live identity and visibility draft has not written the registry")
  click("profile.edit.cancel",host)
  verified(try registry.load()==before && find("profile.edit",host)==nil,"Cancel discards entire actual edit draft")
  verified(verifyLetterAvatar("profile.page.avatar",before.displayName,in:profile,accent:before.accent)==originalLetter,
    "Cancel returns real avatar to prior first-letter raster")
  click("profile.page.edit",host)
  let actualEdit=find("profile.edit",host)!
  profileText("profile.edit.name","Обновлённый учебный профиль QA",in:actualEdit)
  profileText("profile.edit.bio","Описание для проверки сохранения.",in:actualEdit)
  verified(["mode","symbol","shape","color"].allSatisfy{find("profile.edit.avatar."+$0,actualEdit)==nil},
    "Actual editor has no legacy avatar type/symbol/shape/color selectors")
  verified(find("profile.edit.period",actualEdit)==nil,"Compact edit does not duplicate the separate period selector")
  let finalDraftLetter=verifyLetterAvatar("profile.edit.avatar","Обновлённый учебный профиль QA",in:actualEdit,accent:before.accent)
  verified(finalDraftLetter != originalLetter && find("profile.edit.photo.choose",actualEdit) is NSButton &&
    find("profile.edit.photo.remove",actualEdit)==nil,"Actual round-letter draft offers Choose photo only when no photo exists")
  let blockIDs=Set(views(actualEdit).compactMap{$0.identifier?.rawValue}.filter{$0.hasPrefix("profile.edit.block.")})
  verified(find("profile.edit.materials.add",host)==nil && blockIDs==Set(["profile.edit.block.overview","profile.edit.block.completed"]),
    "Actual profile editor exposes exactly two useful visibility switches, no removed curation/recent controls")
  let mapID=before.page.materials[0].id,secondID=before.page.materials[1].id
  verified(secondID==editedID,"Legacy note reference uses unchanged edited-document ID")
  verified(try registry.load()!.page.materials==before.page.materials,
    "Editing unrelated identity and appearance leaves old curation references unsaved and intact")
  output(host,"private-edit")
  click("profile.edit.save",host)
  let savedProfile=try registry.load()!
  verified(savedProfile.id==before.id && savedProfile.displayName=="Обновлённый учебный профиль QA" &&
    savedProfile.page.bio=="Описание для проверки сохранения." && savedProfile.page.avatarMode == before.page.avatarMode &&
    savedProfile.page.period == before.page.period && savedProfile.page.avatarShape == before.page.avatarShape &&
    savedProfile.page.avatarColor == before.page.avatarColor && savedProfile.avatar==before.avatar,
    "Actual Save changes same identity/name/bio but preserves hidden previous avatar metadata and period")
  verified(savedProfile.page.materials==before.page.materials && fm.fileExists(atPath:note.path) && fm.fileExists(atPath:second.path),
    "Actual identity edit retains the removed feature's exact legacy references and original documents bit-for-bit")
  profile=find("profile.page",host)!
  verified(verifyLetterAvatar("profile.page.avatar",savedProfile.displayName,in:profile,accent:savedProfile.accent)==finalDraftLetter,
    "Saved real fallback avatar matches the first-letter preview in inline editor")
  verified(strings(profile).contains{$0.contains(savedProfile.displayName)} &&
    (find("libraryProfile",host)?.accessibilityLabel() ?? "").contains(savedProfile.displayName),
    "Live page and Library footer reflect same saved name")
  // Legacy curation is hidden, not destroyed. Existing map/note UUIDs and the
  // metadata remain recoverable after external rename/move. The map and
  // normal library route, not a removed profile feature, still open the note.
  back()
  try fm.createDirectory(at:moved.deletingLastPathComponent(),withIntermediateDirectories:true)
  try fm.moveItem(at:second,to:moved)
  app.refreshTree()
  wait("External fixture move indexed by its exact identity"){app.findNode(moved,in:app.allNotes)?.noteID==secondID}
  verified(app.openMaterialNote(secondID,library:library) && app.currentURL==moved,
    "Existing note identity still resolves through the ordinary graph/material route")
  app.openNote(created);spin()
  profile=openProfile()
  verified(find("profile.page.material."+secondID.uuidString,profile)==nil &&
    !strings(profile).contains("Мои материалы"),"Renaming an old curated note cannot revive removed profile UI")
  let stillSavedIDs=try registry.load()!.page.materials.map(\.id)
  let savedMap=try ConnectionsMapStore(root:library).load().catalog.maps.first?.id
  verified(stillSavedIDs==[mapID,secondID] && savedMap==mapID && app.currentURL==created,
    "Hidden references preserve exact identity and original graph after rename/move")
  click("profile.page.account",host)
  wait("Real Account opens in actual settings"){
    ws.isSettingsVisible && (app.settingsController?.workspaceTabs?.selectedTabViewItem?.identifier as? String)=="Профиль"
  }
  verified(app.settingsController?.workspaceTabs?.selectedTabViewItem?.label=="Учётная запись" &&
    strings(host).contains{$0.contains(savedProfile.displayName)},"Account shows same profile and local identity")
  let accountLabels=strings(host)
  verified(!accountLabels.contains("Статус") && !accountLabels.contains("Защита интерфейса") &&
    !accountLabels.contains("Локальный профиль") && !accountLabels.contains("Имя и аватар") &&
    !accountLabels.contains("О себе") && !accountLabels.contains("Мой профиль") &&
    accountLabels.contains("Блокировка приложения"),"Account has one identity row and compact lock heading, without redundant profile/status labels")
  let privacy=accountLabels.filter{$0.localizedCaseInsensitiveContains("не шифру")}
  verified(!privacy.isEmpty,"Essential non-encryption limitation remains available on actual Account page")
  guard let accountIdentity=find("settings.account.openPage",host) as? SettingsProfileRow,
    let identityParent=accountIdentity.superview else{fatalError("Missing single native account identity button")}
  verified(find("settings.account.editBio",host)==nil && find("settings.account.edit",host)==nil &&
    accountIdentity.isEnabled && accountIdentity.avatarView.image != nil &&
    accountIdentity.nameField.stringValue==savedProfile.displayName && accountIdentity.bioField.stringValue==savedProfile.page.bio,
    "Single actual identity button presents the saved avatar, name and bio, without competing edit actions")
  let accountAvatar=accountIdentity.avatarView.convert(accountIdentity.avatarView.bounds,to:accountIdentity)
  let accountName=accountIdentity.nameField.convert(accountIdentity.nameField.bounds,to:accountIdentity)
  let accountBio=accountIdentity.bioField.convert(accountIdentity.bioField.bounds,to:accountIdentity)
  verified(abs(accountAvatar.minX-accountIdentity.bounds.minX)<=1 && accountName.minX-accountAvatar.maxX>=ModernSpacing.sm &&
    abs(accountName.minX-accountBio.minX)<=1 && !accountAvatar.intersects(accountName),
    "Identity content is aligned at the left of the actual full-width clickable row")
  for point in [NSPoint(x:accountAvatar.midX,y:accountAvatar.midY), NSPoint(x:accountName.midX,y:accountName.midY),
                NSPoint(x:accountIdentity.bounds.maxX-ModernSpacing.xs,y:accountIdentity.bounds.midY)] {
    verified(accountIdentity.hitTest(accountIdentity.convert(point,to:identityParent))===accountIdentity,
      "Avatar, caption and trailing area all hit the same native identity button")
  }
  output(host,"private-account")
  click("settings.account.openPage",host)
  wait("One Account identity action opens the actual same personal profile"){!ws.isSettingsVisible && find("profile.page",host) != nil}
  click("profile.page.edit",host)
  wait("Account to personal page exposes the same nonmodal bio and identity editor"){
    find("profile.edit.bio",host) != nil && find("profile.edit.name",host) != nil && NSApp.modalWindow==nil
  }
  click("profile.edit.cancel",host)
  wait("Shared editor Cancel returns to profile"){find("profile.page",host) != nil}
  verified(try registry.load()==savedProfile,"Cancellation through the single identity route leaves the actual saved profile unchanged")
  click("profile.page.account",host)
  wait("Account available again"){ws.isSettingsVisible && (app.settingsController?.workspaceTabs?.selectedTabViewItem?.identifier as? String)=="Профиль"}
  let protection=find("settings.account.protectionToggle",host) as! NSSwitch
  verified(protection.isEnabled && protection.state == .off && find("settings.account.lockTimeout",host)==nil &&
    find("settings.profile.lockNow",host)==nil,"Actual local protection off hides dependent timeout and manual lock rows")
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
    app.localProfileLockEnabled && (find("settings.account.lockTimeout",host) as? ModernPopUpButton)?.isEnabled==true &&
    (find("settings.account.lockNowButton",host) as? NSButton)?.isEnabled==true}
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
  click("settings.section.Оформление",host)
  let beforeLockStyle=defaults.data(forKey:"editorStyle")
  click("settings.appearance.editNoteFont",host)
  wait("Actual application-owned font draft is an attached sheet before locking"){w.attachedSheet?.identifier?.rawValue=="settings.fontPicker"}
  let picker=w.attachedSheet!,pickerRoot=picker.contentView!
  let draftSize=find("settings.fontPicker.size",pickerRoot) as! NSTextField
  draftSize.stringValue="21";draftSize.delegate?.controlTextDidChange?(Notification(name:NSControl.textDidChangeNotification,object:draftSize));spin()
  verified(defaults.data(forKey:"editorStyle")==beforeLockStyle,"Unapplied native font draft has not written the style before lock")
  app.lockLocalProfile() // Same actual lock selector as the footer/menu action; no new OS authentication.
  wait("Real lock cancels attached appearance draft and hides every private window"){app.profileAccessBlocked && w.attachedSheet==nil && !picker.isVisible && !w.isVisible && app.profileLockWindow?.isVisible==true}
  verified(defaults.data(forKey:"editorStyle")==beforeLockStyle && NSApp.windows.filter(\.isVisible).compactMap(\.contentView).allSatisfy{find("settings.fontPicker.root",$0)==nil && find("profile.page",$0)==nil},
    "Lock discards the unapplied font draft without allowing a visible private sheet or persisting any change")
  app.profileLockButton!.performClick(nil);spin()
  wait("Unlock restores the original Settings context without reopening a discarded appearance draft"){!app.profileAccessBlocked && w.isVisible && ws.isSettingsVisible && w.attachedSheet==nil}
  click("settings.section.Профиль",host)
  wait("Account controls return after appearance-sheet lock"){protection.isEnabled && protection.state == .on}
  setProtection(false)
  wait("Disable through Account restores compact hidden dependent rows"){
    protection.isEnabled && protection.state == .off && find("settings.account.lockTimeout",host)==nil && find("settings.profile.lockNow",host)==nil
  }
  let disabled=try registry.load()!
  verified(!disabled.lockEnabled && disabled.autoLockMinutes==5,"Disabling protection preserves chosen timeout for later use")
  click("settings.account.openPage",host)
  wait("Actual Account identity row returns to private page"){!ws.isSettingsVisible && find("profile.page",host) != nil}
  profile=find("profile.page",host)!
  output(host,"private-final")
  // Capture the same saved profile in a minimum-size window, then change
  // the actual theme through settings and test the profile/editor again.
  func checkProfileGeometry(_ page:NSView) {
    page.layoutSubtreeIfNeeded()
    guard let anchor=find("profile.page.name",page) ?? find("profile.edit.name",page),
      let outer=anchor.enclosingScrollView as? OverlayThumbScrollView else{fatalError("Missing actual profile outer overlay scroll")}
    outer.tile();outer.reflectScrolledClipView(outer.contentView)
    let outerRange=outer.contentView.documentRect.height-outer.contentView.bounds.height
    verified(!outer.hasVerticalScroller && outer.overlayThumb.superview===outer && !outer.overlayThumb.isOpaque &&
      abs(outer.contentView.frame.maxX-outer.bounds.maxX)<=1 &&
      (outerRange>0.5 ? (!outer.overlayThumb.isHidden && abs(outer.overlayThumb.thumbRect.width-2.5)<0.01):outer.overlayThumb.isHidden),
      "Actual full profile/editor scroll surface also uses thin accent overlay without native gutter")
    for row in views(page).compactMap({$0 as? SettingsFormRow}) where !row.isHiddenOrHasHiddenAncestor && !row.controls.isEmpty {
      let label=row.titleField.convert(row.titleField.bounds,to:row), controls=row.controlContainer.convert(row.controlContainer.bounds,to:row)
      verified(!label.intersects(controls) && row.bounds.contains(controls.insetBy(dx:0.5,dy:0.5)),
        "Actual profile row remains readable at its current width: "+row.titleField.stringValue)
      if !row.isStacked {
        verified(abs(controls.minX-row.controlColumnLeadingX)<=1.1,"Profile action uses compact shared control column: "+row.titleField.stringValue)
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
  checkProfileGeometry(profile)
  if let compactGrid=find("profile.page.heatmap",profile) {
    let compactCells=views(compactGrid).compactMap{$0 as? NSButton}.filter{$0.identifier?.rawValue.hasPrefix("profile.page.day.")==true}
    verified(compactCells.count==365 && compactCells.allSatisfy{abs($0.bounds.width-14)<1 && abs($0.bounds.height-14)<1},
      "Narrow activity grid retains all 365 readable cells rather than scaling them away")
    if let scroll=compactGrid as? OverlayThumbScrollView, let doc=scroll.documentView {
      let thumb=scroll.horizontalOverlayThumb
      verified(!scroll.hasHorizontalScroller && !thumb.isHidden && !thumb.isOpaque && abs(thumb.thumbRect.height-2.5)<0.01 &&
        doc.bounds.width>scroll.contentView.bounds.width,
        "Narrow annual calendar scrolls horizontally on the same thin accent thumb instead of dropping days")
    } else {verified(false,"Narrow calendar contains a native scroller")}
  } else {verified(false,"Actual narrow heatmap remains present")}
  output(host,"private-dark-narrow")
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
  // All photo operations below use a generated two-colour PNG in this
  // guarded fixture. The real chooser is opened and cancelled; its normal
  // successful-OK async import handler then receives that synthetic URL.
  let beforePhoto=try registry.load()!
  let sourceURL=fixture.appendingPathComponent("SyntheticAvatar.png")
  let sourceBitmap=NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:64,pixelsHigh:64,bitsPerSample:8,
    samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0)!
  for y in 0..<64 {for x in 0..<64 {sourceBitmap.setColor(x<32 ? .systemTeal:.systemOrange,atX:x,y:y)}}
  let sourceBytes=sourceBitmap.representation(using:.png,properties:[:])!
  try sourceBytes.write(to:sourceURL,options:.atomic)
  click("profile.page.edit",host)
  ws.personalProfilePage!.photoPickerDirectoryURL=fixture
  // Bring the real AppKit window forward immediately before using the remote
  // native open/save-panel service. Start in the already created synthetic
  // directory, never in a remembered user location.
  NSApp.activate(ignoringOtherApps:true);w.makeKeyAndOrderFront(nil)
  if ProcessInfo.processInfo.environment["KNOTA_QA_LAUNCH_TOKEN"] != nil {
    qaRequestPanelForeground(w,label:"PHOTO CHOOSER")
  } else {spin(0.3)}
  let chooserStarted=Date()
  print("PHOTO CHOOSER BEGIN active=\(NSApp.isActive) key=\(w.isKeyWindow) initialDirectory=\(fixture.path)")
  click("profile.edit.photo.choose",host)
  print("PHOTO CHOOSER ACTION RETURNED after \(Date().timeIntervalSince(chooserStarted))s attached=\(String(describing:w.attachedSheet?.className)) windows=\(NSApp.windows.map{($0.className,$0.isVisible)})")
  wait("Actual Choose photo opens the native image file chooser sheet",timeout:20){w.attachedSheet is NSOpenPanel}
  let chooser=w.attachedSheet as! NSOpenPanel
  verified(chooser.sheetParent===w && chooser.isVisible,"Actual native image chooser is visible and attached to the correct profile window")
  verified(chooser.canChooseFiles && !chooser.canChooseDirectories && !chooser.allowsMultipleSelection,
    "Actual chooser accepts a single file, not folder or multiple photos")
  chooser.cancel(nil);spin()
  wait("Cancellation closes actual photo chooser"){w.attachedSheet==nil}
  verified(try registry.load()==beforePhoto && find("profile.edit.photo.remove",host)==nil,
    "Actual file panel Cancel leaves prior fallback and store untouched")
  func importSyntheticPhoto(){
    let actualPage=ws.personalProfilePage!
    actualPage.beginPhotoImport(from:sourceURL)
    wait("Normal asynchronous native photo import updates image draft and enables crop"){
      find("profile.edit.photo.remove",host) is NSButton && find("profile.edit.photo.zoom",host) is NSSlider &&
      (find("profile.edit.save",host) as? NSButton)?.isEnabled==true &&
      (find("profile.edit.avatar",host)?.accessibilityLabel() ?? "")=="Фото профиля"
    }
    let cropped=find("profile.edit.avatar",host) as! NSImageView
    verified(bitmap(cropped.image!).colorAt(x:0,y:0)!.alphaComponent<0.10,
      "Actual chosen photo preview remains circular with transparent corner")
    let zoom=find("profile.edit.photo.zoom",host) as! NSSlider
    zoom.doubleValue=1.5
    verified(NSApp.sendAction(zoom.action!,to:zoom.target,from:zoom),"Actual explicit imported-photo crop slider action")
    wait("Actual crop processing completes before Save"){(find("profile.edit.save",host) as? NSButton)?.isEnabled==true}
  }
  importSyntheticPhoto()
  verified(try registry.load()==beforePhoto,"Photo preview/crop remains unsaved until actual Save")
  output(host,"private-photo-preview")
  click("profile.edit.cancel",host)
  let cancelledImport=try registry.load(),cancelledSource=try Data(contentsOf:sourceURL)
  verified(cancelledImport==beforePhoto && cancelledSource==sourceBytes,
    "Cancel imported photo and crop preserves stored identity and generated source bytes")
  click("profile.page.edit",host);importSyntheticPhoto();click("profile.edit.save",host)
  let withPhoto=try registry.load()!
  let storedPhoto=try registry.photoData(for:withPhoto)
  verified(withPhoto.page.avatarMode == .photo && withPhoto.page.photoID != nil && storedPhoto?.isEmpty==false &&
    find("profile.page.avatar",host)?.accessibilityLabel()=="Фото профиля","Actual Save persists managed photo and renders circle photo")
  click("profile.page.edit",host)
  verified(find("profile.edit.photo.remove",host) is NSButton && find("profile.edit.photo.zoom",host)==nil,
    "Previously managed photo offers Remove but no redundant live crop sliders without new source")
  click("profile.edit.photo.remove",host)
  _=verifyLetterAvatar("profile.edit.avatar",withPhoto.displayName,in:host,accent:withPhoto.accent)
  click("profile.edit.cancel",host)
  let afterCancelPhoto=try registry.load()!
  let afterCancelBytes=try registry.photoData(for:afterCancelPhoto)
  verified(afterCancelPhoto==withPhoto && afterCancelBytes==storedPhoto && find("profile.page.avatar",host)?.accessibilityLabel()=="Фото профиля",
    "Cancel real photo removal restores exact managed photo bytes and live image")
  click("profile.page.edit",host);click("profile.edit.photo.remove",host);click("profile.edit.save",host)
  let afterRemove=try registry.load()!
  let removedBytes=try registry.photoData(for:afterRemove)
  let sourceAfter=try Data(contentsOf:sourceURL)
  verified(afterRemove.page.photoID==nil && afterRemove.page.avatarMode == .initials && removedBytes==nil && sourceAfter==sourceBytes &&
    afterRemove.page.avatarShape==beforePhoto.page.avatarShape && afterRemove.page.avatarColor==beforePhoto.page.avatarColor,
    "Actual removal Save drops only managed photo, keeps generated source and previous metadata")
  _=verifyLetterAvatar("profile.page.avatar",afterRemove.displayName,in:host,accent:afterRemove.accent)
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

/// Separate demonstration process, never the owner's library. It contains
/// coherent fictitious documents and explicitly modelled journal events at
/// several civil dates. The visible bio labels the data as a demo; QA's
/// hard-coded acceptance texts and counters are deliberately not reused.
@MainActor func runPrivateProfileDemo() throws {
  let emptyDemo=try fm.contentsOfDirectory(atPath:fixture.path).isEmpty
  precondition(emptyDemo)
  defaults.removePersistentDomain(forName:domain)
  try fm.createDirectory(at:library,withIntermediateDirectories:true)
  let demoDocuments:[(String,String,Int)] = [
    ("Идея проекта", "# Идея проекта\n\nНебольшое приложение для планирования недели.\n\n- Собрать сценарии\n- Проверить прототип\n- Обсудить результат", -83),
    ("Заметки к встрече", "# Заметки к встрече\n\nСогласовали структуру презентации и последовательность проверки.\n\nСледующий шаг: собрать обратную связь.", -51),
    ("Справочник Markdown", "# Справочник Markdown\n\nЗаголовки, списки, ссылки и цитаты помогают быстро организовать мысли.", -26),
    ("Карта идей", "# Карта идей\n\nСобрать вопросы и сгруппировать их по темам.", -18),
    ("План на выходные", "# План на выходные\n\nПрогулка, чтение и одна небольшая личная задача.", -7),
    ("Черновик презентации", "# Черновик презентации\n\nПроблема, понятный пример, демонстрация решения и вывод.", -2)
  ]
  var noteIDs:[UUID]=[];var noteURLs:[URL]=[]
  for (title,body,_) in demoDocuments {
    let url=library.appendingPathComponent(title+".md")
    try body.write(to:url,atomically:true,encoding:.utf8)
    noteIDs.append(try NoteLinkIdentity.ensure(for:url,root:library));noteURLs.append(url)
  }
  let created=try registry.create(displayName:"Кирилл",avatar:"person.crop.circle")
  _=try registry.attach(library:library,profileID:created.id,confirmed:true)
  _=try registry.update(id:created.id){$0.accent="olive"}
  var draft=ProfilePageDraft(profile:try registry.load()!)
  draft.preferences.bio="Учусь и собираю идеи · демо-данные"
  draft.preferences.avatarMode = .initials
  draft.preferences.period = .month
  _=try registry.savePage(draft)
  let journal=ProfileActivityStore(library:library,profileID:created.id)
  var cal=Calendar(identifier:.gregorian);cal.timeZone = .current
  let now=Date(),today=cal.startOfDay(for:now)
  func date(_ offset:Int)->Date {
    if offset==0{return now}
    return cal.date(byAdding:.hour,value:12,to:cal.date(byAdding:.day,value:offset,to:today)!)!
  }
  // These are actual timestamps of the disposable demo files only, chosen to
  // make the recent list readable; journal credit remains explicit below.
  for (i,offset) in [-1,-9,-3,-18,-7,-2].enumerated(){
    try fm.setAttributes([.modificationDate:date(offset)],ofItemAtPath:noteURLs[i].path)
  }
  try journal.start(at:date(-104),timeZone:cal.timeZone)
  for (i,item) in demoDocuments.enumerated(){try journal.recordNote(id:noteIDs[i],created:true,at:date(item.2),timeZone:cal.timeZone)}
  for (i,offset) in [-81,-76,-70,-54,-48,-37,-36,-28,-25,-23,-21,-21,-11,-10,-8,-6,-5,-3,-1,0].enumerated(){
    try journal.recordNote(id:noteIDs[i%3],created:false,at:date(offset),timeZone:cal.timeZone)
  }
  let taskData=[("Собрать идеи для проекта",-35),("Проверить структуру заметок",-21),("Подготовить черновик презентации",-7),
                ("Уточнить состав материалов",-3),("Сверить список дел",0)]
  let tasks=taskData.map{DayPlanTask(day:ProfileActivityStore.day(date($0.1)),text:$0.0,completed:true)}
  // Historical times are intentionally modelled and credited only after the
  // synthetic real planning document has been successfully committed.
  let plan=DateDayPlanStore(defaults:defaults)
  _=try plan.save(tasks,library:library)
  for (i,task) in tasks.enumerated(){try journal.recordTask(id:task.id,completed:true,at:date(taskData[i].1),timeZone:cal.timeZone)}
  let snapshot=try journal.snapshot(completedTaskIDs:Set(tasks.map(\.id)))
  verified(!snapshot.created.isEmpty && !snapshot.edited.isEmpty && !snapshot.completed.isEmpty && snapshot.activeDays.count>5,
    "Demonstration explicitly models meaningful multi-day synthetic activity, not file timestamp guesses")
  defaults.set(library.path,forKey:"notesDirectory");defaults.set(false,forKey:"startupShowHome")
  defaults.set("dark",forKey:"appearance");defaults.set(false,forKey:"notificationsEnabled")
  defaults.set(false,forKey:"widgetEnabled");defaults.set(false,forKey:"calendarIntegrationEnabled")
  let app=NotesApp();app.profileStore=registry;app.pendingRegularWindow=true
  app.applicationDidFinishLaunching(Notification(name:NSApplication.didFinishLaunchingNotification))
  wait("Synthetic demonstration library indexed"){app.findNode(noteURLs[0],in:app.allNotes) != nil}
  let w=app.window!,ws=app.floatingWorkspace!,host=w.contentView!
  NSApp.activate(ignoringOtherApps:true);w.makeKeyAndOrderFront(nil)
  w.setContentSize(NSSize(width:1160,height:760));ws.setSidebarVisible(true);spin()
  // Ordinary in-app visits populate the actual recent-document source; no
  // invented recent list is injected into the profile UI.
  for i in [1,3,2,4,0] {app.openNote(noteURLs[i]);spin(0.06)}
  click("libraryProfile",host);profileDropdown("Мой профиль")
  wait("Actual demonstration profile opens"){find("profile.page",host) != nil}
  var profile=find("profile.page",host)!
  wait("Demo totals reflect real modelled journal and actual planning data"){
    metric("profile.page.metric.created",in:profile)==snapshot.created.count &&
      metric("profile.page.metric.edited",in:profile)==snapshot.edited.count &&
      metric("profile.page.metric.tasks",in:profile)==snapshot.completed.count
  }
  let savedDemoAccent=try registry.load()?.accent
  verified(strings(profile).contains("Кирилл") && strings(profile).contains("Учусь и собираю идеи · демо-данные") &&
    savedDemoAccent=="olive","Native screenshot identifies synthetic data and uses approved persisted olive preset")
  verified(abs(host.bounds.width-1160)<1 && abs(host.bounds.height-760)<1,"Demo uses actual 1160×760 wide content")
  output(host,"demo-profile-dark")
  w.setContentSize(NSSize(width:1160,height:500));spin(0.25)
  verified(abs(host.bounds.width-1160)<1 && abs(host.bounds.height-500)<1,"Demo uses actual short concept-like 1160×500 content")
  if let summary=find("profile.page.summary",profile) {
    for name in ["recent","completed"] {
      guard let list=find("profile.page."+name+".scroll",summary) as? OverlayThumbScrollView,
            let document=list.documentView else{fatalError("Missing actual demo local list: "+name)}
      let visible=list.documentVisibleRect
      let rowFrames=views(document).compactMap{$0 as? NSButton}.map{button in
        (button.convert(button.bounds,to:document),button.convert(button.bounds,to:host))
      }
      verified(rowFrames.contains{visible.intersects($0.0) && host.bounds.intersects($0.1)},
        "Actual short concept demo shows real \(name) list rows on first screen; more content scrolls locally/vertically")
      verified(find("profile.page."+name+".all",summary)==nil,"Demo does not render All/Collapse for \(name)")
    }
  } else {verified(false,"Demo contains actual recent and completed summary")}
  output(host,"demo-profile-concept-dark")
  w.setContentSize(NSSize(width:1160,height:430));spin(0.25)
  verified(abs(host.bounds.width-1160)<1 && abs(host.bounds.height-430)<1,"Demo uses actual wide 1160×430 closest concept aspect")
  output(host,"demo-profile-ratio-dark")
  w.setContentSize(NSSize(width:1160,height:760));spin()
  let day=ProfileActivityStore.day(now)
  click("profile.page.day."+day,host)
  wait("Real demo calendar cell opens compact day detail"){find("profile.page.day.detail",host) != nil}
  output(host,"demo-profile-day-dark")
  click("profile.page.edit",host)
  let editPanel=find("profile.edit.backdrop",host)!,editColumn=find("profile.edit.formColumn",host)!,footer=find("profile.edit.footer",host)!
  verified((editPanel.layer?.cornerRadius ?? 0)>=12 && editPanel.layer?.masksToBounds==true &&
    abs(editColumn.convert(editColumn.bounds,to:editPanel).minX-footer.convert(footer.bounds,to:editPanel).minX)<=2,
    "Native editor panel has rounded corners and footer aligns with actual form column")
  output(host,"demo-profile-edit-dark")
  click("profile.edit.cancel",host)
  func appearance(_ themeIndex:Int,_ name:String) {
    click("profile.page.account",host)
    wait("Actual demo settings mounted"){ws.isSettingsVisible}
    click("settings.section.Оформление",host)
    click("settings.appearance.\(themeIndex)",host)
    verified(defaults.string(forKey:"appearance")==name,"Actual demo theme choice: "+name)
    let settings=app.settingsController!.workspaceSettingsView
    verified(abs(settings.bounds.width-1160)<1 && abs(settings.bounds.height-760)<1,
      "Demo appearance and profile images have the same actual 1160×760 content")
    output(settings,"demo-appearance-"+name)
    w.setContentSize(NSSize(width:1160,height:500));spin(0.25)
    verified(abs(settings.bounds.width-1160)<1 && abs(settings.bounds.height-500)<1,
      "Demo appearance has same actual short 1160×500 content as profile")
    output(settings,"demo-appearance-concept-"+name)
    w.setContentSize(NSSize(width:1160,height:430));spin(0.25)
    verified(abs(settings.bounds.width-1160)<1 && abs(settings.bounds.height-430)<1,"Appearance uses same actual wide 1160×430 concept ratio")
    output(settings,"demo-appearance-ratio-"+name)
    w.setContentSize(NSSize(width:1160,height:760));spin()
    click("settings.returnToApp",host)
    wait("Actual demo profile restored from appearance"){find("profile.page",host) != nil}
    profile=find("profile.page",host)!
  }
  appearance(2,"dark");appearance(1,"light")
  output(host,"demo-profile-light")
  w.setContentSize(NSSize(width:640,height:430));spin(0.3)
  verified(abs(host.bounds.width-640)<1 && abs(host.bounds.height-430)<1,"Demo uses actual minimum 640×430 content")
  output(host,"demo-profile-light-narrow")
  defaults.removePersistentDomain(forName:domain);defaults.synchronize();w.orderOut(nil)
  print("DEMONSTRATION RESULT: \(count) passed; 0 failed (explicit synthetic modelled data)")
}
