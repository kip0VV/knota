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
struct Expected:Codable {let profileID:UUID;let documentID:UUID;let processID:Int32;let bytes:Data;let layout:Data;let untouchedGrid:String}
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
@MainActor func choose(_ id:String,_ option:String,_ root:NSView){
  guard let button=find(id,root) as? ModernPopUpButton else{fatalError("Missing actual selector "+id)}
  _=button.scrollToVisible(button.bounds);root.layoutSubtreeIfNeeded();spin()
  button.performClick(nil);spin()
  let rows=NSApp.windows.filter(\.isVisible).compactMap(\.contentView).flatMap(views).compactMap{$0 as? NSButton}
    .filter{String(describing:type(of:$0))=="DropdownRow" && $0.isEnabled && $0.accessibilityLabel()==option}
  verified(rows.count==1,"Actual selector \(id) contains option \(option)")
  rows[0].performClick(nil);spin()
  verified(button.titleOfSelectedItem==option,"Actual selected value "+option)
}
@MainActor func eval(_ js:String,_ view:WKWebView)->Any?{
  var done=false,value:Any?,failure:Error?
  view.evaluateJavaScript(js){v,e in value=v;failure=e;done=true}
  wait("WebKit responds to actual document probe"){done}
  verified(failure==nil,"JavaScript completed")
  return value
}
@MainActor func modal(_ id:String,_ root:NSView,title:String,name:String?=nil){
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
  click(id,root)
  verified(responded,"Actual modal accepted: "+title)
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
    ("Редактор","Редактор и чтение"),("Библиотека","Библиотека и хранение"),("Рабочее пространство","Рабочее пространство"),
    ("Планирование","Планирование"),("Интеграции","Виджеты"),("Горячие клавиши","Сочетания клавиш"),
    ("Экспорт PDF","Экспорт"),("Профиль","Учётная запись")]
  verified(tabs.tabViewItems.count==10 && expectedPages.allSatisfy{pair in
    tabs.tabViewItems.contains{($0.identifier as? String)==pair.0 && $0.label==pair.1}},
    "All ten distinct promised settings pages exist")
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
    guard let revealed=nav.lastRevealedParameter,let row=revealed.anchor as? SettingsFormRow,
      let target=tabs.selectedTabViewItem?.view as? SettingsPageScrollView,let doc=target.documentView else{fatalError("Missing revealed row")}
    verified(revealed.id==result.id && (tabs.selectedTabViewItem?.identifier as? String)==expectedSection &&
      field.stringValue.isEmpty,"Return clears query and opens exact section")
    let rowRect=row.convert(row.bounds,to:doc),visible=target.documentVisibleRect
    verified(rowRect.intersects(visible) && row.searchHighlightVisible,"Actual revealed setting is scrolled into view and briefly highlighted")
    output(root,cold ? "cold-search" : "search-"+rowID.replacingOccurrences(of:".",with:"-"))
    spin(1.45)
    verified(!row.searchHighlightVisible,"Search highlight returns to neutral, not a latched selection")
  }
  if cold {
    let saved=try JSONDecoder().decode(Expected.self,from:Data(contentsOf:expectedFile))
    let storedProfile=try registry.load()
    verified(profileID==saved.profileID && storedProfile?.accent=="blue","Exact persisted profile and chosen accent survive cold restart")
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
    _=page("Редактор")
    verified((find("settings.editor.readingWidth",root) as? NSPopUpButton)?.titleOfSelectedItem=="По ширине панели" &&
      (find("settings.editor.zoomChoice",root) as? NSPopUpButton)?.titleOfSelectedItem=="150%","Cold controls reflect actual width/zoom")
    _=page("Рабочее пространство")
    verified((find("settings.layout.picker",root) as? NSPopUpButton)?.itemArray.contains{$0.title=="Учебная — переименована"}==true,
      "Cold real picker still contains renamed layout")
    output(root,"cold-layout")
    selectQuery("длина строки","Редактор","settings.editor.width")
    defaults.removePersistentDomain(forName:domain);defaults.synchronize();w.orderOut(nil)
    print("SETTINGS COLD RESULT: \(count) passed; 0 failed");return
  }
  let docID=try NoteLinkIdentity.ensure(for:note,root:library)
  // Visit all sections through actual sidebar buttons at real wide and
  // minimum sizes. Measure the live page/row geometry and scroll endpoints,
  // keeping visual inspection separate from these assertions.
  for (themeIndex,themeName) in [(0,"system"),(1,"light"),(2,"dark")] {
    _=page("Оформление");click("settings.appearance.\(themeIndex)",root)
    verified(defaults.string(forKey:"appearance")==themeName,"Actual theme button applies "+themeName)
    for size in [NSSize(width:1160,height:760),NSSize(width:640,height:430)] {
      w.setContentSize(size);spin(0.25)
      var sawStacked=false
      for (id,label) in expectedPages {
        let p=page(id);p.scrollToTop();spin()
        checkWindow(size,"\(themeName) \(Int(size.width))×\(Int(size.height)) \(id)")
        guard let doc=p.documentView else{fatalError("Missing scroll document")}
        let labelFrame=p.titleField.convert(p.titleField.bounds,to:doc)
        verified(p.titleField.stringValue==label && p.documentVisibleRect.contains(labelFrame),
          "\(themeName) \(Int(size.width)): top heading visible for "+label)
        let stackRect=p.contentStack.convert(p.contentStack.bounds,to:doc)
        verified(p.contentStack.bounds.width>0 && p.contentStack.bounds.width<=SettingsPageScrollView.maximumContentWidth+1 &&
          doc.bounds.contains(stackRect.insetBy(dx:0.5,dy:0.5)),
          "Actual bounded readable column fits the real scroll document "+id)
        for row in views(doc).compactMap({$0 as? SettingsFormRow}) where !row.isHiddenOrHasHiddenAncestor && !row.controls.isEmpty {
          let titleRect=row.titleField.convert(row.titleField.bounds,to:doc),controlRect=row.controlContainer.convert(row.controlContainer.bounds,to:doc)
          sawStacked = sawStacked || row.isStacked
          verified(row.bounds.width>0 && !titleRect.intersects(controlRect) &&
            row.bounds.contains(row.controlContainer.convert(row.controlContainer.bounds,to:row).insetBy(dx:0.5,dy:0.5)),
            "No control/title overlap: \(id), \(row.titleField.stringValue)")
          if row.isStacked {
            verified(controlRect.minY>=titleRect.maxY-1,"Narrow/stacked row keeps reading order: "+row.titleField.stringValue)
          } else {
            let trailing=controlRect.maxX,edge=row.convert(row.bounds,to:doc).maxX
            let visibleControls=row.controls.filter{!$0.isHiddenOrHasHiddenAncestor}
            // Native controls such as NSSwitch have AppKit alignment insets:
            // the raw frame includes a small non-content focus/bezel margin.
            // Check the actual alignment rect of the last rendered control,
            // not that invisible margin, with the same one-point tolerance.
            let actualTrailing=visibleControls.last.flatMap{control in
              control.superview.map{$0.convert(control.alignmentRect(forFrame:control.frame),to:doc).maxX}
            } ?? trailing
            if abs(trailing-edge)>1.1 || abs(actualTrailing-trailing)>1.1 {
              let raw=visibleControls.last.map{$0.convert($0.bounds,to:doc).maxX}
              print("TRAILING GEOMETRY",id,row.titleField.stringValue,"row",edge,"container",trailing,"aligned last control",actualTrailing,"raw",raw as Any,"type",visibleControls.last.map{String(describing:type(of:$0))} as Any)
            }
            verified(abs(trailing-edge)<=1.1 && abs(actualTrailing-trailing)<=1.1,
              "Non-stacked row places actual controls against a shared trailing edge: "+row.titleField.stringValue)
          }
        }
        let maxY=max(0,doc.bounds.height-p.contentView.bounds.height)
        p.contentView.scroll(to:NSPoint(x:0,y:maxY));p.reflectScrolledClipView(p.contentView);spin(0.06)
        verified(p.documentVisibleRect.maxY>=min(doc.bounds.height,maxY+p.contentView.bounds.height)-1 &&
          p.documentVisibleRect.maxY>=stackRect.maxY-1,
          "Bottom of actual content, including its last group, is reachable: "+label)
        p.scrollToTop();spin(0.06)
        if themeName=="dark" || (themeName=="light" && ["Общие","Оформление","Редактор","Библиотека","Рабочее пространство","Интеграции"].contains(id)){
          let safe=String(expectedPages.firstIndex(where:{$0.0==id})!+1)
          output(root,"\(themeName)-\(Int(size.width))-page-\(safe)")
        }
      }
      if size.width==640 {verified(sawStacked,"Real small-window rows use readable stacked layout")}
    }
  }
  w.setContentSize(NSSize(width:1160,height:760));spin()
  _=page("Общие")
  requireRows(["settings.startupScreen","settings.general.workspace"],in:tabs.selectedTabViewItem!.view as! SettingsPageScrollView)
  choose("settings.startupScreen","Последняя заметка и расположение",root)
  verified(!defaults.bool(forKey:"startupShowHome"),"Real startup control writes existing key")
  _=page("Оформление")
  choose("settings.profileAccent","Синий",root)
  verified(try registry.load()?.accent=="blue" && app.profileAccentChoice=="blue","Real accent uses existing profile storage")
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
  _=page("Рабочее пространство")
  let picker=find("settings.layout.picker",root) as! ModernPopUpButton
  verified(!picker.isEnabled && picker.titleOfSelectedItem=="Нет сохранённых раскладок","Real empty workspace state")
  modal("settings.layout.save",root,title:"Сохранить",name:"Учебная")
  verified(picker.isEnabled && picker.titleOfSelectedItem=="Учебная","Actual create registers one named layout")
  let beforeRename=try JSONSerialization.jsonObject(with:defaults.data(forKey:"namedWorkspaceLayouts")!) as! [[String:Any]]
  modal("settings.layout.rename",root,title:"Переименовать",name:"Учебная — переименована")
  verified(picker.titleOfSelectedItem=="Учебная — переименована","Real rename updates selection without recapture")
  let afterRenameData=defaults.data(forKey:"namedWorkspaceLayouts")!
  let afterRename=try JSONSerialization.jsonObject(with:afterRenameData) as! [[String:Any]]
  verified(beforeRename.count==1 && afterRename.count==1 &&
    NSDictionary(dictionary:beforeRename[0].filter{$0.key != "name"}).isEqual(to:afterRename[0].filter{$0.key != "name"}),
    "Rename changes only saved name, preserves saved geometry and visibility")
  modal("settings.layout.save",root,title:"Сохранить",name:"Временная раскладка")
  modal("settings.layout.remove",root,title:"Удалить")
  verified(picker.itemArray.contains{$0.title=="Учебная — переименована"} && !picker.itemArray.contains{$0.title=="Временная раскладка"},
    "Confirmed removal affects only selected temporary layout")
  if picker.titleOfSelectedItem != "Учебная — переименована" {
    choose("settings.layout.picker","Учебная — переименована",root)
  }
  click("settings.layout.apply",root)
  verified(app.currentURL==note,"Applying saved layout does not replace the current document")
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
  verified(find("settings.widgets.enabled",root) != nil && find("settings.widgets.refresh",root) != nil,
    "Widget publication and refresh controls remain real")
  if !WidgetBoardBridge.available {
    let publish=find("settings.widgets.enabled",root) as! NSControl
    let refresh=find("settings.widgets.refresh",root) as! NSControl
    verified(!publish.isEnabled && !refresh.isEnabled,
      "Unsigned fixture truthfully disables WidgetKit operations that have no real app-group capability")
  }
  _=page("Профиль")
  verified(find("settings.profile.lockNow",root) != nil && nav.matchingParameters(for:"ONLY_NOTE_SECRET_TOKEN_8A3C").isEmpty,
    "Real privacy page, no note-content indexing")
  let finalSettingsFrame=w.frame
  click("settings.returnToApp",root)
  verified(sameRect(w.frame,finalSettingsFrame),"Final Settings Back retains actual prior frame without explicit resize")
  let finalBytes=try Data(contentsOf:note)
  verified(!ws.isSettingsVisible && app.currentURL==note && finalBytes==original,
    "Settings including search, profile values and layout changes leave Markdown itself unchanged")
  let saved=Expected(profileID:profileID,documentID:docID,processID:ProcessInfo.processInfo.processIdentifier,bytes:original,
    layout:defaults.data(forKey:"namedWorkspaceLayouts")!,untouchedGrid:"dense")
  try JSONEncoder().encode(saved).write(to:expectedFile,options:.atomic)
  defaults.synchronize();w.orderOut(nil)
  print("SETTINGS SEED RESULT: \(count) passed; 0 failed")
}
try MainActor.assumeIsolated {
  if CommandLine.arguments.contains("--profile-seed") || CommandLine.arguments.contains("--profile-cold") {
    try runPrivateProfile(cold:CommandLine.arguments.contains("--profile-cold"))
  } else { try run() }
}
