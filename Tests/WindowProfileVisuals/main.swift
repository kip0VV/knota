import Cocoa
import WebKit

// Standalone native acceptance harness. Never access the installed app, real
// library, shared container, or system widget/notification permissions.
setbuf(stdout,nil)
let application = NSApplication.shared
let domain = "io.github.kip0vv.SimpleNotes.window-profile-visuals"
precondition(Bundle.main.bundleIdentifier == domain)
let defaults = UserDefaults.standard, fm = FileManager.default
defaults.removePersistentDomain(forName:domain)
guard let fixturePath=ProcessInfo.processInfo.environment["KNOTA_WINDOW_QA_FIXTURE"] else{fatalError("Missing dedicated test fixture")}
let suppliedFixture=URL(fileURLWithPath:fixturePath,isDirectory:true).standardizedFileURL
let fixture=suppliedFixture.resolvingSymlinksInPath()
let tmpRoot=URL(fileURLWithPath:"/tmp",isDirectory:true).resolvingSymlinksInPath()
let fixtureInfo=try suppliedFixture.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey])
precondition(fixture.lastPathComponent.hasPrefix("KnotaWindowVisuals-") && fixture.deletingLastPathComponent().path==tmpRoot.path && fixtureInfo.isDirectory==true && fixtureInfo.isSymbolicLink != true && (try! fm.contentsOfDirectory(atPath:fixture.path)).isEmpty,"Refusing nonempty or non-test fixture")
let root=fixture.appendingPathComponent("Учебная библиотека",isDirectory:true)
try fm.createDirectory(at:root,withIntermediateDirectories:true)
defer { defaults.removePersistentDomain(forName:domain); try? fm.removeItem(at:fixture) }
var passed=0, failed=0, captured=0, webCaptures=0
func check(_ value:@autoclosure () throws->Bool,_ label:String,line:UInt=#line) {
  do { if try value(){passed+=1;print("PASS \(passed): \(label)")} else {failed+=1;print("FAIL \(line): \(label)")} }
  catch{failed+=1;print("FAIL \(line): \(label) — \(error)")}
}
func require(_ value:@autoclosure ()->Bool,_ label:String,line:UInt=#line) {
  if !value(){print("BLOCKED \(line): \(label)");exit(1)}
}
func spin(_ t:Double=0.18){RunLoop.current.run(until:Date().addingTimeInterval(t))}
@discardableResult func wait(_ label:String,timeout:Double=6,_ predicate:()->Bool)->Bool {
  let end=Date().addingTimeInterval(timeout)
  while !predicate() && Date()<end {spin(0.03)}
  let ok=predicate();check(ok,label);return ok
}
func descendants(_ v:NSView)->[NSView]{[v]+v.subviews.flatMap(descendants)}
func surfaces(_ w:NSWindow)->[NSView]{
  (w.contentView.map(descendants) ?? []) + (w.styleMask.contains(.titled) ? w.titlebarAccessoryViewControllers.flatMap{descendants($0.view)} : [])
}
func find(_ id:String,_ w:NSWindow,visible:Bool=true)->NSView?{
  surfaces(w).first{($0.identifier?.rawValue==id || $0.accessibilityIdentifier()==id) && $0.window===w && (!visible || !$0.isHiddenOrHasHiddenAncestor)}
}
func button(_ id:String,_ w:NSWindow)->NSButton?{find(id,w) as? NSButton}
@discardableResult func click(_ id:String,_ w:NSWindow)->Bool {
  guard let b=button(id,w),b.isEnabled else{
    check(false,"Visible enabled button: "+id)
    print("Visible: "+surfaces(w).compactMap{$0 as? NSButton}.filter{!$0.isHiddenOrHasHiddenAncestor}.map{($0.identifier?.rawValue ?? $0.accessibilityIdentifier())+"="+$0.title}.joined(separator:", "))
    return false
  }
  b.performClick(nil);spin();return true
}
func liveWindow(_ id:String)->NSWindow?{NSApp.windows.first{$0.isVisible && find(id,$0) != nil}}
func near(_ a:CGFloat,_ b:CGFloat,_ t:CGFloat=2)->Bool{abs(a-b)<=t}
func horizontal(_ a:CGRect,_ b:CGRect)->Bool{near(a.minX,b.minX) && near(a.width,b.width)}
func same(_ a:CGRect,_ b:CGRect)->Bool{horizontal(a,b) && near(a.minY,b.minY) && near(a.height,b.height)}
func rect(_ v:NSView,_ w:NSWindow)->CGRect{v.convert(v.bounds,to:w.contentView)}
func mouse(_ type:NSEvent.EventType,_ w:NSWindow,_ p:CGPoint,count:Int=1)->NSEvent{
  NSEvent.mouseEvent(with:type,location:p,modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,windowNumber:w.windowNumber,
    context:nil,eventNumber:1,clickCount:count,pressure:1)!
}
func mouseClick(_ v:NSView,_ p:CGPoint,count:Int=1){
  let w=v.window!,q=v.convert(p,to:nil)
  v.mouseDown(with:mouse(.leftMouseDown,w,q,count:count));v.mouseUp(with:mouse(.leftMouseUp,w,q,count:count));spin()
}
func drag(_ v:NSView,_ w:NSWindow,from:CGPoint,to:CGPoint){
  // Window coordinates remain stable while the divider's own frame moves.
  v.mouseDown(with:mouse(.leftMouseDown,w,from))
  for step in 1...8{let a=CGFloat(step)/8;v.mouseDragged(with:mouse(.leftMouseDragged,w,CGPoint(x:from.x+(to.x-from.x)*a,y:from.y+(to.y-from.y)*a)))}
  v.mouseUp(with:mouse(.leftMouseUp,w,to));spin()
}
func key(_ code:UInt16,_ chars:String,_ v:NSView){
  let w=v.window!;w.makeFirstResponder(v)
  if let e=NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:[],timestamp:0,windowNumber:w.windowNumber,
    context:nil,characters:chars,charactersIgnoringModifiers:chars,isARepeat:false,keyCode:code){v.keyDown(with:e);spin()}
}
func eval(_ script:String,_ preview:WKWebView)->Any?{
  var done=false,value:Any?,error:Error?
  preview.evaluateJavaScript(script){v,e in value=v;error=e;done=true}
  let end=Date().addingTimeInterval(4)
  while !done && Date()<end {spin(0.02)}
  if !done || error != nil {print("JS unavailable: \(String(describing:error))")}
  return done && error==nil ? value:nil
}
func geom(_ view:WKWebView,heading:Int=18)->[Double]? {
  eval("(()=>{const e=document.querySelectorAll('#body h2')[\(heading)];return e?[innerWidth,innerHeight,document.body.getBoundingClientRect().width,scrollY,e.getBoundingClientRect().top]:null})()",view) as? [Double]
}
func scroll(_ v:WKWebView,_ heading:Int,_ offset:Int){
  _=eval("document.querySelectorAll('#body h2')[\(heading)].scrollIntoView({block:'start'});window.scrollBy(0,\(offset));true",v);spin(0.5)
}
func capture(_ w:NSWindow,_ name:String,preview:WKWebView?=nil) {
  guard let output=ProcessInfo.processInfo.environment["KNOTA_WINDOW_QA_SNAPSHOTS"],let host=w.contentView?.superview ?? w.contentView, !host.bounds.isEmpty else{return}
  host.layoutSubtreeIfNeeded();host.displayIfNeeded()
  guard let rep=host.bitmapImageRepForCachingDisplay(in:host.bounds) else{return}
  host.cacheDisplay(in:host.bounds,to:rep)
  guard let image=rep.cgImage,let ctx=CGContext(data:nil,width:image.width,height:image.height,bitsPerComponent:8,bytesPerRow:0,
    space:CGColorSpace(name:CGColorSpace.sRGB)!,bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue) else{return}
  let bounds=CGRect(x:0,y:0,width:image.width,height:image.height)
  w.effectiveAppearance.performAsCurrentDrawingAppearance {ctx.setFillColor((w.backgroundColor ?? .windowBackgroundColor).cgColor)}
  ctx.fill(bounds);ctx.draw(image,in:bounds)
  // Actual WebKit renderer pixels, rather than a replacement drawn from text.
  if let preview,preview.window===w,!preview.isHiddenOrHasHiddenAncestor,!preview.bounds.isEmpty{
    var done=false;var webImage:NSImage?
    let config=WKSnapshotConfiguration();config.rect=preview.bounds
    preview.takeSnapshot(with:config){image,error in webImage=image;done=true;if let error{print("WebKit capture: \(error)")}}
    let end=Date().addingTimeInterval(4);while !done && Date()<end{spin(0.03)}
    var proposed=NSRect(origin:.zero,size:webImage?.size ?? .zero)
    if let snapshot=webImage?.cgImage(forProposedRect:&proposed,context:nil,hints:nil){
      let r=preview.convert(preview.bounds,to:host),sx=CGFloat(image.width)/host.bounds.width,sy=CGFloat(image.height)/host.bounds.height
      let y=host.isFlipped ? host.bounds.height-r.maxY:r.minY
      ctx.saveGState();ctx.clip(to:bounds);ctx.draw(snapshot,in:CGRect(x:r.minX*sx,y:y*sy,width:r.width*sx,height:r.height*sy));ctx.restoreGState()
      webCaptures+=1
    } else {print("WebKit capture unavailable in \(name)")}
  }
  guard let result=ctx.makeImage(),let data=NSBitmapImageRep(cgImage:result).representation(using:.png,properties:[:]) else{return}
  let file=URL(fileURLWithPath:output).appendingPathComponent(name+".png")
  do{try fm.createDirectory(at:file.deletingLastPathComponent(),withIntermediateDirectories:true);try data.write(to:file);captured+=1;print("CAPTURE \(file.path)")}
  catch{print("CAPTURE failed: \(error)")}
}

func openFromLibrary(_ url:URL)->Bool {guard let n=app.findNode(url,in:app.tree) else{return false};let row=app.outline.row(forItem:n);guard row>=0 else{return false};app.outline.selectRowIndexes(IndexSet(integer:row),byExtendingSelection:false);app.openSelection();spin();return app.currentURL==url}
func byLabel(_ label:String,_ w:NSWindow)->NSButton? {surfaces(w).compactMap{$0 as? NSButton}.first{!$0.isHiddenOrHasHiddenAncestor && $0.accessibilityLabel()==label}}
func dropdownRows()->[NSButton]{NSApp.windows.filter(\.isVisible).compactMap(\.contentView).flatMap(descendants).compactMap{$0 as? NSButton}.filter{String(describing:type(of:$0))=="DropdownRow"}}
func dropdown(_ title:String)->NSButton? {dropdownRows().first{$0.accessibilityLabel()==title}}
func choose(_ title:String)->Bool {guard let item=dropdown(title),item.isEnabled else{check(false,"Reachable dropdown: "+title);print("Rows: "+dropdownRows().map{$0.accessibilityLabel() ?? "?"}.joined(separator:", "));return false};item.performClick(nil);spin();check(true,"Actual dropdown selection: "+title);return true}
func clickLabel(_ label:String,_ w:NSWindow)->Bool {guard let b=byLabel(label,w),b.isEnabled else{check(false,"Reachable button "+label);return false};b.performClick(nil);spin();return true}
func menu(_ w:NSWindow)->Bool {clickLabel("Действия с заметкой",w)}
func closeMenu(){if let row=dropdownRows().first,let window=row.window{key(53,"\u{1b}",row);spin();window.orderOut(nil)}}
let roadID=UUID(),pythonID=UUID(),thirdID=UUID(),missingID=UUID(),ambiguousID=UUID()
func write(_ file:String,_ marker:String,id:UUID?=nil)throws->URL{
  let path=root.appendingPathComponent(file)
  let body=(0..<42).map{i in "## \(marker) — этап \(i)\n\n"+(0..<4).map{j in
    "- Пункт \(i).\(j): Проверка учебного материала с длинным русским текстом, переносом строк, практическими шагами и самостоятельным решением задач. \(marker)."
  }.joined(separator:"\n")+"\n\n"}.joined(separator:"\n")
  let content = try id.map{try NoteLinkIdentity.attach($0,to:body)} ?? body
  try content.write(to:path,atomically:true,encoding:.utf8);return path
}
let road=try write("Роадмап.md","РОАДМАП",id:roadID),python=try write("Основы Python.md","PYTHON",id:pythonID)
let third=try write("Контрольная точка.md","ТРЕТЬЯ",id:thirdID),outside=try write("Отдельная заметка без ID.md","ВНЕ КАРТ")
let ambiguous1=try write("Совпадающий ID 1.md","НЕОДНОЗНАЧНО A",id:ambiguousID),ambiguous2=try write("Совпадающий ID 2.md","НЕОДНОЗНАЧНО B",id:ambiguousID)
let originals=try [road,python,third,outside,ambiguous1,ambiguous2].map{($0,try Data(contentsOf:$0))}
let store=ConnectionsMapStore(root:root)
let primary=try store.create(name:"Учебная карта A")
let alternate=try store.create(name:"Дополнительная карта B — длинное название для проверки компактного выбора")
let empty=try store.create(name:"Пустая карта C")
let large=try store.create(name:"Большой граф D")
let p=try ConnectionsMapSession(root:root,mapID:primary.id)
let rCard=try p.add(noteID:roadID,at:CGPoint(x:20,y:20)),pCard=try p.add(noteID:pythonID,at:CGPoint(x:260,y:20))
_ = try p.add(noteID:thirdID,at:CGPoint(x:500,y:20))
let missingCard=try p.add(noteID:missingID,at:CGPoint(x:20,y:140))
let ambiguousCard=try p.add(noteID:ambiguousID,at:CGPoint(x:260,y:140))
_ = try p.connect(from:rCard,to:pCard)
let b=try ConnectionsMapSession(root:root,mapID:alternate.id)
_ = try b.add(noteID:roadID,at:CGPoint(x:70,y:20))
_ = try b.add(noteID:pythonID,at:CGPoint(x:330,y:20))
let initial=try store.load();var catalog=initial.catalog
let duplicate=ConnectionsMapCard(noteID:roadID,position:CGPoint(x:500,y:140))
catalog.maps[catalog.maps.firstIndex(where:{$0.id==primary.id})!].document.cards.append(duplicate)
let largeRow=catalog.maps.firstIndex(where:{$0.id==large.id})!
let largeCurrent=ConnectionsMapCard(noteID:roadID,position:CGPoint(x:100,y:100))
catalog.maps[largeRow].document.cards = [largeCurrent] + (0..<120).map{i in
  ConnectionsMapCard(noteID:UUID(),position:CGPoint(x:CGFloat(i%12)*500+600,y:CGFloat(i/12)*500+400))
}
_ = try store.save(catalog,expected:initial.baseline)
let mapBytes=try Data(contentsOf:store.file),initialComposition=try store.load().catalog

defaults.set(root.path,forKey:"notesDirectory");defaults.set(true,forKey:"startupShowHome")
defaults.set(false,forKey:"notificationsEnabled");defaults.set(false,forKey:"widgetEnabled")
defaults.set(false,forKey:"calendarIntegrationEnabled");defaults.set("dark",forKey:"appearance");defaults.set(true,forKey:"noteReadableWidth")
let app=NotesApp()
#if PROFILE_VISUALS
final class SyntheticAuthenticator: ProfileSecurityAuthenticating {
  var allow = true
  private(set) var operations: [String] = []
  func authorize(profileID: UUID, enrolling: Bool) async throws {
    operations.append(enrolling ? "enroll" : "unlock")
    if !allow { throw ProfileSecurityFailure.cancelled }
  }
}
let demoAuthenticator = SyntheticAuthenticator()
let profileStore = LocalProfileStore(directory:fixture.appendingPathComponent("SyntheticProfileRegistry",isDirectory:true))
app.profileStore=profileStore; app.profileAuthenticationOverride=demoAuthenticator
#endif
app.pendingRegularWindow=true;app.applicationDidFinishLaunching(Notification(name:NSApplication.didFinishLaunchingNotification))
require(wait("Isolated application index ready",timeout:10){app.noteLinkGraph != nil && app.findNode(road,in:app.allNotes) != nil},"Index ready")
let w=app.window!,ws=app.floatingWorkspace!
w.setContentSize(NSSize(width:1060,height:796));spin();app.openNote(road);ws.setSidebarVisible(true);spin()
require(app.currentURL==road,"Initial note loaded")
#if PROFILE_VISUALS
// Exercise first-use UI, not a bypass through pre-seeded metadata. Poll
// the actual NSAlert modal run loop and dispatch actual buttons.
check(try profileStore.load()==nil,"No pre-created profile; first-use starts offline")
func driveProfileCreation(allowAttachment:Bool)->Bool {
  var createdDialog=false, answeredLibrary=false, timedOut=false
  var observedModal:ObjectIdentifier?, modalStarted=ProcessInfo.processInfo.systemUptime
  let timer=Timer(timeInterval:0.06,repeats:true){ timer in
    guard let modal=NSApp.modalWindow else{observedModal=nil;return}
    let stamp=ObjectIdentifier(modal), now=ProcessInfo.processInfo.systemUptime
    if stamp != observedModal {
      observedModal=stamp;modalStarted=now
      print("PROFILE MODAL OBSERVED",modal.title,"visible",modal.isVisible)
    }
    let controls=surfaces(modal).compactMap{$0 as? NSButton}
    if !createdDialog,let create=controls.first(where:{$0.title=="Создать и подключить"}),let action=create.action,
       let name=surfaces(modal).compactMap({$0 as? NSTextField}).first(where:{$0.accessibilityLabel()=="Имя профиля"}) {
      check(!surfaces(modal).contains{$0.accessibilityIdentifier()=="profileAvatar"},"First-use form no longer asks for obsolete symbol/color/shape")
      name.stringValue="Учебный профиль";name.currentEditor()?.string="Учебный профиль"
      modal.makeFirstResponder(nil)
      if allowAttachment{capture(modal,"13-first-profile")}
      createdDialog=true
      print("PROFILE MODAL ACTION",create.title,"elapsed",now-modalStarted)
      _=NSApp.sendAction(action,to:create.target,from:create)
      return
    } else if createdDialog && !answeredLibrary,
      // Do not mistake the initial profile form or progress UI for consent:
      // the actual migration dialog has a distinct affirmative command.
      controls.contains(where:{$0.title=="Подключить"}),
      let answer=controls.first(where:{$0.title==(allowAttachment ? "Подключить" : "Отмена")}),let action=answer.action {
      if allowAttachment{capture(modal,"14-migration-confirmation")}
      answeredLibrary=true
      print("PROFILE MODAL ACTION",answer.title,"elapsed",now-modalStarted)
      _=NSApp.sendAction(action,to:answer.target,from:answer)
      return
    }
    if now-modalStarted>20 {
      print("PROFILE MODAL TIMEOUT",modal.title,"visible",modal.isVisible,"elapsed",now-modalStarted,"buttons",controls.map(\.title))
      timedOut=true;timer.invalidate();NSApp.abortModal()
    }
  }
  RunLoop.current.add(timer,forMode:.modalPanel);RunLoop.current.add(timer,forMode:.common)
  defer{timer.invalidate()}
  guard let opener=button("libraryProfile",w),opener.isEnabled,let action=opener.action else{return false}
  print("PROFILE FORM: dispatch actual footer button")
  guard NSApp.sendAction(action,to:opener.target,from:opener) else{return false}
  print("PROFILE FORM: footer action returned")
  return createdDialog && answeredLibrary && !timedOut
}
check(driveProfileCreation(allowAttachment:false),"Native first-use wizard can cancel actual library consent")
check(try profileStore.load()==nil && !fm.fileExists(atPath:profileStore.backupDirectory.path),
      "Cancellation writes no profile, backup or ownership binding")
check(try originals.allSatisfy{try Data(contentsOf:$0.0)==$0.1},"Cancellation keeps every original Markdown byte")
require(driveProfileCreation(allowAttachment:true),"Separate real profile form and migration confirmation were accepted")
guard let seededProfile=try profileStore.load() else{fatalError("No profile after first-use dialog")}
check(seededProfile.displayName=="Учебный профиль" && seededProfile.avatar==LocalProfile.avatars[0] && !seededProfile.lockEnabled,
      "Native first-use dialog persists actual name and compatible default avatar metadata, no password or server")
if case .owned = try profileStore.binding(at:root,profileID:seededProfile.id){
  check(true,"Actual attachment owns the original existing library")
}else{check(false,"Actual attached-library owner matches persisted profile")}
let backups=try fm.contentsOfDirectory(at:profileStore.backupDirectory,includingPropertiesForKeys:nil)
check(backups.count==1,"Exactly one verified backup for first migration")
if let backup=backups.first{
  check(try originals.allSatisfy{try Data(contentsOf:backup.appendingPathComponent("Library").appendingPathComponent($0.0.lastPathComponent))==$0.1},
        "Backup through the real migration UI contains all six original Markdown files")
}
check(try originals.allSatisfy{try Data(contentsOf:$0.0)==$0.1},"Migration dialog preserved original note bytes and IDs")
#endif
check(!ws.isBottomMapVisible,"Map closed by default")
require(click("noteReadingToggle",w),"Reading toggle")
require(wait("Actual WebKit road map content rendered",timeout:10){
  guard app.mode.selectedSegment==1,let v=app.preview,app.previewReady else{return false}
  return (eval("document.querySelector('#body h2')?.textContent??''",v) as? String)?.contains("РОАДМАП")==true
},"Road map rendered")
let preview=app.preview!
scroll(preview,18,34);require(geom(preview) != nil,"Actual reading document geometry")
let original=geom(preview)!,outer=w.frame,editor0=rect(ws.main,w),library0=rect(ws.sidebar,w)
func theme(_ value:String){defaults.set(value,forKey:"appearance");app.applyTheme();spin(0.35)}
func setSize(_ width:Int,_ height:Int){w.setContentSize(NSSize(width:width,height:height));w.contentView?.layoutSubtreeIfNeeded();spin(0.35)}
func windowCapture(_ label:String){capture(w,label,preview:preview);print("SCENE",label,"content",w.contentView!.bounds.size,"frame",w.frame.size,"WebKit probe",geom(preview) ?? [])}
func captureSheet(_ win:NSWindow,_ label:String){capture(win,label);print("POP",label,"frame",win.frame.size)}
func present(_ control:NSButton){control.performClick(nil);spin(0.35)}
func locate(_ label:String,_ ids:[String])->NSButton?{for id in ids{if let action=button(id,w){return action}};return byLabel(label,w)}
print("QA real screen recording preflight:",CGPreflightScreenCaptureAccess())
let baseline=ProcessInfo.processInfo.environment["KNOTA_BASELINE"]=="1"
setSize(1160,760);theme("dark");scroll(preview,18,34);windowCapture("01-main-dark")
ws.setSidebarVisible(false);spin(0.45);windowCapture("02-library-hidden")
#if PROFILE_VISUALS
if let title=button("noteDocumentTitle",w) as? ModernButton {
  check(title.availableTitleWidth+0.01>=title.measuredLabelWidth,"Short title drawn in full when library hidden")
}else{check(false,"Title remains in header while library hidden")}
#endif
ws.setSidebarVisible(true);spin(0.45);scroll(preview,18,34)
if let trigger=locate("Действия с заметкой",["noteDocumentTitle"]){
  #if PROFILE_VISUALS
  check(trigger.title=="Роадмап" && trigger.toolTip=="Роадмап","Title uses actual document name and full tooltip")
  if let title=trigger as? ModernButton {
    print("TITLE WIDTH",title.bounds.width,"intrinsic",title.intrinsicContentSize.width,
          "actual label",title.availableTitleWidth,"needed glyphs",title.measuredLabelWidth)
    check(title.availableTitleWidth+0.01>=title.measuredLabelWidth,
          "Real short title's available draw width fits every glyph in the wide window")
  }else{check(false,"Title is a measured native ModernButton")}
  #endif
  present(trigger)
  if let menu=dropdownRows().first?.window{captureSheet(menu,"03-document-menu");print("ACTION_ROWS",dropdownRows().compactMap{$0.accessibilityLabel()}.joined(separator:" | "));closeMenu()}else{check(false,"Document actions opened")}
}else{check(false,"Actual document menu trigger")}
require(click("noteBottomMapToggle",w),"Map from note");spin(0.35);windowCapture("04-bottom-map")
require(click("bottomConnectionsMapPicker",w),"Map picker from map")
if let picker=liveWindow("connectionsChoiceSearch"){captureSheet(picker,"05-map-picker");if let field=find("connectionsChoiceSearch",picker) as? NSSearchField,let e=field.currentEditor() as? NSTextView,let del=field.delegate{_=del.control?(field,textView:e,doCommandBy:#selector(NSResponder.cancelOperation(_:)))};spin();picker.orderOut(nil)}else{check(false,"Map picker present")}
#if PROFILE_VISUALS
func visibleText(_ marker:String)->Bool { (eval("document.querySelector('#body h2')?.textContent??''",preview) as? String)?.contains(marker)==true }
func readerTop()->Double? {geom(preview)?.last}
let savedReadTop=readerTop()
if let canvas=find("bottomConnectionsMapCanvas",w) as? ConnectionsMapCanvas {
  let fit=surfaces(w).compactMap{$0 as? NSButton}.first{!$0.isHiddenOrHasHiddenAncestor && $0.isEnabled && ($0.accessibilityLabel() ?? "").localizedCaseInsensitiveContains("Вместить")}
  fit?.performClick(nil);spin()
  if let id=canvas.document.cards.first(where:{$0.noteID==pythonID})?.id,let frame=canvas.cardRect(id:id){let hit=canvas.bounds.intersection(frame.insetBy(dx:8,dy:8)); if !hit.isEmpty{mouseClick(canvas,NSPoint(x:hit.midX,y:hit.midY));if click("connectionsMapOpen",w){check(wait("Actual target rendered after map navigation"){app.currentURL==python && visibleText("PYTHON")},"Correct UUID")
    if click("noteMapBack",w){check(wait("Back resolves original note and location"){app.currentURL==road && visibleText("РОАДМАП") && abs((readerTop() ?? .infinity)-(savedReadTop ?? -.infinity))<6},"Restored middle paragraph")}
    if click("noteMapForward",w){check(wait("Forward target rendered"){app.currentURL==python && visibleText("PYTHON")},"Forward navigation")}
    if click("noteMapBack",w){_=wait("Source restored after forward"){app.currentURL==road && visibleText("РОАДМАП")}}
  }}else{check(false,"Expected real target card not visible on fit")}}else{check(false,"Expected linked note in selected fixture map")}
}
if click("bottomConnectionsMapExpand",w), click("connectionsMapActions",w), choose("Новое окно той же карты"){
  let other=NSApp.windows.first{$0 !== w && $0.isVisible && $0.identifier?.rawValue=="connectionsMapWindow"}
  check(other != nil,"Independent real map window");other?.close();spin()
}
if ws.isFullGraphVisible, click("fullGraphReturnToNote",w){
  check(wait("Return from full graph retains middle of exact note"){app.currentURL==road && visibleText("РОАДМАП") && abs((readerTop() ?? .infinity)-(savedReadTop ?? -.infinity))<6},"Separate graph window did not reset reading")
}
#endif
if ws.isBottomMapVisible{_=click("noteBottomMapToggle",w)}
theme("light");scroll(preview,18,34);windowCapture("06-main-light")
setSize(640,430);scroll(preview,18,34);windowCapture("07-compact-light")
setSize(1160,760);theme("dark");scroll(preview,18,34)
if !baseline {
  if let p=locate("Профиль",["libraryProfile"]){present(p);if let popup=dropdownRows().first?.window{captureSheet(popup,"08-profile-menu");closeMenu()}else{check(false,"Profile menu popup shown")}}
  else{check(false,"Persistent real profile control identity found")}
}
#if PROFILE_VISUALS
// Before opening ordinary embedded Settings, preserve a real bottom map
// and its viewport/selection plus the exact live reading/editor state.
ws.setSidebarVisible(true);spin()
let libraryHeaderIDs=["libraryScopePicker","libraryNewNote","libraryListActions","libraryGlobalSearch"]
let libraryHeader=libraryHeaderIDs.compactMap{button($0,w)}
check(libraryHeader.count==4 && find("librarySearchField",w)==nil,
      "New library header exposes four actual actions with no permanent search box")
if libraryHeader.count==4 {
  let frames=libraryHeader.map{rect($0,w)}
  check(frames.allSatisfy{abs($0.midY-frames[0].midY)<1} &&
    zip(frames,frames.dropFirst()).allSatisfy{left,right in left.maxX<=right.minX+1},
    "All four library actions have one baseline and non-overlapping hit targets")
}
require(click("noteBottomMapToggle",w),"Open real bottom map before navigating to Settings")
require(wait("Bottom map visible before Settings"){ws.isBottomMapVisible},"Preserve live map")
let settingsMapCanvas=find("bottomConnectionsMapCanvas",w) as! ConnectionsMapCanvas
let settingsMapController=ws.bottomMapView, settingsMapID=ws.bottomMapView?.currentMapID
settingsMapCanvas.selectCard(rCard);spin()
let settingsMapCamera=settingsMapCanvas.viewport,settingsMapSelection=settingsMapCanvas.selectedCard
let settingsMapHeight=ws.bottomMapFrame.height
let settingsText=app.editor.string,settingsSelection=app.editor.selectedRange(),settingsURL=app.currentURL
let settingsReadTop=geom(preview)?.last
require(click("libraryProfile",w),"Settings through the actual profile menu")
require(choose("Настройки…"),"Actual profile Settings action")
let settingsController=app.settingsController!
let sw=settingsController.presentingWindow!,settingsRoot=settingsController.workspaceSettingsView
let tabs=settingsController.workspaceTabs!
check(ws.isSettingsVisible && sw===w && settingsRoot.window===w && settingsController.window?.isVisible != true &&
  find("noteDocumentTitle",w)==nil && find("libraryScopePicker",w)==nil,
  "Ordinary Settings occupies the original main window, covers both workspace panels and creates no separate window")
check(tabs.tabViewItems.count==9 && Set(tabs.tabViewItems.map(\.label))==Set(["Общие","Внешний вид","Редактор и чтение","Библиотека и хранение","Планирование","Виджеты","Сочетания клавиш","Экспорт","Учётная запись"]),
      "Actual Settings contains nine specific sections without the removed workspace page")
settingsRoot.layoutSubtreeIfNeeded()
if let back=button("settings.returnToApp",w), let generalButton=button("settings.section.Общие",w) {
  let bounds=settingsRoot.bounds, backRect=back.convert(back.bounds,to:settingsRoot), navRect=generalButton.convert(generalButton.bounds,to:settingsRoot)
  let tabsRect=tabs.convert(tabs.bounds,to:settingsRoot)
  print("SETTINGS GEOMETRY",bounds,"back",backRect,"navigation",navRect,"tabs",tabsRect)
  check(backRect.height>=24 && backRect.height<=40 && bounds.contains(backRect) && bounds.contains(navRect),
        "Back and left navigation have usable, visible native geometry rather than merely reachable targets")
  check(tabsRect.width>400 && tabsRect.height>400 && bounds.contains(tabsRect),
        "Embedded settings content occupies a real visible content area")
} else {check(false,"Visible settings Back and General button")}
let panelMenu=ws.viewMenu.items.first{$0.title=="Панели"}!.submenu!
  ws.menuNeedsUpdate(panelMenu)
check((ws.panelChoices+[("lock","Закрепить расположение панелей")]).allSatisfy{ id,title in
  panelMenu.items.contains{($0.representedObject as? String)==id && $0.title==(id=="editor" && ws.standardLayout ? "Фокус на заметке" : title) && $0.target===ws && $0.action==#selector(FloatingWorkspace.togglePanel(_:))}
},"Former Panels really remain accessible from View → Panels")
let layoutCommand=ws.viewMenu.items.first{$0.title=="Расположение панелей…"}!
require(NSApp.sendAction(layoutCommand.action!,to:layoutCommand.target,from:layoutCommand),"Actual View layout manager route")
spin()
if let manager=NSApp.windows.first(where:{$0.identifier?.rawValue=="workspaceLayoutManager" && $0.isVisible}) {
  check(button("workspace.layouts.save",manager) != nil && button("workspace.layouts.reset",manager) != nil,
        "Real layout manager contains Save/Reset rather than a heavy workspace page")
  captureSheet(manager,"09-layout-manager");manager.performClose(nil);w.makeKeyAndOrderFront(nil);spin()
} else {check(false,"Visible actual layout manager")}
require(click("settings.section.Оформление",w),"Appearance settings navigation")
captureSheet(sw,"09-appearance-settings")
// Real settings picker, fresh persisted profile and actual editor that will
// be returned to by Back. The two elements now live in the same main window.
if let control=find("settings.profileAccent",sw) as? ModernPopUpButton,
   let selectedPreview=button("settings.appearance.2",sw) {
  control.performClick(nil);spin()
  if choose("Синий"){
    let disk=try LocalProfileStore(directory:profileStore.directory).load()
    let activeAccent=MainActor.assumeIsolated{app.profileAccentChoice}
    check(disk?.id==seededProfile.id && disk?.accent=="blue" && activeAccent=="blue","Real accent menu persists to this profile's registry")
    let expected=ModernPalette.accent(inDark:true)
    let expectedHex=ModernPalette.rgbHex(expected)
    // Selection is drawn IN the thumbnail, not in the button's CALayer.
    // Compare a fully covered central top/bottom stroke pixel against an
    // independent solid palette swatch through the same color-managed path.
    let markerMatches: Bool
    if let image=selectedPreview.image,
       let bytes=image.tiffRepresentation,let actual=NSBitmapImageRep(data:bytes) {
      let swatch=NSImage(size:image.size,flipped:true) { rect in expected.setFill();rect.fill();return true }
      if let bytes=swatch.tiffRepresentation,let reference=NSBitmapImageRep(data:bytes),
         let color=reference.colorAt(x:reference.pixelsWide/2,y:reference.pixelsHigh/2)?.usingColorSpace(.sRGB) {
        let center=actual.pixelsWide/2
        // Path is inset 2/49 of its design height; the stroke scales with it.
        let radius=max(1,Int(ceil(CGFloat(actual.pixelsHigh)*0.065)))
        let positions=(0...radius).flatMap { [$0,actual.pixelsHigh-1-$0] }
        markerMatches=positions.contains { y in
          guard let edge=actual.colorAt(x:center,y:y)?.usingColorSpace(.sRGB) else{return false}
          return edge.alphaComponent>0.95 && abs(edge.redComponent-color.redComponent)<0.025 &&
            abs(edge.greenComponent-color.greenComponent)<0.025 && abs(edge.blueComponent-color.blueComponent)<0.025
        }
      } else {markerMatches=false}
    } else {markerMatches=false}
    check(selectedPreview.state == .on && expectedHex != nil && markerMatches &&
      ModernPalette.rgbHex(app.editor.insertionPointColor)==expectedHex,"Existing selected theme thumbnail stroke pixels and retained live editor both adopt the saved color")
    captureSheet(sw,"09b-selected-profile-accent")
  }
  control.performClick(nil);spin()
  require(choose("По умолчанию"),"Restore the synthetic profile accent via the actual picker")
  check(try LocalProfileStore(directory:profileStore.directory).load()?.accent=="default","Fresh registry reader sees the restored default")
}else{check(false,"The real appearance setting is reachable in the embedded Appearance page")}
require(click("settings.returnToApp",w),"Actual embedded settings Back")
require(wait("Back reveals the exact source and its live map"){!ws.isSettingsVisible && ws.isBottomMapVisible && find("noteDocumentTitle",w) != nil},"Back restores document layout")
check(app.currentURL==settingsURL && app.editor.string==settingsText && app.editor.selectedRange()==settingsSelection &&
  app.mode.selectedSegment==1 && app.preview===preview,"Back preserves original live document, editor bytes, selection and reading mode")
check(ws.bottomMapView===settingsMapController && ws.bottomMapView?.currentMapID==settingsMapID &&
  find("bottomConnectionsMapCanvas",w)===settingsMapCanvas &&
  settingsMapCanvas.viewport==settingsMapCamera && settingsMapCanvas.selectedCard==settingsMapSelection &&
  abs(ws.bottomMapFrame.height-settingsMapHeight)<2,"Settings round trip preserves actual map, camera, selected card and panel height")
check(wait("Back preserves the actual reading anchor"){settingsReadTop.map{abs((geom(preview)?.last ?? .infinity)-$0)<6} ?? false},
      "Returning from embedded Settings does not jump reading")
windowCapture("17-after-settings-back")
require(click("noteBottomMapToggle",w),"Close actual map for independent-document and lock checks")
#else
// The archived historical baseline still used a standalone Settings window.
app.showSettings();spin(0.35)
if let sw=app.settingsController?.window {
  captureSheet(sw,"09-appearance-settings");sw.orderOut(nil)
}
#endif
#if PROFILE_VISUALS
if let title=button("noteDocumentTitle",w) {
  let prior=Set(NSApp.windows.filter(\.isVisible).map(ObjectIdentifier.init))
  present(title)
  if choose("Вынести в отдельное окно"){
    let byWindow = NSApp.windows.first { candidate in
      candidate.isVisible && candidate !== w && !prior.contains(ObjectIdentifier(candidate)) &&
        surfaces(candidate).contains { ($0 is WKWebView || $0 is NSTextView) && !$0.isHiddenOrHasHiddenAncestor }
    }
    check(byWindow != nil,"Document title's separate-window command actually exposes a reader/editor")
    if let detached=byWindow{
      let renderer=surfaces(detached).compactMap{$0 as? WKWebView}.first{!$0.isHiddenOrHasHiddenAncestor}
      if let renderer {check(wait("Separate reader shows actual source file"){(eval("document.querySelector('#body h2')?.textContent??''",renderer) as? String)?.contains("РОАДМАП")==true},"Exact source in separate note window")}
      else{check(false,"Detached reading mode retains materialized native reader")}
      capture(detached,"12-independent-reading",preview:renderer)
      detached.performClose(nil);spin()
      check(app.currentURL==road,"Closing additional note window keeps source in original")
    }
  }
}
#endif
#if PROFILE_VISUALS
func performCommand(_ id:String){ let command=NSApp.mainMenu?.items.compactMap(\.submenu).flatMap{$0.items}.first{($0.representedObject as? String)==id && $0.action != nil};guard let command else{check(false,"Registered app command "+id);return};_=NSApp.sendAction(command.action!,to:command.target,from:command);spin(0.35) }
ws.setSidebarVisible(false);spin()
performCommand("search")
if let sheet=w.attachedSheet, let field=find("quickLibrarySearchField",sheet) as? NSSearchField,let table=find("quickLibrarySearchResults",sheet) as? NSTableView {
  check(sheet.identifier?.rawValue=="quickLibrarySearchPanel" && !ws.isVisible("sidebar"),"Global indexed search over the hidden library")
  field.stringValue="Основы Python";field.delegate?.controlTextDidChange?(Notification(name:NSControl.textDidChangeNotification,object:field));spin()
  check(table.numberOfRows==1,"Unique title result on synthetic library")
  captureSheet(sheet,"11-global-search")
  if let ed=field.currentEditor() as? NSTextView,let del=field.delegate{_=del.control?(field,textView:ed,doCommandBy:#selector(NSResponder.cancelOperation(_:)))}else{check(false,"Search owns a field editor for Escape")}
  spin();check(w.attachedSheet==nil && app.currentURL==road && !ws.isVisible("sidebar"),"Escape preserves active document and hidden library")
} else {check(false,"Actual global search sheet controls")}
ws.setSidebarVisible(true);spin()
if let sec=app.profileSecurity {
  var done=false
  Task { @MainActor in
    do {try await sec.setEnabled(true)}
    catch {print("Fixture local auth enrollment:",error);check(false,"Fixture enrollment")}
    done=true
  }
  require(wait("Enrolled fixture controller via injected local authenticator",timeout:6){done},"No system biometric calls")
  let (enabled,locked)=MainActor.assumeIsolated { (sec.isEnabled,sec.isLocked) }
  check(enabled && !locked,"Enrollment did not lock current window prematurely")
  check(ws.openIndependentEditor(),"Detached source still opens after profile enrollment")
  let detachedDuringLock = ws.independentEditorWindow
  w.makeKeyAndOrderFront(nil);spin()
  if let trigger=button("libraryProfile",w){present(trigger);if choose("Заблокировать профиль"){spin()}}else{check(false,"profile menu lock command")}
  if let lock=app.profileLockWindow,lock.isVisible,let unlock=app.profileLockButton {
    check(app.profileAccessBlocked && !w.isVisible && app.settingsController?.window?.isVisible != true,
          "Main window and any fallback settings window hidden before unlock")
    check(!app.externalUpdatesEnabled,
          "Locked profile stops external watchers")
    check(detachedDuringLock != nil && detachedDuringLock?.isVisible==false && detachedDuringLock?.contentView?.isHidden==true,
          "Real detached note is hidden and redacted while locked")
    captureSheet(lock,"10-profile-locked")
    app.openNote(python);spin()
    check(app.currentURL==road && !w.isVisible && detachedDuringLock?.isVisible==false,"Stale direct document-open route cannot bypass lock")
    let ids=surfaces(lock).compactMap{($0 as? NSTextField)?.stringValue}
    check(ids.allSatisfy{!$0.contains("РОАДМАП") && !$0.contains("Основы Python")},"Lock content contains no private fixture titles/text")
    demoAuthenticator.allow=false;present(unlock);spin()
    check(app.profileAccessBlocked && lock.isVisible && !w.isVisible,"Cancelled authentication retains shield")
    demoAuthenticator.allow=true;present(unlock)
    require(wait("Authorised synthetic response restores access",timeout:5){!app.profileAccessBlocked && !lock.isVisible},"Unlock through real lock button")
    check(demoAuthenticator.operations==["enroll","unlock","unlock"],"Only fixture authorization performed")
    check(app.currentURL==road,"Unlock preserves exact open test document")
    check(app.externalUpdatesEnabled,"Unlock resumes external file watcher")
    check(detachedDuringLock?.isVisible==true && detachedDuringLock?.contentView?.isHidden==false,
          "Successful unlock restores the actual detached note")
    // Also cover the new settings surface when a separate note is already
    // open. Direct action below invokes the same production lock path;
    // the real profile-menu command has been tested above.
    app.showSettings();spin()
    check(ws.isSettingsVisible && app.settingsController?.presentingWindow===w && detachedDuringLock?.isVisible==true &&
      ws.independentEditorWindow===detachedDuringLock,"Normal embedded settings and existing separate document coexist")
    MainActor.assumeIsolated{app.lockLocalProfile()}
    if let settingsLock=app.profileLockWindow,let settingsUnlock=app.profileLockButton {
      check(app.profileAccessBlocked && settingsLock.isVisible && !w.isVisible &&
        detachedDuringLock?.isVisible==false && app.settingsController!.workspaceSettingsView.isHiddenOrHasHiddenAncestor,
        "Lock hides both embedded Settings and the actual separate document")
      present(settingsUnlock)
      require(wait("Unlock preserves embedded Settings and separate document"){!app.profileAccessBlocked && ws.isSettingsVisible &&
        w.isVisible && detachedDuringLock?.isVisible==true},"Restore both presentations")
      require(click("settings.returnToApp",w),"Back from restored Settings")
      check(!ws.isSettingsVisible && ws.independentEditorWindow===detachedDuringLock && app.currentURL==road,
            "Back after lock keeps the same detached editor and exact note")
    }else{check(false,"Locking embedded Settings exposes real lock window")}
    ws.returnIndependentEditor();spin()
  } else{check(false,"Native lock window available")}
} else{check(false,"Fixture profile security controller configured")}
#endif
#if PROFILE_VISUALS
let longName="Длинное название документа для проверки доступности всех команд небольшого окна и возврата в библиотеку"
let longURL=try write(longName+".md","ДЛИННЫЙ ДОКУМЕНТ",id:UUID())
app.refreshTree()
require(wait("New synthetic long-name note indexed",timeout:10){app.findNode(longURL,in:app.allNotes) != nil},"Long title fixture")
ws.setSidebarVisible(true);app.openNote(longURL);spin()
setSize(1160,760);theme("system");spin()
if let title=button("noteDocumentTitle",w) {
  check(title.title==longName && title.toolTip==longName &&
    (title.accessibilityLabel() ?? "").contains(longName),"Full long name survives truncation and is accessible")
}
windowCapture("15-long-title-system")
setSize(640,430);spin()
if let title=button("noteDocumentTitle",w),
  let read=button("noteReadingToggle",w),let map=button("noteBottomMapToggle",w) {
  check(!rect(title,w).intersects(rect(read,w)) && !rect(title,w).intersects(rect(map,w)),
        "Long name at 640 pt does not overlap reading and map controls")
  check(read.isEnabled && map.isEnabled && title.toolTip==longName,"Both key actions and actual name remain available at 640 pt")
}else{check(false,"Long-title controls at 640 pt")}
windowCapture("16-long-title-compact")
// All initial six notes remain immutable. A seventh, explicitly synthetic
// file exercises preservation of an unsaved editor buffer on lockdown.
setSize(1160,760);ws.setSidebarVisible(true);spin()
if app.mode.selectedSegment==1 {require(click("noteReadingToggle",w),"Switch long synthetic note into editing")}
let dirtyMarker="НЕСОХРАНЁННАЯ ПРОБНАЯ СТРОКА"
let beforeDirty=try Data(contentsOf:longURL)
app.editor.setSelectedRange(NSRange(location:0,length:0))
app.editor.insertText(dirtyMarker+"\n",replacementRange:NSRange(location:0,length:0))
spin(0.1)
check(app.dirty && app.editor.string.hasPrefix(dirtyMarker),"Actual unsaved editor buffer before locking")
MainActor.assumeIsolated{app.lockLocalProfile()}
if let lock=app.profileLockWindow,let unlock=app.profileLockButton{
  check(lock.isVisible && app.profileAccessBlocked && !w.isVisible,"Dirty editor is not visible during lock")
  let whileLocked=try Data(contentsOf:longURL)
  check(whileLocked==beforeDirty || String(data:whileLocked,encoding:.utf8)?.hasPrefix(dirtyMarker)==true,
        "Lock cannot overwrite the Markdown with a blank/redacted view")
  present(unlock)
  require(wait("Unlock after dirty editor lock"){!app.profileAccessBlocked},"Restore dirty note")
  check(app.currentURL==longURL && app.editor.string.hasPrefix(dirtyMarker),"Actual unsaved text survives same-note unlock")
}else{check(false,"Dirty editor lock visible")}
#endif
check(try originals.allSatisfy{try Data(contentsOf:$0.0)==$0.1},"Every synthetic document unchanged")
print("RESULT: \(passed) passed, \(failed) failed, \(captured) native screenshots, \(webCaptures) with real WebKit pixels")
w.orderOut(nil);defaults.removePersistentDomain(forName:domain);defaults.synchronize()
exit(failed==0 ? 0:1)
