// Native presentation regression. No NotesApp instance, folders, settings writes or profile secrets.
import Cocoa
setbuf(stdout, nil)
let application = NSApplication.shared
application.setActivationPolicy(.accessory)
var count=0
func check(_ value: @autoclosure ()->Bool,_ message:String) {
  guard value() else { fputs("FAIL ProfilePresentation: "+message+"\n",stderr); exit(1) }
  count += 1
}
func settle() { RunLoop.main.run(until: Date().addingTimeInterval(0.055)) }
func descendants(_ v:NSView)->[NSView] { [v]+v.subviews.flatMap(descendants) }
func pixels(_ v:NSView)->Data {
  v.displayIfNeeded()
  let rep=v.bitmapImageRepForCachingDisplay(in:v.bounds)!
  v.cacheDisplay(in:v.bounds,to:rep)
  return rep.representation(using:.png,properties:[:])!
}
func snapshot(_ view:NSView,_ title:String) throws {
  guard let dir=ProcessInfo.processInfo.environment["PROFILE_CONTROL_SNAPSHOTS"] else { return }
  view.layoutSubtreeIfNeeded()
  guard let rep=view.bitmapImageRepForCachingDisplay(in:view.bounds) else { throw CocoaError(.fileWriteUnknown) }
  view.cacheDisplay(in:view.bounds,to:rep)
  try rep.representation(using:.png,properties:[:])?.write(to:URL(fileURLWithPath:dir).appendingPathComponent(title))
}
// A left-aligned compact document title uses a trailing disclosure glyph,
// not the centred command geometry. Ensure its drawing budget fits the actual
// label at the measured size, and still truncates only under real compression.
let documentTitle=ModernButton(title:"Роадмап",target:nil,action:nil)
documentTitle.alignment = .left;documentTitle.compactTitlebar=true;documentTitle.controlSize = .small
documentTitle.font = .systemFont(ofSize:17,weight:.semibold)
documentTitle.imagePosition = .imageTrailing
documentTitle.image=NSImage(systemSymbolName:"chevron.down",accessibilityDescription:nil)
documentTitle.setAccessibilityLabel(documentTitle.title)
let preferredTitleSize=documentTitle.intrinsicContentSize
documentTitle.frame=CGRect(origin:.zero,size:preferredTitleSize)
check(documentTitle.measuredLabelWidth>0 && abs(documentTitle.availableTitleWidth-documentTitle.measuredLabelWidth)<0.01,
  "Compact leading document title fits the full real label beside trailing disclosure")
documentTitle.frame.size.width=preferredTitleSize.width-12
check(abs(documentTitle.availableTitleWidth-documentTitle.measuredLabelWidth+12)<0.01 &&
  documentTitle.accessibilityLabel()=="Роадмап","Only actual compression truncates the title; full accessible document name remains")
let editCommand=ModernButton(title:"Редактировать",target:nil,action:nil)
editCommand.configureCompactCommand()
editCommand.image=NSImage(systemSymbolName:"square.and.pencil",accessibilityDescription:nil)
editCommand.frame=CGRect(origin:.zero,size:editCommand.intrinsicContentSize)
check(abs(editCommand.availableTitleWidth-editCommand.measuredLabelWidth)<0.01 &&
  abs(editCommand.compactCommandWidth(for:editCommand.title)-editCommand.frame.width)<0.01,
  "Centred compact Read/Edit commands still use the same measured width")
let regular=ModernButton(title:"Применить",target:nil,action:nil)
regular.frame=CGRect(origin:.zero,size:NSSize(width:regular.intrinsicContentSize.width-10,height:regular.intrinsicContentSize.height))
check(regular.availableTitleWidth>=regular.measuredLabelWidth,
  "Regular centred commands retain compact fallback padding when parent compresses")
let previous=ModernPalette.profileAccentChoice
for theme in [false,true] {
  for highContrast in [false,true] {
    for value in ["system","default","violet","blue","teal","orange","pink","olive","sand","rose","mauve","slate","steel","lilac","#000000","#FFFFFF","#161618","#F0F1F4","#ff00ee"] {
      let accent=ModernPalette.resolvedAccent(value,dark:theme,contrastEnhanced:highContrast)
      let surface=ModernPalette.color(theme ? "#262622":"#F0F1F4")
      check(ModernPalette.contrast(accent,surface) >= (highContrast ? 4.5 : 3.0)-0.005,"\(value) accent against surface in dark=\(theme), increased=\(highContrast)")
      check(ModernPalette.contrast(accent,ModernPalette.foreground(on:accent)) >= 4.5,"\(value) primary text against actual accent")
    }
  }
}
for dark in [false,true] {
  for choice in ["violet", "#000000", "#FFFFFF"] {
    ModernPalette.profileAccentChoice=choice
    for canvas in ["#181818","#F2EBFA","#808080"] {
      let background=ModernPalette.color(canvas)
      let link=ModernPalette.color(ModernPalette.cssAccent(inDark:dark,background:background,text:true))
      check(ModernPalette.contrast(link,background)>=4.5,"Quantized generated link on actual reader background "+canvas)
    }
  }
}
ModernPalette.profileAccentChoice=previous
final class Presenter: NSObject {
  var options: [ConnectionsChoice]=[]
  var picker:ConnectionsChoicePopup?
  var selectedKey:String?
  var created=false
  @objc func present(_ anchor:NSButton) {
    let pick=ConnectionsChoicePopup(choices:options,prompt:"Поиск карты",empty:"Нет подходящих карт",newTitle:"Новая карта…",onChoose:{ [weak self] in self?.selectedKey=$0.key },onNew:{ [weak self] in self?.created=true })
    picker=pick; pick.onClose={ [weak self] in self?.picker=nil }
    pick.present(anchor:anchor)
  }
}
let window=NSWindow(contentRect:NSRect(x:120,y:140,width:420,height:240),styleMask:[.titled,.closable],backing:.buffered,defer:false)
window.isReleasedWhenClosed=false
window.title="Проверка представления"
let presenter=Presenter()
let trigger=ModernButton(title:"Выбор карты",target:presenter,action:#selector(Presenter.present(_:)))
trigger.frame=NSRect(x:20,y:170,width:128,height:32); trigger.setButtonType(.momentaryChange)
trigger.setAccessibilityLabel("Выбрать карту"); window.contentView!.addSubview(trigger)
let prior=NSTextField(frame:NSRect(x:20,y:32,width:140,height:24))
window.contentView!.addSubview(prior)
func formWindow()->NSWindow? { NSApp.windows.first { $0.isVisible && $0.identifier?.rawValue=="modernFormPanel" } }
for theme in [NSAppearance.Name.aqua,.darkAqua] {
  application.appearance=NSAppearance(named:theme); window.appearance=application.appearance
  window.makeKeyAndOrderFront(nil); window.makeFirstResponder(prior); settle()
  presenter.created=false; presenter.selectedKey=nil
  check(ModernPalette.contrast(ModernPalette.text,ModernPalette.inactiveSelection)>=4.5,"Inactive row text remains legible")
  let idle=pixels(trigger)
  presenter.options=[ConnectionsChoice(key:"one",title:"Учебная карта",detail:"1 карточка",selected:true)]
  trigger.performClick(nil); settle()
  guard let short=formWindow(),let body=short.contentView else { fatalError("Actual form missing") }
  check(short.parent===window && short.frame.size==body.bounds.size, "Arrowless child bounds = body")
  check(short.frame.height < 155,"One map gets a compact list, not a 290pt empty surface")
  check(ModernDropdown.isPresenting(anchoredAt:trigger) && trigger.isAccessibilityExpanded(),"Open trigger's state and accessibility agree")
  check(!trigger.hasTransientHighlight && !trigger.hasPersistentSelection && pixels(trigger) != idle,"Open overlay is actually visible without a pointer press or toggle")
  try snapshot(body,theme == .aqua ? "profile-map-light.png":"profile-map-dark.png")
  let esc=NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:[],timestamp:0,windowNumber:short.windowNumber,context:nil,characters:"\u{1B}",charactersIgnoringModifiers:"\u{1B}",isARepeat:false,keyCode:53)!
  body.keyDown(with:esc); settle()
  check(!ModernDropdown.isPresenting(anchoredAt:trigger) && !trigger.isAccessibilityExpanded() && formWindow()==nil && pixels(trigger)==idle,"Escape clears only open state and restores actual idle pixels")
  trigger.setButtonType(.pushOnPushOff); trigger.showsSelection=true; trigger.state = .off
  presenter.options=(0..<45).map { ConnectionsChoice(key:"K"+String($0),title:"Карта "+String($0),detail:"Материалы",selected:$0==0) }
  trigger.performClick(nil); settle()
  guard let long=formWindow(),let root=long.contentView,let picker=presenter.picker,
        let field=descendants(root).compactMap({$0 as? NSSearchField}).first,
        let table=descendants(root).compactMap({$0 as? NSTableView}).first else { fatalError("Actual search controls missing") }
  let longHeight=long.frame.height
  check(longHeight<400 && table.numberOfRows==45 && table.enclosingScrollView!.documentVisibleRect.height<table.bounds.height,"Long list has a bounded scrolling viewport")
  guard let list=table.enclosingScrollView as? OverlayThumbScrollView else{fatalError("Missing actual popup overlay scroll")}
  check(!list.hasVerticalScroller && !list.overlayThumb.isHidden && !list.overlayThumb.isOpaque &&
    abs(list.overlayThumb.thumbRect.width-2.5)<0.01,"Long native searchable menu uses a thin trackless accent thumb")
  field.stringValue="Ничего похожего"; picker.controlTextDidChange(Notification(name:NSControl.textDidChangeNotification,object:field)); settle()
  check(table.numberOfRows==0 && long.frame.height < longHeight && descendants(root).contains{ ($0 as? NSTextField)?.stringValue=="Нет подходящих карт" && !$0.isHiddenOrHasHiddenAncestor },"No-match state resizes and explains empty results")
  field.stringValue="Карта 37"; picker.controlTextDidChange(Notification(name:NSControl.textDidChangeNotification,object:field))
  let handled=picker.control(field,textView:NSTextView(),doCommandBy:#selector(NSResponder.insertNewline(_:)))
  check(handled && presenter.selectedKey=="K37" && !trigger.isAccessibilityExpanded() && trigger.state == .on,"Return picks the filtered stable key; closes without clearing the real toggle")
  trigger.setButtonType(.momentaryChange); trigger.state = .off; trigger.showsSelection=false
  trigger.performClick(nil); settle()
  guard let open=formWindow()?.contentView,let add=descendants(open).compactMap({$0 as? NSButton}).first(where:{$0.identifier?.rawValue=="connectionsChoiceNew"}) else { fatalError("Create action missing") }
  add.performClick(nil); settle()
  check(presenter.created && !trigger.isAccessibilityExpanded(),"Creation closes and clears the trigger")
  trigger.performClick(nil); settle()
  let outside=NSEvent.mouseEvent(with:.leftMouseDown,location:CGPoint(x:6,y:6),modifierFlags:[],timestamp:0,windowNumber:window.windowNumber,context:nil,eventNumber:1,clickCount:1,pressure:1)!
  NSApp.sendEvent(outside); settle()
  check(!trigger.isAccessibilityExpanded() && formWindow()==nil,"Click outside clears the active menu anchor")
  trigger.performClick(nil); settle()
  let alternate=NSWindow(contentRect:NSRect(x:620,y:180,width:130,height:60),styleMask:[.titled],backing:.buffered,defer:false)
  alternate.isReleasedWhenClosed=false; alternate.makeKeyAndOrderFront(nil); settle()
  check(!trigger.isAccessibilityExpanded() && formWindow()==nil,"Changing key window dismisses the picker")
  alternate.orderOut(nil); window.makeKeyAndOrderFront(nil)
  trigger.performClick(nil); settle(); ModernDropdown.dismissAll()
  check(!trigger.isAccessibilityExpanded() && formWindow()==nil,"Profile lock can dismiss title-bearing child surfaces without leaving an open anchor")
}
// Exercise the shared real native scroll surface in both axes; no real user
// content or desktop input is involved. The alpha mask is drawn by the actual
// SidebarNotesScroller implementation, not a reconstruction of its design.
final class FlippedScrollDocument:NSView {override var isFlipped:Bool {true}}
let sharedScroll=OverlayThumbScrollView(frame:NSRect(x:0,y:0,width:320,height:190))
sharedScroll.borderType = .noBorder;sharedScroll.drawsBackground=false
sharedScroll.verticalScrollElasticity = .none;sharedScroll.horizontalScrollElasticity = .none
let scrollDocument=FlippedScrollDocument(frame:NSRect(x:0,y:0,width:900,height:850))
window.contentView=sharedScroll;window.setContentSize(NSSize(width:320,height:190));sharedScroll.documentView=scrollDocument
sharedScroll.installOverlayThumb(vertical:true,horizontal:true)
window.makeKeyAndOrderFront(nil);sharedScroll.tile();settle()
let vertThumb=sharedScroll.overlayThumb,horizThumb=sharedScroll.horizontalOverlayThumb,clip=sharedScroll.contentView
func resetScroll(){clip.scroll(to:.zero);sharedScroll.reflectScrolledClipView(clip);settle()}
func mask(_ thumb:SidebarNotesScroller)->(Int,Int,NSColor?) {
  let width=Int(ceil(thumb.bounds.width)),height=Int(ceil(thumb.bounds.height))
  guard let rep=NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:width,pixelsHigh:height,bitsPerSample:8,samplesPerPixel:4,
    hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0),let context=NSGraphicsContext(bitmapImageRep:rep) else{fatalError("Cannot render actual accent thumb mask")}
  let previousContext=NSGraphicsContext.current;NSGraphicsContext.current=context
  context.cgContext.clear(CGRect(x:0,y:0,width:width,height:height));thumb.draw(thumb.bounds)
  NSGraphicsContext.current=previousContext
  var minX=width,maxX=0,minY=height,maxY=0,strongest:NSColor?
  for y in 0..<height {for x in 0..<width {
    guard let pixel=rep.colorAt(x:x,y:y),pixel.alphaComponent>0.04 else{continue}
    minX=min(minX,x);maxX=max(maxX,x);minY=min(minY,y);maxY=max(maxY,y)
    if pixel.alphaComponent>(strongest?.alphaComponent ?? 0){strongest=pixel}
  }}
  return (strongest==nil ? 0:maxX-minX+1,strongest==nil ? 0:maxY-minY+1,strongest)
}
func dragThumb(_ thumb:SidebarNotesScroller,dx:CGFloat=0,dy:CGFloat=0) {
  let start=NSPoint(x:thumb.thumbRect.midX,y:thumb.thumbRect.midY)
  for (kind,point) in [(NSEvent.EventType.leftMouseDown,start),(.leftMouseDragged,NSPoint(x:start.x+dx,y:start.y+dy)),(.leftMouseUp,NSPoint(x:start.x+dx,y:start.y+dy))] {
    let event=NSEvent.mouseEvent(with:kind,location:thumb.convert(point,to:nil),modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,
      windowNumber:window.windowNumber,context:nil,eventNumber:1,clickCount:1,pressure:1)!
    switch kind {case .leftMouseDown:thumb.mouseDown(with:event);case .leftMouseDragged:thumb.mouseDragged(with:event);default:thumb.mouseUp(with:event)}
  }
  settle()
}
func sendScrollWheel(x:Int32,y:Int32){
  guard let cg=CGEvent(scrollWheelEvent2Source:nil,units:.pixel,wheelCount:2,wheel1:y,wheel2:x,wheel3:0) else{fatalError("No synthetic wheel event")}
  cg.location=window.convertPoint(toScreen:NSPoint(x:clip.frame.midX,y:clip.frame.midY))
  guard let event=NSEvent(cgEvent:cg) else{fatalError("No native wheel event")};sharedScroll.scrollWheel(with:event)
  RunLoop.main.run(until:Date().addingTimeInterval(0.35))
}
for theme in [NSAppearance.Name.aqua,.darkAqua] {
  application.appearance=NSAppearance(named:theme);window.appearance=application.appearance;resetScroll()
  check(!sharedScroll.hasVerticalScroller && !sharedScroll.hasHorizontalScroller &&
    abs(clip.frame.width-sharedScroll.bounds.width)<1 && abs(clip.frame.height-sharedScroll.bounds.height)<1 &&
    !vertThumb.isHidden && !horizThumb.isHidden && abs(vertThumb.thumbRect.width-2.5)<0.01 && abs(horizThumb.thumbRect.height-2.5)<0.01,
    "Both actual axes use 2.5pt overlays with full content viewport, no native tracks or gutters")
  check(!vertThumb.isOpaque && !horizThumb.isOpaque && !vertThumb.frame.intersects(horizThumb.frame),
    "Two overlay hit strips are transparent and do not compete at the corner")
  for thumb in [vertThumb,horizThumb] {
    let drawn=mask(thumb)
    let thickness=thumb.axis == .vertical ? drawn.0:drawn.1
    check(thickness>0 && thickness<=4 && drawn.2 != nil,"Actual drawn alpha mask has only a thin thumb and no background/track")
    let actual=drawn.2!.usingColorSpace(.sRGB)!,accent=ModernPalette.accent.usingColorSpace(.sRGB)!
    check(actual.alphaComponent>0.2 && abs(actual.redComponent-accent.redComponent)<0.06 &&
      abs(actual.greenComponent-accent.greenComponent)<0.06 && abs(actual.blueComponent-accent.blueComponent)<0.06,
      "Actual drawn thumb uses profile accent in current light/dark palette")
    let middle=thumb.convert(NSPoint(x:thumb.thumbRect.midX,y:thumb.thumbRect.midY),to:sharedScroll)
    let clear=thumb.convert(thumb.axis == .vertical ? NSPoint(x:thumb.bounds.midX,y:thumb.bounds.maxY-1):NSPoint(x:thumb.bounds.maxX-1,y:thumb.bounds.midY),to:sharedScroll)
    check(thumb.hitTest(middle)===thumb && thumb.hitTest(clear)==nil,"Expanded hit target catches only the thumb, never the clear track/content")
    check(thumb.accessibilityRole() == .scrollBar && thumb.isAccessibilityElement(),"Each real overlay has native scrollbar accessibility semantics")
  }
  let yBefore=clip.bounds.minY,vBefore=vertThumb.thumbRect.minY
  dragThumb(vertThumb,dy:34)
  check(clip.bounds.minY>yBefore && vertThumb.thumbRect.minY>vBefore && abs(clip.bounds.minX)<1,"Vertical thumb drag moves only actual vertical document offset")
  let xBefore=clip.bounds.minX,hBefore=horizThumb.thumbRect.minX,vertical=clip.bounds.minY
  dragThumb(horizThumb,dx:43)
  check(clip.bounds.minX>xBefore && horizThumb.thumbRect.minX>hBefore && abs(clip.bounds.minY-vertical)<1,"Horizontal thumb drag moves only actual horizontal document offset")
  resetScroll();sendScrollWheel(x:0,y:-80)
  check(clip.bounds.minY>0 && vertThumb.progress>0 && abs(clip.bounds.minX)<1,"Ordinary vertical wheel scrolling remains native and moves the overlay")
  let wheelY=clip.bounds.minY;sendScrollWheel(x:-80,y:0)
  check(clip.bounds.minX>0 && horizThumb.progress>0 && abs(clip.bounds.minY-wheelY)<1,"Ordinary horizontal gesture moves the other actual axis independently")
  resetScroll();let nativeKey=NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:[],timestamp:0,windowNumber:window.windowNumber,
    context:nil,characters:"",charactersIgnoringModifiers:"",isARepeat:false,keyCode:125)!
  vertThumb.keyDown(with:nativeKey);settle()
  check(clip.bounds.minY>0 && vertThumb.progress>0,"Actual keyboard Down moves vertical overlay/document")
  let oldX=clip.bounds.minX
  check(horizThumb.accessibilityPerformIncrement() && clip.bounds.minX>oldX,"VoiceOver increment invokes the real horizontal scrolling action")
  try snapshot(sharedScroll,theme == .aqua ? "scrollbar-two-axis-light.png":"scrollbar-two-axis-dark.png")
}
scrollDocument.frame.size=NSSize(width:900,height:90);sharedScroll.tile();sharedScroll.reflectScrolledClipView(clip);settle()
check(vertThumb.isHidden && !horizThumb.isHidden,"Only the genuinely overflowing axis remains visible when content height shrinks")
scrollDocument.frame.size=NSSize(width:80,height:90);sharedScroll.tile();sharedScroll.reflectScrolledClipView(clip);settle()
check(vertThumb.isHidden && horizThumb.isHidden && !sharedScroll.hasVerticalScroller && !sharedScroll.hasHorizontalScroller,
  "When both axes fit, both overlay thumbs disappear without switching to native tracks")

// One actual pointer policy, not a settings-only exception. A separate
// native panel exercises the same control policy as the main window.
@MainActor func verifyGlobalPointerDismissal() {
  PointerDismissal.install()
  let panel=NSPanel(contentRect:NSRect(x:120,y:140,width:360,height:220),styleMask:[.titled,.closable],backing:.buffered,defer:false)
  panel.isReleasedWhenClosed=false
  let content=NSView(frame:NSRect(x:0,y:0,width:360,height:220));panel.contentView=content
  let segment=ModernSegmentedControl(frame:NSRect(x:12,y:145,width:180,height:30))
  segment.segmentCount=2;segment.setLabel("Первый",forSegment:0);segment.setLabel("Второй",forSegment:1);segment.selectedSegment=1
  content.addSubview(segment)
  let field=NSTextField(frame:NSRect(x:12,y:85,width:180,height:26));field.stringValue="Учебный текст";content.addSubview(field)
  let scroll=SidebarNotesScroller(frame:NSRect(x:300,y:12,width:12,height:185))
  scroll.update(progress:0.4,proportion:0.5);content.addSubview(scroll)
  panel.makeKeyAndOrderFront(nil);settle()
  func blankClick() {
    let p=content.convert(NSPoint(x:235,y:42),to:nil)
    func event(_ type:NSEvent.EventType)->NSEvent {
      NSEvent.mouseEvent(with:type,location:p,modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,
        windowNumber:panel.windowNumber,context:nil,eventNumber:70,clickCount:1,pressure:type == .leftMouseDown ? 1:0)!
    }
    NSApp.sendEvent(event(.leftMouseDown));NSApp.sendEvent(event(.leftMouseUp));settle()
  }
  check(panel.makeFirstResponder(segment),"Detached segment accepts deliberate keyboard focus")
  blankClick()
  check(panel.firstResponder !== segment && segment.selectedSegment==1,"Outside pointer clears focus in an unrelated native panel, not the persistent segment value")
  check(panel.makeFirstResponder(scroll),"Overlay thumb remains keyboard accessible")
  blankClick()
  check(panel.firstResponder !== scroll && abs(scroll.progress-0.4)<0.001,"Outside pointer clears transient thumb engagement without moving the scroll position")
  check(panel.makeFirstResponder(field),"Real text input takes keyboard focus")
  guard let editor=panel.firstResponder as? NSTextView,editor.isFieldEditor else{fatalError("No native field editor")}
  editor.setSelectedRange(NSRange(location:0,length:editor.string.utf16.count))
  blankClick()
  check(panel.firstResponder !== editor && field.stringValue=="Учебный текст","Passive click ends field focus and selection without erasing its value")
  panel.orderOut(nil);window.makeKeyAndOrderFront(nil)
}
MainActor.assumeIsolated {verifyGlobalPointerDismissal()}

// Present the annual calendar in isolation, using an explicit synthetic
// snapshot. Persistence, cutoff and real document/task routes are exercised
// independently by ProfileActivity and PrivateProfileFlow.
@MainActor func verifyAnnualCalendar() throws {
  func annualCheck(_ assertion:@autoclosure @MainActor ()->Bool,_ message:String){
    let passed=assertion()
    check(passed,message)
  }
  let fakeID=UUID()
  let fixtureProfile=try JSONDecoder().decode(LocalProfile.self,from:JSONSerialization.data(withJSONObject:[
    "schemaVersion":1,"id":fakeID.uuidString,"revision":0,"displayName":"Учебный профиль","avatar":"leaf.fill",
    "accent":"olive","lockEnabled":false,"autoLockMinutes":0]))
  var fixtureCalendar=Calendar(identifier:.gregorian)
  fixtureCalendar.timeZone=TimeZone(secondsFromGMT:0)!
  let today=fixtureCalendar.date(from:DateComponents(year:2024,month:3,day:2,hour:12))!
  let dateKeys=(0..<365).reversed().map{offset in
    ProfileActivityStore.day(fixtureCalendar.date(byAdding:.day,value:-offset,to:today)!,timeZone:fixtureCalendar.timeZone)
  }
  let knownStart="2024-02-28", todayKey=dateKeys.last!
  let noteCreated=ProfileActivityEntry(eventID:UUID(),id:UUID(),targetKind:.note,kind:.noteCreated,date:today,day:todayKey)
  let noteEdited=ProfileActivityEntry(eventID:UUID(),id:UUID(),targetKind:.note,kind:.noteEdited,date:today,day:todayKey)
  let taskCompleted=ProfileActivityEntry(eventID:UUID(),id:UUID(),targetKind:.dayTask,kind:.taskCompleted,date:today,day:todayKey)
  let events=[noteCreated,noteEdited,taskCompleted]
  let year=ProfileActivitySnapshot(startedAt:fixtureCalendar.date(from:DateComponents(year:2024,month:2,day:28)),
    trackingStartDay:knownStart,todayDay:todayKey,periodStartDay:dateKeys.first!,timeZoneID:fixtureCalendar.timeZone.identifier,
    created:[noteCreated],edited:[noteEdited],completed:[taskCompleted],activities:events,activeDays:[todayKey],calendar:[todayKey:events])
  let scope=ProfileLibraryScope(profileID:fakeID,libraryID:UUID(),device:1,inode:1,birthSecond:0,birthNanosecond:0)
  var openedActivity:ProfileActivityEntry?
  let profile=ProfilePageView(profile:fixtureProfile,scope:scope,actions:ProfilePageActions(
    activity:{year},resolveActivity:{entry in ProfilePageItemDisplay(title:"Учебная запись "+entry.kind.rawValue)},
    openActivity:{openedActivity=$0},recent:{[]},openRecent:{_ in},save:{_ in fatalError("Presentation regression must not save")},
    photoData:{_ in nil},reload:{},back:{},account:{}))
  window.contentView=profile
  func profileView(_ id:String,visible:Bool=true)->NSView? {
    descendants(profile).first{$0.identifier?.rawValue==id && (!visible || !$0.isHiddenOrHasHiddenAncestor)}
  }
  func dayButton(_ key:String)->NSButton {
    guard let button=profileView("profile.page.day."+key) as? NSButton else{fatalError("Missing actual annual cell "+key)}
    return button
  }
  func keyEvent(_ code:UInt16)->NSEvent {
    NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,
      windowNumber:window.windowNumber,context:nil,characters:"",charactersIgnoringModifiers:"",isARepeat:false,keyCode:code)!
  }
  for (theme,width) in [(NSAppearance.Name.darkAqua,CGFloat(1000)),(.aqua,CGFloat(640))] {
    application.appearance=NSAppearance(named:theme);window.appearance=application.appearance
    window.setContentSize(NSSize(width:width,height:640));window.makeKeyAndOrderFront(nil)
    profile.refreshData();profile.layoutSubtreeIfNeeded();settle();profile.layoutSubtreeIfNeeded()
    guard let grid=profileView("profile.page.heatmap") as? ProfileHeatmapView,let doc=grid.documentView else{fatalError("Missing actual annual horizontal calendar")}
    let dates=descendants(doc).compactMap{$0 as? NSButton}.filter{$0.identifier?.rawValue.hasPrefix("profile.page.day.")==true}
    let rendered=dates.compactMap{$0.identifier?.rawValue}.sorted()
    annualCheck(dates.count==365 && rendered==dateKeys.map{"profile.page.day."+$0} &&
      rendered.contains("profile.page.day.2024-02-29"),"All 365 exact local dates, including leap day, remain in annual chart at \(width)pt")
    annualCheck(dates.allSatisfy{abs($0.bounds.width-14)<0.1 && abs($0.bounds.height-14)<0.1},
      "A narrower window clips the same fixed 14pt cells instead of dropping/shrinking dates")
    let xs=Array(Set(dates.map{$0.frame.minX})).sorted(),ys=Array(Set(dates.map{$0.frame.minY})).sorted()
    annualCheck(xs.count>=52 && xs.count<=53 && ys.count==7 && zip(xs,xs.dropFirst()).allSatisfy{pair in abs(pair.1-pair.0-17)<0.1} &&
      zip(ys,ys.dropFirst()).allSatisfy{pair in abs(pair.1-pair.0-17)<0.1},"365 cells form one continuous week-column layout with 3pt gaps")
    let cellBottom=dates.map{$0.convert($0.bounds,to:doc).maxY}.max()!
    let months=descendants(doc).compactMap{$0 as? NSTextField}.filter{$0.identifier?.rawValue.hasPrefix("profile.page.month.")==true}
      .sorted{$0.frame.minX<$1.frame.minX}
    annualCheck(months.count>=11 && months.allSatisfy{$0.convert($0.bounds,to:doc).minY>cellBottom} &&
      zip(months,months.dropFirst()).allSatisfy{pair in pair.0.frame.maxX<=pair.1.frame.minX},"Quiet month captions sit only below the cells and never overlap")
    let labels=descendants(profile).compactMap{$0 as? NSTextField}.filter{!$0.isHiddenOrHasHiddenAncestor}.map(\.stringValue)
    annualCheck(profileView("profile.page.period",visible:false)==nil && !labels.contains("Период") && !labels.contains("Пн") &&
      !labels.contains(where:{$0.localizedCaseInsensitiveContains("Начало учёта") || $0.localizedCaseInsensitiveContains("Меньше") || $0.localizedCaseInsensitiveContains("Больше")}),
      "No period/range, weekday legend or tracking-start line is displayed; old saved period does not narrow the annual calendar")
    let maxOffset=max(0,doc.bounds.width-grid.contentView.bounds.width)
    let gridThumb=grid.horizontalOverlayThumb
    annualCheck(!grid.hasHorizontalScroller && !grid.hasVerticalScroller && maxOffset>0 && !gridThumb.isHidden && !gridThumb.isOpaque &&
      abs(gridThumb.thumbRect.height-2.5)<0.01 && abs(grid.contentView.frame.height-grid.bounds.height)<=1 &&
      abs(grid.contentView.bounds.minX-maxOffset)<=1,"Actual newest dates are pinned with a 2.5pt trackless horizontal accent thumb")
    dragThumb(gridThumb,dx:-30)
    annualCheck(grid.contentView.bounds.minX<maxOffset-1,"Actual annual chart can be dragged using its real horizontal thumb")
    grid.contentView.scroll(to:NSPoint(x:maxOffset,y:0));grid.reflectScrolledClipView(grid.contentView)
    RunLoop.main.run(until:Date().addingTimeInterval(0.18))
    let todayButton=dayButton(todayKey), unknown=dayButton(dateKeys.first!), zero=dayButton("2024-03-01")
    annualCheck((todayButton.accessibilityLabel() ?? "").contains("Создано заметок: 1") &&
      (todayButton.accessibilityLabel() ?? "").contains("Изменено заметок: 1") &&
      (todayButton.accessibilityLabel() ?? "").contains("Выполнено задач: 1") &&
      (unknown.accessibilityLabel() ?? "").contains("До начала учёта") &&
      (zero.accessibilityLabel() ?? "").contains("Создано заметок: 0"),"Accessible cells retain exact separate action counts and distinguish unknown from known zero")
    annualCheck(profileView("profile.page.day.tooltip")==nil,"Idle annual chart has no permanent inspection row")
    func verifyTip(_ suffix:String){
      guard let tip=profileView("profile.page.day.tooltip"),let text=profileView("profile.page.day.inspection") as? NSTextField else{fatalError("Missing actual date inspection tooltip")}
      annualCheck(text.stringValue.hasSuffix(" · "+suffix) && !text.stringValue.contains("Создано") && !text.stringValue.contains("Изменено") &&
        tip.bounds.height<=24.1 && grid.contentView.bounds.contains(tip.convert(tip.bounds,to:doc)) &&
        tip.hitTest(NSPoint(x:tip.bounds.midX,y:tip.bounds.midY))==nil,"Compact date + count tooltip, hitless and contained in actual viewport: "+suffix)
    }
    for (id,caption) in [("created","Создано заметок"),("edited","Изменено заметок"),("tasks","Выполнено задач")] {
      guard let metric=profileView("profile.page.metric."+id) as? ProfileFigureView else{fatalError("Missing static annual figure")}
      annualCheck(metric.accessibilityRole() == .staticText && metric.accessibilityLabel()==caption && metric.accessibilityValue() as? String == "1" &&
        !metric.acceptsFirstResponder && !descendants(metric).contains(where:{$0 is NSButton}),"Annual figure is static accessible text, not an annual list button: "+caption)
    }
    func movePointer(_ button:NSButton){
      let pt=button.convert(NSPoint(x:7,y:7),to:nil)
      let move=NSEvent.mouseEvent(with:.mouseMoved,location:pt,modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,
        windowNumber:window.windowNumber,context:nil,eventNumber:1,clickCount:0,pressure:0)!
      grid.mouseMoved(with:move);settle()
    }
    movePointer(todayButton);annualCheck(grid.hoveredDayKey==todayKey,"One viewport tracker highlights actual current day");verifyTip("3 действия")
    movePointer(zero);annualCheck(grid.hoveredDayKey=="2024-03-01","Pointer moves to second day without leaving stale previous hover");verifyTip("0 действий")
    // A real native scroll phase and momentum continuation must retain the
    // horizontal gesture axis even when its later vertical component dominates.
    guard let outer=grid.enclosingScrollView,outer !== grid else{fatalError("Missing independent outer profile scroll")}
    let outerOffset=outer.contentView.bounds.origin.y,gridBeforeWheel=grid.contentView.bounds.minX
    func scrollGesture(phase:Int64,momentum:Int64,x:Int32,y:Int32){
      let cg=CGEvent(scrollWheelEvent2Source:nil,units:.pixel,wheelCount:2,wheel1:y,wheel2:x,wheel3:0)!
      cg.setIntegerValueField(.scrollWheelEventScrollPhase,value:phase)
      cg.setIntegerValueField(.scrollWheelEventMomentumPhase,value:momentum)
      cg.location=window.convertPoint(toScreen:todayButton.convert(NSPoint(x:7,y:7),to:nil))
      let event=NSEvent(cgEvent:cg)!
      if phase==1 {annualCheck(event.phase.contains(.began),"Synthetic native input exposes real scroll-began phase")}
      if momentum==1 {annualCheck(event.momentumPhase.contains(.began),"Synthetic continuation exposes native momentum-began phase")}
      grid.scrollWheel(with:event)
    }
    scrollGesture(phase:1,momentum:0,x:80,y:-4)
    scrollGesture(phase:2,momentum:0,x:4,y:-90)
    scrollGesture(phase:4,momentum:0,x:0,y:0)
    scrollGesture(phase:0,momentum:1,x:12,y:-60)
    scrollGesture(phase:0,momentum:2,x:12,y:-60)
    scrollGesture(phase:0,momentum:3,x:0,y:0)
    annualCheck(grid.hoveredDayKey==nil && grid.hoverSuppressed && profileView("profile.page.day.tooltip")==nil,
      "Native input/momentum movement clears hover and suppresses stale tooltip while viewport moves")
    RunLoop.main.run(until:Date().addingTimeInterval(0.28))
    annualCheck(grid.contentView.bounds.minX<gridBeforeWheel-1 && abs(outer.contentView.bounds.origin.y-outerOffset)<1,
      "Horizontal gesture remains horizontal through momentum, without dragging the entire profile vertically")
    grid.contentView.scroll(to:NSPoint(x:maxOffset,y:0));grid.reflectScrolledClipView(grid.contentView)
    RunLoop.main.run(until:Date().addingTimeInterval(0.18))
    annualCheck(!grid.hoverSuppressed,"Actual viewport movement settles without continuously rebuilding its hover tracker")
    movePointer(todayButton);verifyTip("3 действия")
    let exited=NSEvent.enterExitEvent(with:.mouseExited,location:todayButton.convert(NSPoint(x:7,y:7),to:nil),modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,
      windowNumber:window.windowNumber,context:nil,eventNumber:2,trackingNumber:1,userData:nil)!
    grid.mouseExited(with:exited);settle()
    annualCheck(grid.hoveredDayKey==nil && profileView("profile.page.day.tooltip")==nil,"Pointer exit removes the compact inspection and all stale hover state")
    _=window.makeFirstResponder(todayButton);settle();verifyTip("3 действия")
    todayButton.keyDown(with:keyEvent(126));settle()
    annualCheck(window.firstResponder===zero,"Actual keyboard Up focuses the previous calendar date without selecting its detail")
    verifyTip("0 действий")
    _=window.makeFirstResponder(todayButton);settle()
    // Walk the genuine keyboard route backwards until selection is offscreen.
    for _ in 0..<52 { (window.firstResponder as? NSButton)?.keyDown(with:keyEvent(123)) }
    settle();let firstKey=String((window.firstResponder as? NSButton)?.identifier?.rawValue.dropFirst("profile.page.day.".count) ?? "")
    annualCheck(firstKey==dateKeys.first! && grid.contentView.bounds.minX<=1 && grid.contentView.bounds.contains(unknown.frame),
      "Keyboard navigation reaches the oldest real day and scrolls the horizontal chart to reveal it")
    verifyTip("Нет данных")
    grid.contentView.scroll(to:NSPoint(x:maxOffset,y:0));grid.reflectScrolledClipView(grid.contentView);settle()
    annualCheck(grid.contentView.bounds.minX>=maxOffset-1 && grid.contentView.bounds.contains(todayButton.frame),"Native horizontal clip scroll reaches newest date without altering the annual grid")
    _=window.makeFirstResponder(todayButton);todayButton.keyDown(with:keyEvent(36));settle()
    annualCheck(events.allSatisfy{profileView("profile.page.day.event."+$0.eventID.uuidString) is NSButton},"Return on actual day opens separate creation/edit/completion details")
    let routed=profileView("profile.page.day.event."+noteCreated.eventID.uuidString) as! NSButton
    routed.performClick(nil);annualCheck(openedActivity==noteCreated,"Actual day action forwards the exact presentation event rather than a coincidental cell")
    try snapshot(profile,theme == .aqua ? "profile-annual-narrow-light.png":"profile-annual-wide-dark.png")
    // Static figures intentionally have no action; repeating the real day
    // route closes its detail before the next theme's independent inspection.
    todayButton.performClick(nil);window.makeFirstResponder(nil);settle()
    annualCheck(profileView("profile.page.day.detail")==nil,"Repeating the selected day closes its detail without using clickable counters")
    // Exercise the installed app-wide event policy via real window events.
    // A cell click selects its day. Clicking passive profile chrome must
    // dismiss both the native focus ring AND the independently selected day.
    func mouse(_ type:NSEvent.EventType,_ point:NSPoint)->NSEvent {
      NSEvent.mouseEvent(with:type,location:point,modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,
        windowNumber:window.windowNumber,context:nil,eventNumber:81,clickCount:1,
        pressure:type == .leftMouseDown ? 1:0)!
    }
    let cellPoint=todayButton.convert(NSPoint(x:7,y:7),to:nil)
    let down=mouse(.leftMouseDown,cellPoint)
    // The inactive accessory test process cannot receive a physical pointer
    // click to track a native NSButton. Feed the actual window-coordinate
    // event through the shared policy, then dispatch its native button action.
    // The outside click below goes through NSApp.sendEvent and the monitor.
    PointerDismissal.handle(down)
    _=window.makeFirstResponder(todayButton)
    todayButton.performClick(nil);settle()
    annualCheck(profileView("profile.page.day.detail") != nil && todayButton.state == .on,
      "Pointer policy and native button action select the calendar day")
    grid.mouseExited(with:exited);settle()
    annualCheck(profileView("profile.page.day.tooltip")==nil,"Mouse focus alone does not resurrect hover inspection outside the viewport")
    let heading=descendants(profile).compactMap{$0 as? NSTextField}.first{$0.stringValue=="Активность"}!
    let outside=heading.convert(NSPoint(x:heading.bounds.midX,y:heading.bounds.midY),to:nil)
    NSApp.postEvent(mouse(.leftMouseUp,outside),atStart:true)
    NSApp.sendEvent(mouse(.leftMouseDown,outside));settle()
    annualCheck(window.firstResponder !== todayButton && todayButton.state == .off &&
      profileView("profile.page.day.detail")==nil && profileView("profile.page.day.tooltip")==nil,
      "Actual outside click clears selected calendar detail, focus ring and tooltip together")
  }
}
try MainActor.assumeIsolated {try verifyAnnualCalendar()}
window.orderOut(nil)
ModernPalette.profileAccentChoice=previous
print("PASS ProfilePresentation: \(count) checks (native popups, AX/keyboard, adaptive lists, annual fixed-size calendar, custom/system accent contrast).")
