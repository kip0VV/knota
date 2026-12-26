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
    for value in ["system","default","violet","blue","teal","orange","pink","#000000","#FFFFFF","#161618","#F0F1F4","#ff00ee"] {
      let accent=ModernPalette.resolvedAccent(value,dark:theme,contrastEnhanced:highContrast)
      let surface=ModernPalette.color(theme ? "#29292D":"#F0F1F4")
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
window.orderOut(nil)
ModernPalette.profileAccentChoice=previous
print("PASS ProfilePresentation: \(count) checks (native popups, AX/keyboard, adaptive lists, custom/system accent contrast).")
