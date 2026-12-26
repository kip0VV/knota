import Cocoa
import WebKit

// Two genuinely separate native app processes share only an isolated test
// domain, library and profile registry. Never touch the installed bundle,
// actual notes, keychain, notifications, clipboard, or WidgetKit permissions.
setbuf(stdout,nil)
let domain="io.github.kip0vv.SimpleNotes.settings-redesign-qa"
precondition(Bundle.main.bundleIdentifier==domain)
let fm=FileManager.default, defaults=UserDefaults.standard
guard let raw=ProcessInfo.processInfo.environment["KNOTA_SETTINGS_FIXTURE"] else { fatalError("Missing fixture") }
let supplied=URL(fileURLWithPath:raw,isDirectory:true).standardizedFileURL, fixture=supplied.resolvingSymlinksInPath()
let temp=URL(fileURLWithPath:"/tmp",isDirectory:true).resolvingSymlinksInPath()
let values=try supplied.resourceValues(forKeys:[.isDirectoryKey,.isSymbolicLinkKey])
precondition(fixture.lastPathComponent.hasPrefix("KnotaSettingsRedesign-") &&
 fixture.deletingLastPathComponent().path==temp.path && values.isDirectory==true && values.isSymbolicLink != true,
 "Refusing non-synthetic settings fixture")
let cold=CommandLine.arguments.contains("--cold")
let library=fixture.appendingPathComponent("Учебная библиотека",isDirectory:true)
let note=library.appendingPathComponent("Учебная заметка.md")
let text="# Синтетическая заметка\n\nONLY_NOTE_SECRET_TOKEN_8A3C\n\n"+(0..<40).map{"## Раздел \($0)\n\nДлинный учебный текст для проверки места чтения."}.joined(separator:"\n\n")
let registry=LocalProfileStore(directory:fixture.appendingPathComponent("Registry",isDirectory:true))
struct Expected:Codable {let profileID:UUID;let documentID:UUID;let processID:Int32;let bytes:Data;let layout:Data;let untouchedGrid:String;let editorStyle:Data;let fontName:String;let fontSize:Double}
let expectedFile=fixture.appendingPathComponent("expected.json")
var count=0
@MainActor func verified(_ value:@autoclosure @MainActor () throws->Bool,_ message:String,line:UInt=#line) {
  do{guard try value() else{fatalError("FAIL SettingsRedesign \(line): "+message)};count+=1;print("PASS \(count): "+message)}
  catch{fatalError("FAIL SettingsRedesign \(line): \(error) — "+message)}
}
func spin(_ time:Double=0.16){RunLoop.current.run(until:Date().addingTimeInterval(time))}
@MainActor func wait(_ label:String,timeout:Double=8,_ predicate:@MainActor ()->Bool){
  let limit=Date().addingTimeInterval(timeout)
  while !predicate() && Date()<limit{spin(0.03)}
  verified(predicate(),label)
}
func views(_ v:NSView)->[NSView]{[v]+v.subviews.flatMap(views)}
func find(_ id:String,_ root:NSView,visible:Bool=true)->NSView?{
  views(root).first{($0.identifier?.rawValue==id || $0.accessibilityIdentifier()==id) && (!visible || !$0.isHiddenOrHasHiddenAncestor)}
}
func output(_ root:NSView,_ title:String){
  guard let destination=ProcessInfo.processInfo.environment["KNOTA_SETTINGS_SNAPSHOTS"],!root.bounds.isEmpty else{return}
  root.layoutSubtreeIfNeeded();root.displayIfNeeded()
  guard let rep=root.bitmapImageRepForCachingDisplay(in:root.bounds) else{fatalError("Missing bitmap for "+title)}
  root.cacheDisplay(in:root.bounds,to:rep)
  try! rep.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:destination).appendingPathComponent(title+".png"))
  print("SNAPSHOT",title,root.bounds)
}
@MainActor func click(_ id:String,_ root:NSView){
  guard let button=find(id,root) as? NSButton else{fatalError("Missing actual button "+id)}
  _=button.scrollToVisible(button.bounds);root.layoutSubtreeIfNeeded();spin()
  verified(button.isEnabled && button.target != nil && button.action != nil,"Reachable action "+id)
  button.performClick(nil);spin()
}
@MainActor func choose(_ id:String,_ option:String,_ root:NSView,expectSelection:Bool=true){
  guard let button=find(id,root) as? ModernPopUpButton else{fatalError("Missing actual selector "+id)}
  _=button.scrollToVisible(button.bounds);root.layoutSubtreeIfNeeded();spin()
  button.performClick(nil);spin()
  let rows=NSApp.windows.filter(\.isVisible).compactMap(\.contentView).flatMap(views).compactMap{$0 as? NSButton}
    .filter{String(describing:type(of:$0))=="DropdownRow" && $0.isEnabled && $0.accessibilityLabel()==option}
  verified(rows.count==1,"Actual selector \(id) contains option \(option)")
  rows[0].performClick(nil);spin()
  if expectSelection {verified(button.titleOfSelectedItem==option,"Actual selected value "+option)}
}
@MainActor func eval(_ js:String,_ view:WKWebView)->Any?{
  var done=false,value:Any?,failure:Error?
  view.evaluateJavaScript(js){v,e in value=v;failure=e;done=true}
  wait("WebKit responds to actual document probe"){done}
  verified(failure==nil,"JavaScript completed")
  return value
}
@MainActor func modalAction(title:String,name:String?=nil,_ perform:()->Void){
  var responded=false,observed:NSWindow?,observedAt=Date()
  let timer=Timer(timeInterval:0.05,repeats:true){ timer in
    guard let window=NSApp.modalWindow,let content=window.contentView else{observed=nil;return}
    if observed !== window {observed=window;observedAt=Date();print("MODAL OBSERVED",window.windowNumber,window.isVisible)}
    let elements=views(content),buttons=elements.compactMap{$0 as? NSButton}
    if !responded,let button=buttons.first(where:{$0.title==title && $0.isEnabled}),let action=button.action {
      if let name {
        guard let field=elements.compactMap({$0 as? NSTextField}).first(where:{$0.isEditable && !$0.isHiddenOrHasHiddenAncestor}) else{return}
        field.stringValue=name;field.currentEditor()?.string=name;window.makeFirstResponder(button)
      }
      responded=true
      print("MODAL ACTION",title,"after",Date().timeIntervalSince(observedAt))
      _=NSApp.sendAction(action,to:button.target,from:button)
      return
    }
    if Date().timeIntervalSince(observedAt)>20 {
      print("MODAL TIMEOUT",buttons.map(\.title));timer.invalidate();NSApp.abortModal()
    }
  }
  RunLoop.current.add(timer,forMode:.modalPanel);RunLoop.current.add(timer,forMode:.common)
  defer{timer.invalidate()}
  perform()
  verified(responded,"Actual modal accepted: "+title)
}
@MainActor func modal(_ id:String,_ root:NSView,title:String,name:String?=nil){
  modalAction(title:title,name:name){click(id,root)}
}
@MainActor func run() throws {
  let profileID:UUID
  if !cold {
    let emptyFixture = try fm.contentsOfDirectory(atPath:fixture.path).isEmpty
    precondition(emptyFixture,"Seed fixture must be empty")
    defaults.removePersistentDomain(forName:domain)
    try fm.createDirectory(at:library,withIntermediateDirectories:true)
    try text.write(to:note,atomically:true,encoding:.utf8)
    _=try NoteLinkIdentity.ensure(for:note,root:library)
    try "Второй синтетический текст.".write(to:library.appendingPathComponent("Вторая заметка.md"),atomically:true,encoding:.utf8)
    let local=try registry.create(displayName:"Учебный профиль QA",avatar:"leaf.fill")
    profileID=local.id
    _=try registry.attach(library:library,profileID:profileID,confirmed:true)
    defaults.set(library.path,forKey:"notesDirectory")
    // Existing preferences as if installed before reorganization. Missing
    // values below are deliberately left missing to test unchanged defaults.
    defaults.set(true,forKey:"startupShowHome");defaults.set("light",forKey:"appearance")
    defaults.set(true,forKey:"noteReadableWidth");defaults.set(1.0,forKey:"noteZoom")
    defaults.set(false,forKey:"notificationsEnabled");defaults.set(false,forKey:"widgetEnabled")
    defaults.set(false,forKey:"calendarIntegrationEnabled");defaults.set(false,forKey:"prioritizeFavoriteNotes")
    defaults.set("dense",forKey:"freeCanvas.grid")
  } else {
    let saved=try JSONDecoder().decode(Expected.self,from:Data(contentsOf:expectedFile))
    verified(saved.processID != ProcessInfo.processInfo.processIdentifier,"Cold check is genuinely another process")
    let reloaded = try registry.load()
    precondition(defaults.string(forKey:"notesDirectory")==library.path && reloaded?.id==saved.profileID,
                 "Refusing non-seeded library or profile")
    profileID=saved.profileID
  }
  let original=try Data(contentsOf:note)
  let app=NotesApp();app.profileStore=registry;app.pendingRegularWindow=true
  app.applicationDidFinishLaunching(Notification(name:NSApplication.didFinishLaunchingNotification))
  wait("Actual synthetic library indexed"){app.findNode(note,in:app.allNotes) != nil}
  let w=app.window!, ws=app.floatingWorkspace!
  NSApp.activate(ignoringOtherApps:true);w.makeKeyAndOrderFront(nil);spin()
  if cold {verified(!app.isHomeVisible,"Stored startup choice restores last workspace instead of Home")}
  app.openNote(note);ws.setSidebarVisible(true);spin()
  let wide=NSSize(width:1160,height:760)
  w.setContentSize(wide);spin()
  let originalWindowFrame=w.frame
  let originalContent=w.contentView!.bounds
  func sameRect(_ a:NSRect,_ b:NSRect)->Bool {
    abs(a.minX-b.minX)<=1 && abs(a.minY-b.minY)<=1 && abs(a.width-b.width)<=1 && abs(a.height-b.height)<=1
  }
  verified(abs(originalContent.width-wide.width)<=1 && abs(originalContent.height-wide.height)<=1,
    "Actual original note window has requested 1160×760 content before entering Settings")
  app.showSettings();spin()
  let settings=app.settingsController!, root=settings.workspaceSettingsView,tabs=settings.workspaceTabs!, nav=settings.navigation
  verified(ws.isSettingsVisible && root.window===w && settings.presentingWindow===w && settings.window?.isVisible != true,
    "Settings actually replaces the existing workspace in the main window")
  func checkWindow(_ requested:NSSize,_ stage:String) {
    let content=w.contentView!
    let expectedFrameSize=w.frameRect(forContentRect:NSRect(origin:.zero,size:requested)).size
    if !sameRect(root.frame,content.bounds) || abs(content.bounds.width-requested.width)>1 ||
      abs(content.bounds.height-requested.height)>1 || abs(w.frame.width-expectedFrameSize.width)>1 || abs(w.frame.height-expectedFrameSize.height)>1 {
      print("ACTUAL SETTINGS WINDOW",stage,"requested content",requested,"actual root",root.frame,"actual parent",content.bounds,"actual window",w.frame,"expected frame size",expectedFrameSize)
    }
    verified(root.superview===content && sameRect(root.frame,content.bounds) &&
      abs(content.bounds.width-requested.width)<=1 && abs(content.bounds.height-requested.height)<=1 &&
      abs(w.frame.width-expectedFrameSize.width)<=1 && abs(w.frame.height-expectedFrameSize.height)<=1,
      "Actual Settings fills original main window without implicit resize: "+stage)
    guard let pane=find("settings.contentPane",root) as? SettingsContentPane,let layer=pane.layer else{fatalError("Missing rounded actual settings content pane")}
    let navRect=nav.convert(nav.bounds,to:root),paneRect=pane.convert(pane.bounds,to:root)
    verified(tabs.superview===pane && abs(paneRect.minX-navRect.maxX)<=1 && abs(paneRect.maxX-root.bounds.maxX)<=1 &&
      abs(paneRect.minY-root.bounds.minY)<=1 && abs(paneRect.maxY-root.bounds.maxY)<=1 &&
      layer.cornerRadius==ModernSpacing.md && layer.maskedCorners==[.layerMinXMinYCorner,.layerMinXMaxYCorner] && layer.masksToBounds &&
      !root.subviews.contains{($0 as? NSBox)?.boxType == .separator},
      "Actual content pane softly rounds both leading corners, retains flush space and no full-height divider: "+stage)
  }
  checkWindow(wide,"first opening")
  verified(sameRect(w.frame,originalWindowFrame),"Opening Settings preserves preexisting main frame and origin")
  click("settings.returnToApp",root)
  verified(!ws.isSettingsVisible && sameRect(w.frame,originalWindowFrame) && sameRect(w.contentView!.bounds,originalContent),
    "Back without any explicit resize retains the original note window frame and content bounds")
  app.showSettings();spin()
  checkWindow(wide,"reopening")
  verified(sameRect(w.frame,originalWindowFrame),"A second Settings visit does not move or shrink the existing main window")
  let expectedPages:[(String,String)]=[("Общие","Общие"),("Оформление","Внешний вид"),
    ("Редактор","Редактор и чтение"),("Библиотека","Библиотека и хранение"),
    ("Планирование","Планирование"),("Интеграции","Виджеты"),("Горячие клавиши","Сочетания клавиш"),
    ("Экспорт PDF","Экспорт"),("Профиль","Учётная запись")]
  verified(tabs.tabViewItems.count==9 && expectedPages.allSatisfy{pair in
    tabs.tabViewItems.contains{($0.identifier as? String)==pair.0 && $0.label==pair.1}},
    "All nine distinct Settings pages exist without a redundant workspace page")
  func page(_ id:String)->SettingsPageScrollView {
    click("settings.section."+id,root)
    guard let item=tabs.selectedTabViewItem, (item.identifier as? String)==id,
      let page=item.view as? SettingsPageScrollView else{fatalError("Wrong page "+id)}
    page.layoutSubtreeIfNeeded();return page
  }
  func requireRows(_ ids:[String],in page:SettingsPageScrollView){
    for id in ids{verified(find(id,page,visible:false) != nil,"Actual setting is preserved: "+id)}
  }
  func selectQuery(_ query:String,_ expectedSection:String,_ rowID:String){
    let field=find("settings.search",root) as! NSSearchField
    let table=find("settings.search.results",root,visible:false) as! NSTableView
    w.makeFirstResponder(field);spin()
    field.stringValue=query;field.currentEditor()?.string=query
    field.delegate?.controlTextDidChange?(Notification(name:NSControl.textDidChangeNotification,object:field));spin()
    verified(table.numberOfRows>0 && table.numberOfRows==nav.searchResults.count,"Native setting search produces actual rows for "+query)
    guard let index=nav.searchResults.firstIndex(where:{$0.sectionID==expectedSection && $0.anchor?.identifier?.rawValue==rowID}),
      let ed=field.currentEditor() as? NSTextView,let delegate=field.delegate else{fatalError("Missing registered setting "+rowID)}
    // Keyboard selection of the actual result, not a direct invocation of its model.
    let down=NSSelectorFromString("moveDown:"),up=NSSelectorFromString("moveUp:")
    for _ in 0..<max(0,index-table.selectedRow){verified(delegate.control?(field,textView:ed,doCommandBy:down)==true,"Down navigates setting results")}
    for _ in 0..<max(0,table.selectedRow-index){verified(delegate.control?(field,textView:ed,doCommandBy:up)==true,"Up navigates setting results")}
    verified(table.selectedRow==index,"Keyboard selects the matching real setting")
    let cell=table.view(atColumn:0,row:index,makeIfNecessary:true)
    let result=nav.searchResults[index]
    verified((cell?.accessibilityLabel() ?? "").contains(result.title) &&
      (cell?.accessibilityLabel() ?? "").contains(result.sectionTitle),"Result identifies both parameter and its section")
    verified(delegate.control?(field,textView:ed,doCommandBy:NSSelectorFromString("insertNewline:"))==true,"Return reveals selected parameter")
    spin(0.05)
    guard let revealed=nav.lastRevealedParameter,let row=revealed.anchor,
      let target=tabs.selectedTabViewItem?.view as? SettingsPageScrollView,let doc=target.documentView else{fatalError("Missing revealed row")}
    func highlighted()->Bool {
      if let form=row as? SettingsFormRow{return form.searchHighlightVisible}
      if let profile=row as? SettingsProfileRow{return profile.searchHighlightVisible}
      fatalError("Missing real searchable setting row "+rowID)
    }
    verified(revealed.id==result.id && (tabs.selectedTabViewItem?.identifier as? String)==expectedSection &&
      field.stringValue.isEmpty,"Return clears query and opens exact section")
    let rowRect=row.convert(row.bounds,to:doc),visible=target.documentVisibleRect
    verified(rowRect.intersects(visible) && highlighted(),"Actual revealed setting is scrolled into view and briefly highlighted")
    output(root,cold ? "cold-search" : "search-"+rowID.replacingOccurrences(of:".",with:"-"))
    spin(1.45)
    verified(!highlighted(),"Search highlight returns to neutral, not a latched selection")
  }
  func verifyAccountRow(_ p:SettingsPageScrollView){
    guard let identity=find("settings.account.openPage",p) as? SettingsProfileRow,
      let name=find("settings.profile.name",identity) as? NSTextField,let doc=p.documentView else{fatalError("Missing actual clickable profile identity")}
    let frame=identity.convert(identity.bounds,to:doc),nameFrame=name.convert(name.bounds,to:doc)
    let lane=p.contentStack.convert(p.contentStack.bounds,to:doc)
    verified(identity.isEnabled && identity.target != nil && identity.action != nil &&
      identity.acceptsFirstResponder && name.stringValue=="Учебный профиль QA" && identity.avatarView.image != nil &&
      !identity.nameField.isAccessibilityElement() && !identity.bioField.isAccessibilityElement() &&
      abs(frame.minX-lane.minX)<=1 && abs(identity.avatarView.frame.minX)<=1 &&
      frame.contains(nameFrame.insetBy(dx:0.5,dy:0.5)) && nameFrame.minX-frame.minX<90,
      "One actual clickable Account profile row begins at the content grid with the real avatar/name and keyboard access")
    let routes=views(p).compactMap{$0 as? SettingsProfileRow}.filter{!$0.isHiddenOrHasHiddenAncestor}
    verified(routes.count==1 && routes.first===identity &&
      ["settings.account.edit","settings.account.editBio","settings.account.page"].allSatisfy{find($0,p)==nil} &&
      identity.bioField.isDescendant(of:identity),
      "No separate duplicate profile, bio or edit action blocks remain")
  }
  func verifyPageTypography(_ page:SettingsPageScrollView,_ section:String){
    let dark=ModernPalette.dark,enhanced=ModernPalette.increasedContrast
    let background=page.backgroundColor
    verified(ModernPalette.rgbHex(background)==ModernPalette.rgbHex(ModernPalette.canvas),
      "Actual settings background follows selected application palette: "+section)
    func field(_ label:NSTextField?,secondary:Bool){
      guard let label,!label.stringValue.isEmpty,!label.isHiddenOrHasHiddenAncestor else{return}
      let expected=secondary ? ModernPalette.muted:ModernPalette.text
      var actualHex:String?,ratio:CGFloat=0
      // Evaluate the actual label in its own drawing appearance: detached
      // NSTabView children can otherwise report Aqua while the dark canvas
      // is already active. A nominal semantic color alone is not evidence.
      label.effectiveAppearance.performAsCurrentDrawingAppearance {
        if let actual=label.textColor {
          actualHex=ModernPalette.rgbHex(actual);ratio=ModernPalette.contrast(actual,background)
        }
      }
      if actualHex != ModernPalette.rgbHex(expected) || ratio < (enhanced ? 7 : 4.5) {
        print("ACTUAL SETTINGS TEXT",section,label.stringValue,"dark",dark,"contrast",enhanced,"actual",actualHex as Any,"expected",ModernPalette.rgbHex(expected) as Any,"ratio",ratio)
      }
      verified(actualHex==ModernPalette.rgbHex(expected) && ratio >= (enhanced ? 7 : 4.5),
        "Real visible \(secondary ? "secondary":"primary") text follows theme and contrast: \(section) / \(label.stringValue)")
    }
    field(page.titleField,secondary:false);field(page.subtitleField,secondary:true)
    for group in views(page).compactMap({$0 as? SettingsFormGroup}) where !group.isHiddenOrHasHiddenAncestor {
      field(group.titleField,secondary:false);field(group.subtitleField,secondary:true)
    }
    for row in views(page).compactMap({$0 as? SettingsFormRow}) where !row.isHiddenOrHasHiddenAncestor {
      field(row.titleField,secondary:false);field(row.subtitleField,secondary:true)
    }
    for identity in views(page).compactMap({$0 as? SettingsProfileRow}) where identity.isEnabled && !identity.isHiddenOrHasHiddenAncestor {
      field(identity.nameField,secondary:false);field(identity.bioField,secondary:true)
    }
  }
  func verifyAppScrollbar(_ scroll:OverlayThumbScrollView,_ label:String){
    scroll.tile();scroll.reflectScrolledClipView(scroll.contentView)
    let range=scroll.contentView.documentRect.height-scroll.contentView.bounds.height
    let thumb=scroll.overlayThumb
    verified(!scroll.hasVerticalScroller && thumb.superview===scroll && !thumb.isOpaque &&
      abs(scroll.contentView.frame.maxX-scroll.bounds.maxX)<=1 &&
      (range>0.5 ? (!thumb.isHidden && abs(thumb.thumbRect.width-2.5)<0.01):thumb.isHidden),
      "Actual page/sidebar uses one 2.5pt trackless vertical accent thumb with no reserved gutter: "+label)
  }
  func verifyDividers(_ p:SettingsPageScrollView,_ section:String)->Int {
    var visibleCount=0
    for group in views(p).compactMap({$0 as? SettingsFormGroup}) where !group.isHiddenOrHasHiddenAncestor {
      let elements=group.arrangedSubviews
      var previousRowIndex:Int?
      for (index,view) in elements.enumerated() {
        if let rule=view as? SettingsFormRule {
          let hidden=rule.isHiddenOrHasHiddenAncestor
          if let next=rule.followedBy {
            let nextIndex=elements.firstIndex {$0===next}
            verified(nextIndex==index+1 && hidden==(next.isHiddenOrHasHiddenAncestor || previousRowIndex==nil),
              "Automatic divider belongs to the following visible setting, not an orphan: "+section)
          }
          if !hidden {
            visibleCount+=1
            verified(abs(rule.bounds.height-1)<=0.1 && abs(rule.bounds.width-group.bounds.width)<=1 &&
              rule.hitTest(NSPoint(x:rule.bounds.midX,y:rule.bounds.midY))==nil && !rule.isAccessibilityElement(),
              "Actual settings divider is a single thin full-width noninteractive rule: "+section)
          }
        }
        if view is SettingsFormRow, !view.isHiddenOrHasHiddenAncestor {
          if let previous=previousRowIndex {
            let between=elements[(previous+1)..<index].compactMap{$0 as? SettingsFormRule}.filter{!$0.isHiddenOrHasHiddenAncestor}
            verified(between.count==1,"Exactly one visible line separates neighboring real parameters: "+section)
          }
          previousRowIndex=index
        }
      }
    }
    return visibleCount
  }
  func managerWindow()->NSWindow {
    guard let panel=NSApp.windows.first(where:{$0.identifier?.rawValue=="workspaceLayoutManager" && $0.isVisible}),
      find("workspace.layouts.root",panel.contentView!) != nil else{fatalError("Missing actual standalone layout manager")}
    return panel
  }
  func openManagerFromSearch()->NSWindow {
    let selected=tabs.selectedTabViewItem
    let field=find("settings.search",root) as! NSSearchField
    w.makeFirstResponder(field);spin()
    field.stringValue="расположение панелей";field.currentEditor()?.string=field.stringValue
    field.delegate?.controlTextDidChange?(Notification(name:NSControl.textDidChangeNotification,object:field));spin()
    let table=find("settings.search.results",root) as! NSTableView
    guard let index=nav.searchResults.firstIndex(where:{$0.sectionID=="command" && $0.title=="Расположение панелей"}),
      let editor=field.currentEditor() as? NSTextView,let delegate=field.delegate else{fatalError("Layout manager not searchable as real command")}
    let cell=table.view(atColumn:0,row:index,makeIfNecessary:true)
    verified((cell?.accessibilityLabel() ?? "").contains("Расположение панелей") &&
      nav.searchResults[index].anchor==nil,"Search has actual command with menu route, not a fabricated page anchor")
    table.selectRowIndexes(IndexSet(integer:index),byExtendingSelection:false)
    verified(delegate.control?(field,textView:editor,doCommandBy:NSSelectorFromString("insertNewline:"))==true,"Real Return invokes the layout-manager search command")
    spin()
    let panel=managerWindow()
    verified(ws.isSettingsVisible && tabs.selectedTabViewItem===selected && field.stringValue.isEmpty,
      "Opening manager from Settings search keeps current category and clears search")
    return panel
  }
  func openManagerFromView()->NSWindow {
    guard let menu=NSApp.mainMenu?.items.first(where:{$0.title=="Вид"})?.submenu,
      let panelCommands=menu.items.first(where:{$0.title=="Панели"})?.submenu,
      let item=menu.items.first(where:{$0.title=="Расположение панелей…"}),let action=item.action else{fatalError("Missing actual View routes")}
    ws.menuNeedsUpdate(panelCommands)
    for (id,title) in ws.panelChoices+[("lock","Закрепить расположение панелей")] {
      let command=panelCommands.items.first{($0.representedObject as? String)==id}
      let actualTitle=id=="editor" && ws.standardLayout ? "Фокус на заметке" : title
      verified(command?.title==actualTitle && command?.target===ws && command?.action==#selector(FloatingWorkspace.togglePanel(_:)),
        "Preserved actual menu command for panel: "+id)
    }
    verified(panelCommands.items.contains{$0.title.contains("Свободная раскладка") && $0.target===ws && $0.action != nil},
      "Free placement remains reachable from actual View → Panels menu")
    verified(NSApp.sendAction(action,to:item.target,from:item),"Actual View menu command opens layout manager")
    spin();return managerWindow()
  }
  func listTable(_ panel:NSWindow)->NSTableView {find("workspace.layouts.list",panel.contentView!,visible:false) as! NSTableView}
  func layoutNames(_ panel:NSWindow)->[String] {
    let list=listTable(panel)
    return (0..<list.numberOfRows).map{row in list.view(atColumn:0,row:row,makeIfNecessary:true)?.accessibilityLabel() ?? ""}
  }
  func contextAction(_ name:String,_ title:String,_ panel:NSWindow) {
    let names=layoutNames(panel),list=listTable(panel),present=panel.contentView!
    guard let index=names.firstIndex(of:name) else{fatalError("Missing actual layout "+name)}
    list.selectRowIndexes(IndexSet(integer:index),byExtendingSelection:false);list.scrollRowToVisible(index);spin()
    click("workspace.layouts.rowActions.\(index)",present)
    let rows=NSApp.windows.filter(\.isVisible).compactMap(\.contentView).flatMap(views).compactMap{$0 as? NSButton}
      .filter{String(describing:type(of:$0))=="DropdownRow" && $0.isEnabled}
    verified(Set(rows.compactMap{$0.accessibilityLabel()})==Set(["Применить","Переименовать…","Удалить…"]),
      "Actual selected row's context menu retains all three real layout actions")
    guard let action=rows.first(where:{$0.accessibilityLabel()==title}) else{fatalError("Missing actual layout action "+title)}
    action.performClick(nil);spin()
  }
  if cold {
    let saved=try JSONDecoder().decode(Expected.self,from:Data(contentsOf:expectedFile))
    let storedProfile=try registry.load()
    verified(profileID==saved.profileID && storedProfile?.accent=="blue","Exact persisted profile and chosen accent survive cold restart")
    verified(defaults.data(forKey:"editorStyle")==saved.editorStyle && app.editorStyle?.fontName==saved.fontName && app.editorStyle?.fontSize==saved.fontSize,
      "Applied note font and size survive actual cold restart with exact stored style bytes")
    verified(defaults.string(forKey:"appearance")=="dark" && !defaults.bool(forKey:"startupShowHome") &&
      !app.readableNoteWidth && abs(app.noteZoom-1.5)<0.001 && defaults.bool(forKey:"prioritizeFavoriteNotes"),
      "All actually changed device preferences reach the new process and app model")
    let storedBytes=try Data(contentsOf:note)
    let coldDocumentID=try NoteLinkIdentity.ensure(for:note,root:library)
    verified(storedBytes==saved.bytes && coldDocumentID==saved.documentID && defaults.data(forKey:"namedWorkspaceLayouts")==saved.layout &&
      defaults.string(forKey:"freeCanvas.grid")==saved.untouchedGrid,
      "Unchanged canvas value, renamed layout and original Markdown survive restart byte-for-byte")
    _=page("Общие")
    verified((find("settings.startupScreen",root) as? NSPopUpButton)?.titleOfSelectedItem=="Последняя заметка и расположение","Cold settings shows actual saved startup option")
    _=page("Оформление")
    verified((find("settings.profileAccent",root) as? NSPopUpButton)?.titleOfSelectedItem=="Синий","Cold settings shows persisted accent")
    verified((find("settings.appearance.contrastChoice",root) as? NSSegmentedControl)?.selectedSegment==1 &&
      defaults.string(forKey:"interfaceContrast")=="enhanced" && ModernPalette.increasedContrast,
      "Cold settings and actual palette retain enhanced contrast preference")
    _=page("Редактор")
    verified((find("settings.editor.readingWidth",root) as? NSPopUpButton)?.titleOfSelectedItem=="По ширине панели" &&
      (find("settings.editor.zoomChoice",root) as? NSPopUpButton)?.titleOfSelectedItem=="150%","Cold controls reflect actual width/zoom")
    let panel=openManagerFromSearch()
    verified(layoutNames(panel)==["Учебная — переименована"],"Cold real manager still contains exactly the persisted renamed layout")
    output(panel.contentView!,"cold-layout");panel.performClose(nil);spin()
    selectQuery("длина строки","Редактор","settings.editor.width")
    verifyAccountRow(page("Профиль"))
    selectQuery("аватар","Профиль","settings.account.openPage")
    defaults.removePersistentDomain(forName:domain);defaults.synchronize();w.orderOut(nil)
    print("SETTINGS COLD RESULT: \(count) passed; 0 failed");return
  }
  let docID=try NoteLinkIdentity.ensure(for:note,root:library)
  // Visit all sections through actual sidebar buttons at real wide and
  // minimum sizes. Measure the live page/row geometry and scroll endpoints,
  // keeping visual inspection separate from these assertions.
  // Explicit local targeted mode for appearance/picker iteration. Default
  // entry/CI still runs the full geometry matrix without skips.
  let appearanceQuick=CommandLine.arguments.contains("--appearance-quick")
  if !appearanceQuick {
  for (themeIndex,themeName) in [(0,"system"),(1,"light"),(2,"dark")] {
    _=page("Оформление");click("settings.appearance.\(themeIndex)",root)
    verified(defaults.string(forKey:"appearance")==themeName,"Actual theme button applies "+themeName)
    for size in [NSSize(width:1160,height:760),NSSize(width:640,height:430)] {
      w.setContentSize(size);spin(0.25)
      var sawStacked=false,dividerCount=0
      for (id,label) in expectedPages {
        let p=page(id);p.scrollToTop();spin()
        checkWindow(size,"\(themeName) \(Int(size.width))×\(Int(size.height)) \(id)")
        guard let doc=p.documentView else{fatalError("Missing scroll document")}
        let labelFrame=p.titleField.convert(p.titleField.bounds,to:doc)
        if !p.documentVisibleRect.contains(labelFrame) {
          print("HEADING GEOMETRY",id,"title",labelFrame,"visible",p.documentVisibleRect,"doc",doc.bounds,"stack",p.contentStack.frame)
          output(root,"failure-heading-"+themeName+"-"+String(Int(size.width))+"-"+id)
        }
        verified(p.titleField.stringValue==label && p.documentVisibleRect.contains(labelFrame),
          "\(themeName) \(Int(size.width)): top heading visible for "+label)
        let stackRect=p.contentStack.convert(p.contentStack.bounds,to:doc)
        verified(p.contentStack.bounds.width>0 &&
          abs(stackRect.minX-doc.bounds.minX-SettingsPageScrollView.contentInset)<=1 &&
          abs(doc.bounds.maxX-stackRect.maxX-SettingsPageScrollView.contentInset)<=1 &&
          abs(doc.bounds.width-p.documentVisibleRect.width)<=1 &&
          doc.bounds.contains(stackRect.insetBy(dx:0.5,dy:0.5)),
          "Actual full-width content uses equal design-grid insets on every page "+id)
        for row in views(doc).compactMap({$0 as? SettingsFormRow}) where !row.isHiddenOrHasHiddenAncestor && !row.controls.isEmpty {
          let titleRect=row.titleField.convert(row.titleField.bounds,to:doc),controlRect=row.controlContainer.convert(row.controlContainer.bounds,to:doc)
          sawStacked = sawStacked || row.isStacked
          verified(row.bounds.width>0 && !titleRect.intersects(controlRect) &&
            row.bounds.contains(row.controlContainer.convert(row.controlContainer.bounds,to:row).insetBy(dx:0.5,dy:0.5)),
            "No control/title overlap: \(id), \(row.titleField.stringValue)")
          if !row.isStacked {
            let rowRect=row.convert(row.bounds,to:doc)
            verified(controlRect.minY-rowRect.minY>=ModernSpacing.sm-1 && rowRect.maxY-controlRect.maxY>=ModernSpacing.sm-1,
              "Actual form control preserves design-grid 8pt vertical clearance: "+row.titleField.stringValue)
          }
          if row.isStacked {
            verified(controlRect.minY>=titleRect.maxY-1,"Narrow/stacked row keeps reading order: "+row.titleField.stringValue)
          } else {
            let trailing=controlRect.maxX
            let leading=row.controlContainer.convert(row.controlContainer.bounds,to:row).minX
            let edge=row.controlColumnLeadingX
            let visibleControls=row.controls.filter{!$0.isHiddenOrHasHiddenAncestor}
            // Native controls such as NSSwitch have AppKit alignment insets:
            // the raw frame includes a small non-content focus/bezel margin.
            // Check the actual alignment rect of the last rendered control,
            // not that invisible margin, with the same one-point tolerance.
            let actualTrailing=visibleControls.last.flatMap{control in
              control.superview.map{$0.convert(control.alignmentRect(forFrame:control.frame),to:doc).maxX}
            } ?? trailing
            if abs(leading-edge)>1.1 || abs(actualTrailing-trailing)>1.1 {
              let raw=visibleControls.last.map{$0.convert($0.bounds,to:doc).maxX}
              print("TRAILING GEOMETRY",id,row.titleField.stringValue,"expected column",edge,"actual leading",leading,"container trailing",trailing,"aligned last control",actualTrailing,"raw",raw as Any,"type",visibleControls.last.map{String(describing:type(of:$0))} as Any)
            }
            verified(abs(leading-edge)<=1.1 && abs(actualTrailing-trailing)<=1.1,
              "Non-stacked row uses the shared compact control column without stretched controls: "+row.titleField.stringValue)
          }
        }
        dividerCount+=verifyDividers(p,id)
        verifyPageTypography(p,id)
        verifyAppScrollbar(p,id)
        guard let navigationScroll=find("settings.sectionsScroll",root) as? OverlayThumbScrollView else{fatalError("Missing actual native settings navigation overlay scroll")}
        verifyAppScrollbar(navigationScroll,"navigation / "+id)
        if id=="Профиль" {verifyAccountRow(p)}
        let maxY=max(0,doc.bounds.height-p.contentView.bounds.height)
        p.contentView.scroll(to:NSPoint(x:0,y:maxY));p.reflectScrolledClipView(p.contentView);spin(0.06)
        verified(p.documentVisibleRect.maxY>=min(doc.bounds.height,maxY+p.contentView.bounds.height)-1 &&
          p.documentVisibleRect.maxY>=stackRect.maxY-1,
          "Bottom of actual content, including its last group, is reachable: "+label)
        p.scrollToTop();spin(0.06)
        if themeName=="dark" || (themeName=="light" && ["Общие","Оформление","Редактор","Библиотека","Интеграции"].contains(id)){
          let safe=String(expectedPages.firstIndex(where:{$0.0==id})!+1)
          output(root,"\(themeName)-\(Int(size.width))-page-\(safe)")
        }
      }
      if size.width==640 {verified(sawStacked,"Real small-window rows use readable stacked layout")}
      verified(dividerCount>0,"Thin parameter dividers are actually rendered in this window size and theme")
    }
  }
  } else { print("TARGETED APPEARANCE MODE: full geometry matrix omitted locally; default test unchanged") }
  w.setContentSize(NSSize(width:1160,height:760));spin()
  _=page("Общие")
  requireRows(["settings.startupScreen"],in:tabs.selectedTabViewItem!.view as! SettingsPageScrollView)
  verified(find("settings.section.Рабочее пространство",root)==nil && find("settings.general.workspace",root)==nil,
    "Removed workspace page is not duplicated as a placeholder row")
  choose("settings.startupScreen","Последняя заметка и расположение",root)
  verified(!defaults.bool(forKey:"startupShowHome"),"Real startup control writes existing key")
  func selectContrast(_ index:Int){
    let control=find("settings.appearance.contrastChoice",root) as! NSSegmentedControl
    verified(control.segmentCount==2 && control.label(forSegment:0)=="Системный" && control.label(forSegment:1)=="Повышенный" && control.isEnabled,
      "Actual compact contrast control has both real choices")
    control.setSelected(true,forSegment:index)
    verified(NSApp.sendAction(control.action!,to:control.target,from:control),"Actual contrast segmented action")
    spin();verified(control.selectedSegment==index,"Native contrast selected state matches user choice")
  }
  verified(ModernPalette.enhancedContrast(preference:"system",system:true) &&
    ModernPalette.enhancedContrast(preference:"enhanced",system:false) &&
    !ModernPalette.enhancedContrast(preference:"system",system:false),
    "System increased-contrast need cannot be forcibly disabled by app preference")
  for (themeIndex,themeName) in [(1,"light"),(2,"dark")] {
    _=page("Оформление");click("settings.appearance.\(themeIndex)",root)
    selectContrast(0)
    verified(defaults.string(forKey:"interfaceContrast")=="system" &&
      ModernPalette.increasedContrast==NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast,
      "System selector really follows macOS: "+themeName)
    func actualTextReadability() -> [CGFloat] {
      let settingsPage=tabs.selectedTabViewItem!.view as! SettingsPageScrollView
      let sample=find("settings.appearance.previewTitle",root) as! NSTextField
      let search=find("settings.search",root) as! NSSearchField
      let placeholder=search.placeholderAttributedString?.attribute(.foregroundColor,at:0,effectiveRange:nil) as? NSColor ?? .placeholderTextColor
      return [ModernPalette.contrast(settingsPage.titleField.textColor ?? .labelColor,ModernPalette.canvas),
              ModernPalette.contrast(sample.textColor ?? .labelColor,app.editor.backgroundColor),
              ModernPalette.contrast(placeholder,ModernPalette.surface)]
    }
    let normalActual=actualTextReadability()
    selectContrast(1)
    let enhancedActual=actualTextReadability()
    let systemAlreadyEnhanced=NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
    let measuredReadability=zip(normalActual,enhancedActual).allSatisfy { pair in
      let (before,after)=pair
      let improves = systemAlreadyEnhanced ? after>=before-0.01 : after>before+0.01
      return after>=7 && improves
    }
    verified(measuredReadability,"Actual visible title, note sample and search placeholder become more readable in enhanced contrast: "+themeName)
    verified(defaults.string(forKey:"interfaceContrast")=="enhanced" && ModernPalette.increasedContrast,
      "Actual enhanced selector locally enables contrast: "+themeName)
    // Use real pointer events, not direct selection assignment, to reproduce
    // the formerly stuck ring when a user clicks otherwise passive content.
    let segments=find("settings.appearance.contrastChoice",root) as! ModernSegmentedControl
    _=segments.scrollToVisible(segments.bounds);root.layoutSubtreeIfNeeded();spin()
    func pointerClick(_ point:NSPoint, tracksMouse:Bool=false){
      func event(_ type:NSEvent.EventType)->NSEvent {
        NSEvent.mouseEvent(with:type,location:point,modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,
          windowNumber:w.windowNumber,context:nil,eventNumber:10,clickCount:1,pressure:type == .leftMouseDown ? 1:0)!
      }
      // AppKit text fields enter a nested mouse-tracking loop during down;
      // the custom segment returns from down and needs a dispatched up.
      // The harness is not running NSApplication.run(), so do not rely on
      // a queued up to dispatch itself for nontracking controls.
      if tracksMouse {NSApp.postEvent(event(.leftMouseUp),atStart:true)}
      NSApp.sendEvent(event(.leftMouseDown))
      if !tracksMouse {NSApp.sendEvent(event(.leftMouseUp))}
      spin()
    }
    let currentSegment=segments.convert(NSPoint(x:segments.bounds.width*0.75,y:segments.bounds.midY),to:nil)
    pointerClick(currentSegment)
    verified(w.firstResponder===segments && segments.selectedSegment==1 && defaults.string(forKey:"interfaceContrast")=="enhanced",
      "Clicking the actual contrast segment keeps its selected state and meaningful focus")
    let appearancePage=tabs.selectedTabViewItem!.view as! SettingsPageScrollView
    appearancePage.scrollToTop();spin()
    let passiveTitle=appearancePage.titleField
    pointerClick(passiveTitle.convert(NSPoint(x:passiveTitle.bounds.midX,y:passiveTitle.bounds.midY),to:nil),tracksMouse:true)
    verified(w.firstResponder !== segments && segments.selectedSegment==1 && defaults.string(forKey:"interfaceContrast")=="enhanced" && segments.focusRingType == .default,
      "Real pointer click on passive settings content removes stuck focus, not selected value or accessible keyboard ring")
    _=segments.scrollToVisible(segments.bounds);root.layoutSubtreeIfNeeded();spin()
    verified(w.makeFirstResponder(segments),"Contrast still accepts deliberate native keyboard focus")
    let left=NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:[],timestamp:0,windowNumber:w.windowNumber,
      context:nil,characters:"\u{F702}",charactersIgnoringModifiers:"\u{F702}",isARepeat:false,keyCode:123)!
    segments.keyDown(with:left);spin()
    verified(w.firstResponder===segments && segments.selectedSegment==0 && defaults.string(forKey:"interfaceContrast")=="system",
      "Actual Left keyboard action still selects the other contrast choice and retains focus")
    // Changing contrast can re-layout the controls and scroll the active page.
    // Click the current live control, not the old pre-transition coordinates.
    _=segments.scrollToVisible(segments.bounds);root.layoutSubtreeIfNeeded();spin()
    let liveSegment=segments.convert(NSPoint(x:segments.bounds.width*0.75,y:segments.bounds.midY),to:nil)
    print("Contrast pointer geometry old=\(currentSegment), new=\(liveSegment)")
    pointerClick(liveSegment)
    verified(segments.selectedSegment==1 && defaults.string(forKey:"interfaceContrast")=="enhanced","Normal pointer selection still reapplies enhanced contrast")
    let d=themeName=="dark"
    verified(ModernPalette.contrast(ModernPalette.line,ModernPalette.canvas) >
      ModernPalette.contrast(ModernPalette.borderColor(dark:d,enhanced:false),ModernPalette.canvas) &&
      ModernPalette.contrast(ModernPalette.muted,ModernPalette.canvas) >
      ModernPalette.contrast(ModernPalette.secondaryText(dark:d,enhanced:false),ModernPalette.canvas),
      "Real semantic text and essential boundary contrast increases: "+themeName)
    for (id,_) in expectedPages { verifyPageTypography(page(id),id) }
    _=page("Оформление")
    let actualPreview=find("settings.appearance.preview",root)!
    let themeButton=find("settings.appearance.2",root)!
    let themeWide=themeButton.convert(themeButton.bounds,to:root),previewWide=actualPreview.convert(actualPreview.bounds,to:root)
    verified(themeWide.maxX<=previewWide.minX+1 && themeWide.maxY>previewWide.minY && previewWide.maxY>themeWide.minY,
      "Actual native theme cards and live note preview sit side by side at wide size")
    verified(abs((actualPreview.layer?.borderWidth ?? 0)-1.5)<0.01,"Enhanced contrast strengthens actual preview boundary")
    output(root,"appearance-enhanced-"+themeName)
    w.setContentSize(NSSize(width:640,height:430));spin(0.25)
    checkWindow(NSSize(width:640,height:430),"Enhanced "+themeName)
    let themeNarrow=themeButton.convert(themeButton.bounds,to:root),previewNarrow=actualPreview.convert(actualPreview.bounds,to:root)
    verified(!themeNarrow.intersects(previewNarrow) && (themeNarrow.maxY<=previewNarrow.minY+1 || previewNarrow.maxY<=themeNarrow.minY+1),
      "Narrow Appearance places actual preview on next vertical row without clipping theme controls")
    verified(find("settings.appearance.contrastChoice",root) != nil,"Enhanced contrast selector remains reachable at narrow size")
    output(root,"appearance-enhanced-narrow-"+themeName)
    w.setContentSize(NSSize(width:1160,height:760));spin()
  }
  _=page("Оформление")
  let preview=find("settings.appearance.preview",root)!
  guard let previewTitle=find("settings.appearance.previewTitle",preview) as? NSTextField,
        let previewText=find("settings.appearance.previewText",preview) as? NSTextField else{fatalError("Missing live native note preview")}
  verified(!previewTitle.stringValue.isEmpty && !previewText.stringValue.isEmpty,"Appearance contains actual native note text, not a static picture")
  func previewColors()->[String] {
    var result:[String]=[]
    for field in [previewTitle,previewText] {
      result.append(ModernPalette.rgbHex(field.textColor ?? ModernPalette.text) ?? "")
      let attributed=field.attributedStringValue
      for key in [NSAttributedString.Key.foregroundColor,.backgroundColor] {
        attributed.enumerateAttribute(key,in:NSRange(location:0,length:attributed.length)){ value,_,_ in
          if let color=value as? NSColor,let hex=ModernPalette.rgbHex(color){result.append(hex)}
        }
      }
    }
    if let layerColor=preview.layer?.backgroundColor,let color=NSColor(cgColor:layerColor),let hex=ModernPalette.rgbHex(color){result.append(hex)}
    return result
  }
  let initialColors=previewColors()
  click("settings.appearance.1",root)
  verified(previewColors() != initialColors && defaults.string(forKey:"appearance")=="light","Actual note preview updates with live theme selection")
  click("settings.appearance.2",root)
  guard let accountPage=tabs.tabViewItems.first(where:{($0.identifier as? String)=="Профиль"})?.view,
    let accountIdentity=find("settings.account.openPage",accountPage,visible:false) as? SettingsProfileRow else{fatalError("Missing actual account identity for tint refresh")}
  for key in ["olive","sand","rose","mauve","slate","steel","lilac"] {
    let oldAvatar=accountIdentity.avatarView.image
    let swatch=find("settings.appearance.accent."+key,root) as! NSButton
    verified(swatch.accessibilityLabel()?.isEmpty==false && swatch.isEnabled,"Real preset swatch has accessible color name: "+key)
    click("settings.appearance.accent."+key,root)
    verified(try registry.load()?.accent==key && app.profileAccentChoice==key,"Actual color-circle selection persists preset: "+key)
    verified(oldAvatar != nil && accountIdentity.avatarView.image !== oldAvatar &&
      accountIdentity.avatarView.image === app.localProfileFooter?.avatar,
      "The existing Account row receives the newly rendered initials avatar immediately, with no tab reopening: "+key)
  }
  let accentBefore=previewColors()
  click("settings.appearance.accent.olive",root)
  verified(previewColors() != accentBefore,"Actual note preview changes highlight when selecting a different color circle")
  func pickerRoot(_ id:String)->(NSWindow,NSView){
    wait("Actual owned appearance picker attaches as one sheet: "+id){w.attachedSheet?.identifier?.rawValue==id && w.attachedSheet?.isVisible==true}
    guard let sheet=w.attachedSheet,let content=sheet.contentView,find(id+".root",content) != nil else{fatalError("Missing real picker root "+id)}
    let systemPanels=NSApp.windows.filter{($0 is NSColorPanel || $0 is NSFontPanel) && $0.isVisible}
    if !systemPanels.isEmpty { print("Unexpected visible system panels:",systemPanels.map{ "\(type(of:$0)) / \($0.title)" }) }
    verified(systemPanels.isEmpty,"No confusing independent system font/color panel is opened")
    return (sheet,content)
  }
  func updateField(_ field:NSTextField,_ value:String){
    field.stringValue=value;field.currentEditor()?.string=value
    field.delegate?.controlTextDidChange?(Notification(name:NSControl.textDidChangeNotification,object:field));spin()
  }
  func pickerEsc(_ sheet:NSWindow){
    let event=NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:[],timestamp:0,windowNumber:sheet.windowNumber,
      context:nil,characters:"\u{1B}",charactersIgnoringModifiers:"\u{1B}",isARepeat:false,keyCode:53)!
    sheet.sendEvent(event);spin()
    wait("Native Escape cancels the real attached picker"){w.attachedSheet==nil && !sheet.isVisible}
  }
  let beforeCustom=try registry.load()!,beforeCustomPreview=previewColors()
  func openCustom()->(NSWindow,NSView){
    choose("settings.profileAccent","Свой цвет",root,expectSelection:false)
    return pickerRoot("settings.accentPicker")
  }
  func draftCustom(_ content:NSView){
    let hex=find("settings.accentPicker.hex",content) as! NSTextField
    let apply=find("settings.accentPicker.apply",content) as! NSButton
    updateField(hex,"#ZZZZZZ");verified(!apply.isEnabled,"Invalid custom color cannot be applied")
    updateField(hex,"7c9863")
    let swatch=find("settings.accentPicker.swatch",content)!,effective=find("settings.accentPicker.preview",content)!
    func layerHex(_ view:NSView)->String? {view.layer?.backgroundColor.flatMap{NSColor(cgColor:$0)}.flatMap(ModernPalette.rgbHex)}
    verified(apply.isEnabled && layerHex(swatch)=="#7C9863" &&
      layerHex(effective)==ModernPalette.rgbHex(ModernPalette.resolvedAccent("#7C9863",dark:ModernPalette.dark,contrastEnhanced:ModernPalette.increasedContrast)),
      "Real custom picker previews both exact raw color and actually accessible interface accent")
    let red=find("settings.accentPicker.red",content) as! NSSlider
    let green=find("settings.accentPicker.green",content) as! NSSlider
    let blue=find("settings.accentPicker.blue",content) as! NSSlider
    verified(red.intValue==124 && green.intValue==152 && blue.intValue==99,"Valid hexadecimal draft updates all real RGB sliders")
    red.intValue=125;verified(NSApp.sendAction(red.action!,to:red.target,from:red),"Real red slider draft action");spin()
    verified(hex.stringValue.uppercased()=="#7D9863" && layerHex(swatch)=="#7D9863","Slider updates the same draft hex and actual color swatch")
    red.intValue=124;_ = NSApp.sendAction(red.action!,to:red.target,from:red);spin()
    verified(try registry.load()==beforeCustom && app.profileAccentChoice==beforeCustom.accent && previewColors()==beforeCustomPreview,
      "Editing custom draft never writes profile or live appearance before Apply")
  }
  let (_,cancelColor)=openCustom();draftCustom(cancelColor);output(cancelColor,"appearance-custom-color-draft")
  click("settings.accentPicker.cancel",cancelColor)
  wait("Cancel dismisses custom color sheet"){w.attachedSheet==nil}
  verified(try registry.load()==beforeCustom && previewColors()==beforeCustomPreview,"Explicit Cancel restores prior persisted accent and real preview")
  let (_,applyColor)=openCustom();draftCustom(applyColor);click("settings.accentPicker.apply",applyColor)
  wait("Explicit Apply closes custom accent sheet"){w.attachedSheet==nil}
  verified(try registry.load()?.accent=="#7C9863" && app.profileAccentChoice=="#7C9863" && previewColors() != beforeCustomPreview,
    "Explicit Apply alone persists custom color and refreshes the actual note preview")
  let customSaved=try registry.load()!
  click("settings.profileAccent.custom",root)
  let (customSheet,editColor)=pickerRoot("settings.accentPicker")
  updateField(find("settings.accentPicker.hex",editColor) as! NSTextField,"000000")
  pickerEsc(customSheet)
  verified(try registry.load()==customSaved && app.profileAccentChoice=="#7C9863","Escape in the actual custom-color edit discards its draft")

  let styleBeforeFont=defaults.data(forKey:"editorStyle"),oldStyle=app.editorStyle,oldZoom=app.noteZoom
  let initialFont=app.editor.font?.fontName
  let selectedFont=["Menlo-Regular","HelveticaNeue","CourierNewPSMT"].first{NSFont(name:$0,size:19) != nil && $0 != initialFont}!
  func draftFont(_ content:NSView){
    let search=find("settings.fontPicker.search",content) as! NSSearchField
    let list=find("settings.fontPicker.list",content) as! NSTableView
    let size=find("settings.fontPicker.size",content) as! NSTextField
    let sample=find("settings.fontPicker.preview",content) as! NSTextField
    let apply=find("settings.fontPicker.apply",content) as! NSButton
    updateField(search,selectedFont)
    verified(list.numberOfRows>0,"Real installed font search produces actual matching rows")
    var matched=false
    for row in 0..<list.numberOfRows {
      list.selectRowIndexes(IndexSet(integer:row),byExtendingSelection:false);list.scrollRowToVisible(row);spin(0.06)
      if sample.font?.fontName==selectedFont {matched=true;break}
    }
    verified(matched && sample.font?.fontName==selectedFont && !sample.stringValue.isEmpty,"Actual selectable font row renders live readable sample of the exact selected installed family")
    updateField(size,"999");verified(!apply.isEnabled,"Invalid font size cannot be applied")
    updateField(size,"19");verified(apply.isEnabled && sample.font?.fontName==selectedFont && abs((sample.font?.pointSize ?? 0)-19)<0.01,
      "Real font size control updates the actual preview at the draft size")
    verified(defaults.data(forKey:"editorStyle")==styleBeforeFont && app.editor.font?.fontName==initialFont && app.noteZoom==oldZoom,
      "Appearance font draft leaves live editor, zoom and persisted style untouched before Apply")
  }
  click("settings.appearance.editNoteFont",root)
  let (_,cancelFont)=pickerRoot("settings.fontPicker");draftFont(cancelFont);output(cancelFont,"appearance-font-draft")
  click("settings.fontPicker.cancel",cancelFont);wait("Actual font Cancel dismisses sheet"){w.attachedSheet==nil}
  verified(defaults.data(forKey:"editorStyle")==styleBeforeFont && app.editor.font?.fontName==initialFont,"Cancel font draft changes neither live editor nor stored style")
  _=page("Редактор");click("settings.editor.editFont",root)
  let (_,applyFont)=pickerRoot("settings.fontPicker");draftFont(applyFont);click("settings.fontPicker.apply",applyFont)
  wait("Actual font Apply closes the same shared picker"){w.attachedSheet==nil}
  verified(app.editorStyle?.fontName==selectedFont && app.editorStyle?.fontSize==19 && app.editor.font?.fontName==selectedFont &&
    app.editorStyle?.background==oldStyle?.background && app.editorStyle?.foreground==oldStyle?.foreground && app.noteZoom==oldZoom,
    "Apply from Editor uses same owned picker and changes only font/size, retaining colors and zoom")
  let appliedStyleBytes=defaults.data(forKey:"editorStyle")!
  _=page("Оформление")
  let independentKeys=["noteZoom","noteReadableWidth","freeCanvas.grid","notesDirectory","widgetEnabled","calendarIntegrationEnabled","startupShowHome"]
  let untouched=Dictionary(uniqueKeysWithValues:independentKeys.map{($0,defaults.object(forKey:$0) as? NSObject)})
  let noteBeforeReset=try Data(contentsOf:note)
  click("settings.appearance.resetAction",root)
  let resetAccent=try registry.load()?.accent
  verified(resetAccent=="default" && defaults.string(forKey:"appearance")=="system" &&
    defaults.string(forKey:"interfaceContrast")=="system","Real appearance reset changes exactly theme, contrast and profile accent")
  verified(independentKeys.allSatisfy{(defaults.object(forKey:$0) as? NSObject)==(untouched[$0] ?? nil)} &&
    (try? Data(contentsOf:note))==noteBeforeReset && defaults.data(forKey:"editorStyle")==appliedStyleBytes,
    "Appearance reset leaves unrelated settings, applied note font and Markdown bytes untouched")
  verified(find("settings.appearance.editNoteFont",root) is NSButton,"Actual existing note-font action fills purposeful appearance row")
  click("settings.appearance.2",root);selectContrast(1)
  choose("settings.profileAccent","Синий",root)
  verified(try registry.load()?.accent=="blue" && app.profileAccentChoice=="blue","Legacy accent dropdown still uses existing profile storage")
  _=page("Редактор")
  selectQuery("длина строки","Редактор","settings.editor.width")
  choose("settings.editor.readingWidth","По ширине панели",root)
  choose("settings.editor.zoomChoice","150%",root)
  verified(!app.readableNoteWidth && abs(app.noteZoom-1.5)<0.001,"Width/zoom use real editor preferences")
  let field=find("settings.search",root) as! NSSearchField
  w.makeFirstResponder(field);spin()
  // More than one result ensures keyboard movement is actually exercised,
  // not merely the Return route for a singleton.
  field.stringValue="текст";field.currentEditor()?.string=field.stringValue
  field.delegate?.controlTextDidChange?(Notification(name:NSControl.textDidChangeNotification,object:field));spin()
  let resultTable=find("settings.search.results",root) as! NSTableView
  let navigationEditor=field.currentEditor() as! NSTextView
  verified(resultTable.numberOfRows>1 && resultTable.selectedRow==0,"Broad real search has multiple ordered results")
  guard let resultsScroll=resultTable.enclosingScrollView as? OverlayThumbScrollView else{fatalError("Search results must use shared native overlay scrollbar")}
  verifyAppScrollbar(resultsScroll,"Settings search results")
  verified(field.delegate?.control?(field,textView:navigationEditor,doCommandBy:NSSelectorFromString("moveDown:"))==true &&
    resultTable.selectedRow==1,"Actual Down moves to the second result")
  verified(field.delegate?.control?(field,textView:navigationEditor,doCommandBy:NSSelectorFromString("moveUp:"))==true &&
    resultTable.selectedRow==0,"Actual Up restores the first result")
  field.stringValue="ONLY_NOTE_SECRET_TOKEN_8A3C";field.currentEditor()?.string=field.stringValue
  field.delegate?.controlTextDidChange?(Notification(name:NSControl.textDidChangeNotification,object:field));spin()
  verified(nav.searchResults.isEmpty && find("settings.search.empty",root) != nil,"Search does not expose note contents")
  let ed=field.currentEditor() as! NSTextView
  verified(field.delegate?.control?(field,textView:ed,doCommandBy:NSSelectorFromString("cancelOperation:"))==true,
    "Escape clears native settings search")
  verified(field.stringValue.isEmpty && (tabs.selectedTabViewItem?.identifier as? String)=="Редактор" && !app.readableNoteWidth,
    "Clearing search preserves the changed setting and its page")
  _=page("Библиотека")
  let favorite=find("settings.preference.favoriteFirst",root) as! NSSwitch
  verified(favorite.isEnabled && favorite.state == .off,"Previous favorite ordering is retained")
  favorite.state = .on;verified(NSApp.sendAction(favorite.action!,to:favorite.target,from:favorite),"Actual favorites toggle action")
  spin();verified(defaults.bool(forKey:"prioritizeFavoriteNotes"),"Favorites control writes existing key")
  for (query,title) in [("закрепить расположение","Закрепить расположение панелей"),("полная панель редактора","Полная панель редактора")] {
    let field=find("settings.search",root) as! NSSearchField
    w.makeFirstResponder(field);spin()
    field.stringValue=query;field.currentEditor()?.string=query
    field.delegate?.controlTextDidChange?(Notification(name:NSControl.textDidChangeNotification,object:field));spin()
    let results=find("settings.search.results",root) as! NSTableView
    guard let index=nav.searchResults.firstIndex(where:{$0.title==title && $0.sectionTitle=="Вид → Панели" && $0.sectionID=="command"}),
      let editor=field.currentEditor() as? NSTextView,let delegate=field.delegate else{fatalError("Missing moved panel command in search: "+title)}
    let prior=tabs.selectedTabViewItem, priorLock=defaults.bool(forKey:"workspaceLocked"),priorTools=defaults.bool(forKey:"workspaceFullTools")
    results.selectRowIndexes(IndexSet(integer:index),byExtendingSelection:false)
    verified(delegate.control?(field,textView:editor,doCommandBy:NSSelectorFromString("insertNewline:"))==true,"Real Return opens original View → Panels menu: "+title)
    spin()
    let visibleWindows=NSApp.windows.filter(\.isVisible).compactMap(\.contentView)
    let body=visibleWindows.flatMap(views).first{String(describing:type(of:$0))=="DropdownBody"}!
    let commands=views(body).compactMap{$0 as? NSButton}.compactMap{$0.accessibilityLabel()}
    verified(commands.contains(title) && ws.isSettingsVisible && tabs.selectedTabViewItem===prior,
      "Search leads to actual panel command without invented settings row")
    let escape=NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:[],timestamp:0,windowNumber:body.window!.windowNumber,
      context:nil,characters:"\u{1B}",charactersIgnoringModifiers:"\u{1B}",isARepeat:false,keyCode:53)!
    body.keyDown(with:escape);spin()
    verified(!ModernDropdown.isPresenting(anchoredAt:field) && ws.isSettingsVisible && tabs.selectedTabViewItem===prior &&
      defaults.bool(forKey:"workspaceLocked")==priorLock && defaults.bool(forKey:"workspaceFullTools")==priorTools,
      "Escape closes actual panel menu without toggling any setting or leaving current page")
  }
  let panel=openManagerFromSearch(),panelRoot=panel.contentView!
  verified(listTable(panel).numberOfRows==0 && find("workspace.layouts.empty",panelRoot) != nil &&
    find("workspace.layouts.rowActions.0",panelRoot)==nil && find("workspace.layouts.save",panelRoot) != nil,
    "Empty actual manager exposes only meaningful creation/reset actions, no disabled fake row controls")
  output(panelRoot,"layout-manager-empty")
  modal("workspace.layouts.save",panelRoot,title:"Сохранить",name:"Учебная")
  verified(layoutNames(panel)==["Учебная"],"Actual manager Create registers one real list row")
  let beforeRename=try JSONSerialization.jsonObject(with:defaults.data(forKey:"namedWorkspaceLayouts")!) as! [[String:Any]]
  modalAction(title:"Переименовать",name:"Учебная — переименована") {contextAction("Учебная","Переименовать…",panel)}
  verified(layoutNames(panel)==["Учебная — переименована"],"Real context rename updates exact list row")
  let afterRenameData=defaults.data(forKey:"namedWorkspaceLayouts")!
  let afterRename=try JSONSerialization.jsonObject(with:afterRenameData) as! [[String:Any]]
  verified(beforeRename.count==1 && afterRename.count==1 &&
    NSDictionary(dictionary:beforeRename[0].filter{$0.key != "name"}).isEqual(to:afterRename[0].filter{$0.key != "name"}),
    "Context rename changes only saved name, preserves actual geometry and visibility")
  modal("workspace.layouts.save",panelRoot,title:"Сохранить",name:"Временная раскладка")
  modalAction(title:"Отмена") {contextAction("Временная раскладка","Удалить…",panel)}
  verified(layoutNames(panel).contains("Временная раскладка"),"Cancelling actual context deletion leaves selected layout intact")
  modalAction(title:"Удалить") {contextAction("Временная раскладка","Удалить…",panel)}
  verified(layoutNames(panel)==["Учебная — переименована"],"Confirmed deletion affects exactly selected temporary row")
  output(panelRoot,"layout-manager-saved")
  panel.performClose(nil);spin()
  let goodBytes=defaults.data(forKey:"namedWorkspaceLayouts")!
  let invalid=Data("synthetic invalid named layouts".utf8)
  defaults.set(invalid,forKey:"namedWorkspaceLayouts")
  let errorPanel=openManagerFromView(),errorRoot=errorPanel.contentView!
  verified(find("workspace.layouts.error",errorRoot) != nil && find("workspace.layouts.save",errorRoot)==nil &&
    find("workspace.layouts.retry",errorRoot) != nil && defaults.data(forKey:"namedWorkspaceLayouts")==invalid,
    "Read failure is distinct and cannot silently overwrite malformed stored source")
  defaults.set(goodBytes,forKey:"namedWorkspaceLayouts")
  click("workspace.layouts.retry",errorRoot)
  verified(layoutNames(errorPanel)==["Учебная — переименована"] && defaults.data(forKey:"namedWorkspaceLayouts")==goodBytes,
    "Actual retry recovers restored fixture without rewriting it")
  let list=listTable(errorPanel)
  list.selectRowIndexes(IndexSet(integer:0),byExtendingSelection:false);errorPanel.makeFirstResponder(list)
  let enter=NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:[],timestamp:ProcessInfo.processInfo.systemUptime,
    windowNumber:errorPanel.windowNumber,context:nil,characters:"\r",charactersIgnoringModifiers:"\r",isARepeat:false,keyCode:36)!
  list.keyDown(with:enter);spin()
  verified(!errorPanel.isVisible && app.currentURL==note,"Native Return applies selected real saved layout without replacing document")
  if !ws.isSettingsVisible { app.showSettings();spin() }
  verified(ws.isSettingsVisible,"Settings remains reachable after applying a saved layout")
  // The actual current-document export route uses its prior native selector.
  let beforeReturn=w.frame
  click("settings.returnToApp",root)
  verified(!ws.isSettingsVisible && app.currentURL==note,"Back restores original document")
  verified(sameRect(w.frame,beforeReturn),"Returning after explicit layout actions does not further move or resize the window")
  app.showPDFSettings();spin()
  verified(ws.isSettingsVisible && (tabs.selectedTabViewItem?.identifier as? String)=="Экспорт PDF" &&
    settings.pdfSelection.selectedURL==note,"Direct PDF action reaches new Export area with exact current note")
  _=page("Интеграции")
  let labels=views(tabs.selectedTabViewItem!.view!).compactMap{($0 as? NSTextField)?.stringValue}
  verified(["Список по датам","Полотно дат","Избранные заметки","План на день"].allSatisfy{labels.contains($0)},
    "All four actual widget source groups remain; desktop WidgetKit not invoked")
  verified(find("settings.widgets.enabled",root) != nil && find("settings.widgets.refresh",root,visible:false) != nil,
    "Widget publication and dependent real refresh control remain in settings")
  if !WidgetBoardBridge.available {
    let publish=find("settings.widgets.enabled",root) as! NSControl
    let refresh=find("settings.widgets.refresh",root,visible:false) as! NSControl
    verified(!publish.isEnabled && (!refresh.isEnabled || refresh.isHiddenOrHasHiddenAncestor),
      "Unsigned fixture truthfully hides unavailable refresh rather than displaying a fake operation")
  }
  verifyAccountRow(page("Профиль"))
  verified(find("settings.account.protectionToggle",root) != nil && find("settings.profile.lockNow",root)==nil &&
    nav.matchingParameters(for:"ONLY_NOTE_SECRET_TOKEN_8A3C").isEmpty,
    "Real compact Account privacy page hides dependent actions while off, no note-content indexing")
  for alias in ["имя","аватар","фото","о себе","био","редактировать профиль","активность"] {
    verified(nav.matchingParameters(for:alias).filter{$0.sectionID=="Профиль" && $0.anchor?.identifier?.rawValue=="settings.account.openPage"}.count==1,
      "Prior profile search term resolves to the same actual account row: "+alias)
  }
  selectQuery("био","Профиль","settings.account.openPage")
  verified(ws.isSettingsVisible && !ws.isPersonalProfileVisible,"Search reveals the shared identity without activating it")
  click("settings.account.openPage",root)
  wait("Actual single Account row opens the real personal profile"){ws.isPersonalProfileVisible && !ws.isSettingsVisible}
  let profile=ws.personalProfilePage!
  click("profile.page.edit",profile)
  verified(profile.isEditing && find("profile.edit.name",profile) != nil && find("profile.edit.bio",profile) != nil,
    "Former name and bio commands are both preserved in the actual shared profile editor")
  click("profile.edit.cancel",profile)
  verified(!profile.isEditing,"Cancel returns to the actual profile without changing it")
  click("profile.page.back",profile)
  wait("Profile Back restores the original note after the shared Account route"){!ws.isPersonalProfileVisible && app.currentURL==note}
  if !ws.isSettingsVisible {app.showSettings();spin()}
  verifyAccountRow(page("Профиль"))
  let finalSettingsFrame=w.frame
  click("settings.returnToApp",root)
  verified(sameRect(w.frame,finalSettingsFrame),"Final Settings Back retains actual prior frame without explicit resize")
  let finalBytes=try Data(contentsOf:note)
  verified(!ws.isSettingsVisible && app.currentURL==note && finalBytes==original,
    "Settings including search, profile values and layout changes leave Markdown itself unchanged")
  let saved=Expected(profileID:profileID,documentID:docID,processID:ProcessInfo.processInfo.processIdentifier,bytes:original,
    layout:defaults.data(forKey:"namedWorkspaceLayouts")!,untouchedGrid:"dense",editorStyle:defaults.data(forKey:"editorStyle")!,
    fontName:app.editorStyle!.fontName,fontSize:app.editorStyle!.fontSize)
  try JSONEncoder().encode(saved).write(to:expectedFile,options:.atomic)
  defaults.synchronize();w.orderOut(nil)
  print("SETTINGS SEED RESULT: \(count) passed; 0 failed")
}
/// Only exercised after profile-seed FAILURE. It uses a bare AppKit window,
/// no NotesApp or profile page, the same LaunchServices runner and real remote
/// file-panel service. Its success NEVER overrides the failed product check.
@MainActor func runNativeFilePanelDiagnostic() throws {
  let w=NSWindow(contentRect:NSRect(x:100,y:100,width:480,height:300),styleMask:[.titled,.closable],backing:.buffered,defer:false)
  w.isReleasedWhenClosed=false; w.title="Synthetic native chooser diagnostic"
  qaRequestPanelForeground(w,label:"MINIMAL PANEL")
  let started=Date()
  let panel=NSOpenPanel()
  panel.canChooseFiles=true;panel.canChooseDirectories=false;panel.allowsMultipleSelection=false
  panel.directoryURL=fixture
  var response:NSApplication.ModalResponse?
  print("MINIMAL PANEL BEGIN native NSOpenPanel, no Knota controllers")
  panel.beginSheetModal(for:w){ value in response=value }
  print("MINIMAL PANEL ACTION RETURNED after \(Date().timeIntervalSince(started))s attached=\(String(describing:w.attachedSheet?.className)) visible=\(panel.isVisible)")
  wait("Bare AppKit NSOpenPanel is visible and attached to its real window",timeout:20){ w.attachedSheet===panel && panel.sheetParent===w && panel.isVisible }
  panel.cancel(nil)
  wait("Bare AppKit panel sends Cancel and detaches"){w.attachedSheet==nil && response == .cancel}
  w.orderOut(nil)
}

@MainActor func runRequestedChecks() throws {
  if CommandLine.arguments.contains("--profile-photo-probe") {try runNativeFilePanelDiagnostic()}
  else if CommandLine.arguments.contains("--profile-demo") {try runPrivateProfileDemo()}
  else if CommandLine.arguments.contains("--profile-seed") || CommandLine.arguments.contains("--profile-cold") {
    try runPrivateProfile(cold:CommandLine.arguments.contains("--profile-cold"))
  } else { try run() }
}

try MainActor.assumeIsolated {
  try qaRunNativeChecks({ try runRequestedChecks() },count:{count})
}
