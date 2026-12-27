import Cocoa
setbuf(stdout, nil)
let application = NSApplication.shared
let domain = "io.github.kip0vv.SimpleNotes.control-reference-tests"
precondition(Bundle.main.bundleIdentifier == domain)
let defaults = UserDefaults.standard, manager = FileManager.default
let fixture = manager.temporaryDirectory.appendingPathComponent("KnotaControlAudit-" + UUID().uuidString)
try manager.createDirectory(at: fixture, withIntermediateDirectories: true)
defaults.removePersistentDomain(forName: domain)
defer { defaults.removePersistentDomain(forName: domain); try? manager.removeItem(at: fixture) }
let names = [("Идеи", "Сделать заметки проще и удобнее.\n\n## Что попробовать\n\n- [ ] Оставить больше места для текста\n- [ ] Сохранить расположение панелей"),
  ("Python", "Заметки по изучению, ссылки и идеи."), ("Обзор редизайна", "Что улучшилось, что ещё доработать."), ("План на выходные", "Поездка, дела, покупки.")]
for (name, body) in names { try body.write(to: fixture.appendingPathComponent(name + ".md"), atomically: true, encoding: .utf8) }
// A real distinct destination keeps the Move command meaningfully testable.
try manager.createDirectory(at:fixture.appendingPathComponent("Архив",isDirectory:true), withIntermediateDirectories:true)
let first = fixture.appendingPathComponent("Идеи.md")
let overview = fixture.appendingPathComponent("Обзор редизайна.md")
let overviewID = try NoteLinkIdentity.ensure(for: overview, root: fixture)
try (names[1].1 + "\n[Обзор редизайна](" + NoteLinkIdentity.url(for: overviewID).absoluteString + ")").write(to: fixture.appendingPathComponent("Python.md"), atomically: true, encoding: .utf8)
let canvasNote = fixture.appendingPathComponent("План на выходные.md")
let store = FreeCanvasStore(root: fixture), canvasID = try store.ensureID(for: canvasNote)
let sketch = FreeCanvasDocument(objects: [FreeCanvasObject(kind: .shape, points: [CGPoint(x: 12, y: 20), CGPoint(x: 165, y: 89)], width: 5, shape: .rectangle), FreeCanvasObject(kind: .text, frame: CGRect(x: 34,y:38,width:120,height:38), text: "Парк", width: 20), FreeCanvasObject(kind: .shape, points: [CGPoint(x:165,y:52),CGPoint(x:280,y:60)], width:5, shape:.arrow), FreeCanvasObject(kind:.shape,points:[CGPoint(x:284,y:30),CGPoint(x:455,y:105)],rgba:[0.34,0.69,0.83,1],width:5,shape:.rectangle), FreeCanvasObject(kind:.text,frame:CGRect(x:305,y:49,width:150,height:40),text:"Кофейня",width:20)])
try store.save(sketch, id: canvasID)
let day = DateBoardCard.day(Date())
_ = try DateDayPlanStore(defaults: defaults).save([DayPlanTask(day: day,text:"Проверить список", time:"09:00"),DayPlanTask(day:day,text:"Позвонить в сервис",time:"14:00")],library: fixture)
defaults.set(fixture.path, forKey:"notesDirectory"); defaults.set(false,forKey:"startupShowHome"); defaults.set(false,forKey:"notificationsEnabled")
let app = NotesApp(); app.pendingRegularWindow = true
app.applicationDidFinishLaunching(Notification(name:NSApplication.didFinishLaunchingNotification))
func spin(_ duration: Double = 0.25) { RunLoop.current.run(until:Date().addingTimeInterval(duration)) }
spin(0.5)
app.window.setContentSize(NSSize(width:1200,height:800)); app.openNote(first); spin()
let ws = app.floatingWorkspace!
func descend(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descend) }
func find(_ id: String) -> NSView? { descend(ws.host).first { ($0.identifier?.rawValue == id || $0.accessibilityIdentifier() == id) && !$0.isHiddenOrHasHiddenAncestor } }
func capture(_ view: NSView, _ name: String) throws {
  guard let output = ProcessInfo.processInfo.environment["CONTROL_SNAPSHOTS"] else { fatalError("No output path") }
  view.layoutSubtreeIfNeeded(); view.displayIfNeeded()
  guard let bitmap = view.bitmapImageRepForCachingDisplay(in:view.bounds) else { fatalError("No native bitmap") }
  view.cacheDisplay(in:view.bounds,to:bitmap)
  try bitmap.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:output).appendingPathComponent(name))
}
let prefix=ProcessInfo.processInfo.environment["CONTROL_PREFIX"] ?? "after"
var auditChecks = 0
func verify(_ condition: @autoclosure () -> Bool, _ why: String) { precondition(condition(), why); auditChecks += 1 }
func pixels(_ v:NSView)->Data {
  v.displayIfNeeded()
  let rep=v.bitmapImageRepForCachingDisplay(in:v.bounds)!
  v.cacheDisplay(in:v.bounds,to:rep)
  return rep.representation(using:.png,properties:[:])!
}
func dropdownRows(_ body:NSView)->[NSButton] {
  descend(body).compactMap{$0 as? NSButton}.filter{String(describing:type(of:$0))=="DropdownRow" && $0.isEnabled}
}
func sendKey(_ keyCode:UInt16,body:NSView) {
  let chars:[UInt16:String]=[125:"\u{F701}",126:"\u{F700}",36:"\r",53:"\u{1B}"]
  let event=NSEvent.keyEvent(with:.keyDown,location:.zero,modifierFlags:[],timestamp:0,
    windowNumber:body.window!.windowNumber,context:nil,characters:chars[keyCode] ?? "",
    charactersIgnoringModifiers:chars[keyCode] ?? "",isARepeat:false,keyCode:keyCode)!
  body.keyDown(with:event);spin()
}
func pointer(_ type:NSEvent.EventType,row:NSButton) {
  let local=CGPoint(x:row.bounds.midX,y:row.bounds.midY)
  let e=NSEvent.enterExitEvent(with:type,location:row.convert(local,to:nil),modifierFlags:[],
    timestamp:0,windowNumber:row.window!.windowNumber,context:nil,eventNumber:1,trackingNumber:1,userData:nil)!
  if type == .mouseEntered {row.mouseEntered(with:e)} else {row.mouseExited(with:e)}
  spin()
}
func checkScopeInput(_ scope:NSButton,theme:String) throws {
  let previous=app.window.firstResponder
  scope.performClick(nil);spin()
  guard let body=menuBody(),let hover=dropdownRows(body).first(where:{$0.accessibilityLabel()=="Избранное"}) else{fatalError("Scope hover choice missing")}
  let checked=dropdownRows(body).first(where:{$0.accessibilityLabel()=="Все заметки"})!
  precondition(dropdownRows(body).contains{$0.accessibilityLabel()=="Доски"} && !dropdownRows(body).contains{ ($0.accessibilityLabel() ?? "").localizedCaseInsensitiveContains("наброск") }, "Library dropdown has separate Notes and Boards but no legacy sketch filter")
  precondition((checked.accessibilityValue() as? String)=="Выбрано","Current scope has actual selected accessibility state")
  let before=pixels(hover);pointer(.mouseEntered,row:hover);let over=pixels(hover)
  precondition(before != over,"Actual pointer entering row changes hover rendering")
  try capture(body,prefix+"-"+theme+"-scope-hover.png")
  pointer(.mouseExited,row:hover)
  precondition(pixels(hover)==before,"Actual pointer exit clears hover without leaving keyboard focus on row")
  sendKey(53,body:body)
  precondition(menuBody()==nil && app.nativeLibraryNavigation?.scope == .all && app.window.firstResponder===previous,"Esc closes dropdown preserving scope and originating focus")
  scope.performClick(nil);spin()
  guard let keyboardBody=menuBody() else{fatalError("Scope keyboard popup missing")}
  let selected=dropdownRows(keyboardBody).first(where:{$0.accessibilityLabel()=="Все заметки"})!
  let next=dropdownRows(keyboardBody).first(where:{$0.accessibilityLabel()=="Недавние"})!
  let noFocus=pixels(next)
  sendKey(125,body:keyboardBody)
  precondition(pixels(next) != noFocus && (selected.accessibilityValue() as? String)=="Выбрано", "Keyboard focus moves to another row while current check stays unchanged")
  try capture(keyboardBody,prefix+"-"+theme+"-scope-keyboard-focus.png")
  sendKey(36,body:keyboardBody)
  precondition(menuBody()==nil && app.nativeLibraryNavigation?.scope == .recent,"Down/Return selects actual next scope")
  scope.performClick(nil);spin()
  guard let restoreBody=menuBody(),let all=dropdownRows(restoreBody).first(where:{$0.accessibilityLabel()=="Все заметки"}) else{fatalError("Scope restore missing")}
  all.performClick(nil);spin()
  precondition(app.nativeLibraryNavigation?.scope == .all && menuBody()==nil,"Click restores exact scope")
}
func menuBody() -> NSView? {
  NSApp.windows.filter(\.isVisible).compactMap(\.contentView).flatMap(descend).first { String(describing:type(of:$0)) == "DropdownBody" && $0.acceptsFirstResponder }
}
func captureMenu(_ button:NSButton,_ name:String) throws {
  let idle=pixels(button)
  button.performClick(nil); spin(0.3)
  guard let body=menuBody(), let menuWindow = body.window else { fatalError("No real native dropdown: \(name)") }
  let anchorScreen=app.window.convertToScreen(button.convert(button.bounds,to:nil))
  precondition(menuWindow.identifier?.rawValue=="modernDropdownPanel" &&
    menuWindow.styleMask.contains(.borderless) && menuWindow.frame.size==body.bounds.size,
    "Actual dropdown window equals its rounded body; no system bubble or arrow")
  precondition(menuWindow.parent===app.window,"Native child panel anchored to originating app window")
  let gap = max(anchorScreen.minY-menuWindow.frame.maxY, menuWindow.frame.minY-anchorScreen.maxY)
  precondition(abs(gap-6)<1,"Actual dropdown has 6pt anchor gap on selected side")
  print("\(name): anchor=\(anchorScreen), popup=\(menuWindow.frame), body=\(body.bounds), gap=\(gap)")
  try capture(body,name+".png")
  ModernDropdown.dismiss(anchoredAt:button); spin(0.25)
  precondition(menuBody()==nil && pixels(button)==idle,"Popup dismissed synchronously; idle anchor pixels unchanged")
}
// Use the actual note menu button and its native dropdown, not constructed menu items.
func verifyNoteChrome(_ theme: String) throws {
  let read = find("noteReadingToggle") as! ModernButton
  let map = find("noteBottomMapToggle") as! ModernButton
  guard let actions=find("noteDocumentTitle") as? ModernButton else { fatalError("Actual document title menu missing") }
  verify(actions.title==first.deletingPathExtension().lastPathComponent && actions.accessibilityRole() == .popUpButton,
         "The real filename, not a document heading or ellipsis, opens the accessible title menu")
  func buttonWidth(_ button: ModernButton) -> CGFloat { button.frame.width }
  func position(_ button: ModernButton) -> NSRect { button.convert(button.bounds, to: ws.main.header) }
  func menuRows() -> [NSButton] { dropdownRows(menuBody()!) }
  func select(_ title: String) {
    guard let row = menuRows().first(where: { $0.accessibilityLabel() == title }) else {
      fatalError("Missing real menu item: " + title)
    }
    row.performClick(nil); spin()
  }
  app.window.setContentSize(NSSize(width:1200,height:800)); spin()
  verify(read.compactTitlebar && map.compactTitlebar && read.font == map.font && read.frame.height == map.frame.height,
         "Reading and Map use the same compact component geometry")
  verify(abs(buttonWidth(read) - read.intrinsicContentSize.width) <= 1 && buttonWidth(read) < 100,
         "Reading content width is measured, not a 132-point reserved tile")
  let mapFrame = position(map)
  read.performClick(nil); spin()
  verify(app.mode.selectedSegment == 1 && read.title == "Редактировать" &&
    abs(buttonWidth(read) - read.intrinsicContentSize.width) <= 1, "Full Edit title fits its natural button width")
  verify(abs(position(map).minX - mapFrame.minX) <= 1 && abs(buttonWidth(map) - mapFrame.width) <= 1,
         "Dynamic label cannot stretch or relocate the trailing Map control")
  try capture(ws.main.header, "\(prefix)-\(theme)-compact-edit-header.png")
  read.performClick(nil); spin()
  map.performClick(nil); spin()
  verify(ws.bottomMapRequested && map.state == .on && map.showsSelection,
         "Actual Map action has persistent selected appearance")
  map.performClick(nil); spin()
  verify(!ws.bottomMapRequested && map.state == .off, "Map deactivation clears selected state")
  app.window.setContentSize(NSSize(width:640,height:620)); spin()
  verify(!read.isHidden && read.imagePosition != .imageOnly && read.title == "Чтение" &&
         abs(buttonWidth(read) - read.intrinsicContentSize.width) <= 1,
         "Reading retains complete label at the real minimum window size")
  try capture(ws.main.header, "\(prefix)-\(theme)-compact-640-header.png")
  read.performClick(nil); spin()
  verify(!read.isHidden && read.accessibilityLabel() == "Редактировать" &&
         abs(buttonWidth(read) - read.intrinsicContentSize.width) <= 1,
         "Minimum-size Edit retains accessible name and does not clip")
  read.performClick(nil); spin()
  app.window.setContentSize(NSSize(width:1200,height:800)); spin()
  actions.performClick(nil); spin()
  let names = menuRows().compactMap{$0.accessibilityLabel()}
  let oldFav=app.isFavorite(first), oldPin=app.pinnedNotePaths.contains(app.relativePath(first))
  let favTitle = oldFav ? "Убрать из избранного" : "В избранное"
  let pinTitle = oldPin ? "Открепить заметку" : "Закрепить заметку"
  verify(names == [favTitle,pinTitle,"Переименовать…","Переместить в…","Вид текста","Режим фокуса",
    "Оглавление","Вынести в отдельное окно","История изменений…","Экспорт PDF…","Другие действия","Переместить в Корзину…"],
    "Actual document title menu has the complete ordered groups without global board creation: \(names)")
  try capture(menuBody()!, "\(prefix)-\(theme)-note-actions.png")
  select("Другие действия")
  let extra=menuRows().compactMap{$0.accessibilityLabel()}
  verify(extra == ["Назад","Показать в Finder","Не группировать","В граф связей…","Напомнить…","Создать копию","Цвет","На полотно дат…"],
    "Previous map/date and contextual commands are actually reachable in their secondary group: \(extra)")
  select("В граф связей…")
  verify(menuRows().contains{($0.accessibilityLabel() ?? "").localizedCaseInsensitiveContains("нов")}, "Actual graph attachment offers creating a map")
  select("Назад"); select("Назад")
  select(favTitle)
  verify(app.isFavorite(first) != oldFav && app.currentURL==first,"Favorite action changes only the open fixture document")
  actions.performClick(nil);spin();select(oldFav ? "В избранное" : "Убрать из избранного")
  verify(app.isFavorite(first)==oldFav,"Favorite is reversible from the same real title menu")
  actions.performClick(nil);spin();select(pinTitle)
  verify(app.pinnedNotePaths.contains(app.relativePath(first)) != oldPin && app.currentURL==first,"Pin action refers to the same current file")
  actions.performClick(nil);spin();select(oldPin ? "Закрепить заметку" : "Открепить заметку")
  verify(app.pinnedNotePaths.contains(app.relativePath(first))==oldPin,"Pin is reversible from the title menu")
  actions.performClick(nil);spin()
  let initial = app.readableNoteWidth
  select("Вид текста")
  let choices = menuRows()
  let chosen = choices.first{$0.accessibilityLabel() == (initial ? "Комфортная ширина" : "По ширине панели")}!
  verify((chosen.accessibilityValue() as? String) == "Выбрано", "Width submenu reports true current choice")
  try capture(menuBody()!, "\(prefix)-\(theme)-text-width-menu.png")
  select(initial ? "По ширине панели" : "Комфортная ширина")
  verify(app.readableNoteWidth != initial && app.currentURL == first && menuBody() == nil,
         "Selecting alternate width changes only the view preference and closes dropdown")
  actions.performClick(nil); spin(); select("Вид текста"); select(initial ? "Комфортная ширина" : "По ширине панели")
  verify(app.readableNoteWidth == initial, "Explicit width choice restores preference")
  actions.performClick(nil); spin(); select("Режим фокуса")
  verify(app.readingFocus.isActive && app.mode.selectedSegment == 1 && app.currentURL == first,
         "Menu Focus enters actual full-window reading overlay")
  app.readingFocusButton.performClick(nil); spin()
  verify(!app.readingFocus.isActive && app.mode.selectedSegment == 0 && app.currentURL == first,
         "Actual focus Edit button returns to the original document")
  let insert = NSApp.mainMenu?.item(withTitle:"Вставка")?.submenu?.items.first {
    $0.action == #selector(NotesApp.showNoteBoardFromMenu)
  }
  verify(insert != nil, "Separate board creation remains accessible in global menu")
}
for theme in ["dark","light"] {
  defaults.set(theme,forKey:"appearance"); app.applyTheme(); spin()
  app.showWorkArea(); app.window.setContentSize(NSSize(width:1200,height:800)); spin()
  try verifyNoteChrome(theme)
  try capture(ws.host,"\(prefix)-\(theme)-workspace-1200.png")
  try capture(ws.sidebar,"\(prefix)-\(theme)-library-controls.png")
  try capture(ws.main.header,"\(prefix)-\(theme)-note-header.png")
  // The actual compact toolbar is one row; no persistent search field
  // occupies a second line. Search invokes the existing indexed overlay.
  let libraryIDs=["libraryScopePicker","libraryNewNote","libraryListActions","libraryGlobalSearch"]
  let libraryButtons=libraryIDs.map { id -> NSButton in
    guard let button=find(id) as? NSButton else{fatalError("Missing compact library control "+id)}
    return button
  }
  let libraryFrames=libraryButtons.map{$0.convert($0.bounds,to:ws.sidebar)}
  verify(find("librarySearchField")==nil,"Standard library no longer has a permanent search field")
  verify(libraryButtons.allSatisfy{$0.isEnabled && !($0.accessibilityLabel() ?? "").isEmpty},"All four compact library controls are real accessible actions")
  verify(libraryFrames.allSatisfy{ws.sidebar.bounds.contains($0) && abs($0.midY-libraryFrames[0].midY)<1},
         "All four library actions fit on a single shared row")
  verify(zip(libraryFrames,libraryFrames.dropFirst()).allSatisfy{left,right in left.maxX <= right.minX+1},
         "Scope left, then New, Sort/actions, Search without overlapping hit areas")
  // Log the actual cell state on hosted AppKit too, rather than a single
  // aggregate assertion that cannot identify a missing symbol/configuration.
  for button in libraryButtons.dropFirst() {
    let title=button.title, ax=button.accessibilityLabel() ?? "", tooltip=button.toolTip ?? ""
    let action=button.action.map{NSStringFromSelector($0)} ?? "nil"
    print("LIBRARY HEADER",button.identifier?.rawValue ?? "?", "image",button.image != nil,
      "position",button.imagePosition.rawValue,"enabled",button.isEnabled,"title",title,
      "AX",ax,"tooltip",tooltip,"bounds",button.bounds,"target",button.target != nil,"action",action)
    verify(button.image != nil && button.imagePosition == .imageOnly && button.bounds.width>=ModernSpacing.compactControl-1 &&
      button.bounds.height>=ModernSpacing.compactControl-1 && title.isEmpty && !ax.isEmpty && !tooltip.isEmpty &&
      button.isEnabled && button.target != nil && button.action != nil,
      "Trailing library command uses an enabled accessible compact image-only hit target: "+(button.identifier?.rawValue ?? "?"))
  }
  let scope=libraryButtons[0]
  try captureMenu(scope,"\(prefix)-\(theme)-scope-dropdown")
  try checkScopeInput(scope,theme:theme)
  let more=find("noteDocumentTitle") as! ModernButton
  // The actual note editor's title opens immediately and can close through
  // the input monitor. Inject native events; never move the user's pointer.
  ModernDropdown.setAnimationAccessibilityOverride(reduceMotion:false,reduceTransparency:false)
  more.performClick(nil)
  guard let animated=menuBody(),let animation=animated.layer?.animation(forKey:"dropdown.reveal") else{fatalError("Normal motion reveal not installed immediately")}
  verify(abs(animation.duration-0.14)<0.001,"Actual presentation animation is 140ms")
  sendKey(53,body:animated)
  verify(menuBody()==nil && animated.layer?.animation(forKey:"dropdown.reveal")==nil,"Immediate keyboard dismissal cancels presentation animation")
  ModernDropdown.setAnimationAccessibilityOverride(reduceMotion:true,reduceTransparency:false)
  more.performClick(nil)
  guard let reduced=menuBody(),let reducedWindow=reduced.window else{fatalError("Reduced-motion dropdown not immediately visible")}
  verify(reduced.layer?.animation(forKey:"dropdown.reveal")==nil,"Reduce Motion skips presentation animation")
  let dropdownAnchorPoint=more.convert(CGPoint(x:more.bounds.midX,y:more.bounds.midY),to:nil)
  let toggle=NSEvent.mouseEvent(with:.leftMouseDown,location:dropdownAnchorPoint,modifierFlags:[],timestamp:0,
    windowNumber:app.window.windowNumber,context:nil,eventNumber:1,clickCount:1,pressure:1)!
  NSApp.sendEvent(toggle);spin()
  verify(menuBody()==nil && !reducedWindow.isVisible,"Clicking the actual title again dismisses synchronously without reopening")
  ModernDropdown.setAnimationAccessibilityOverride(reduceMotion:false,reduceTransparency:true)
  more.performClick(nil)
  guard let lowTransparency=menuBody() else{fatalError("Reduce Transparency dropdown not immediately visible")}
  verify(lowTransparency.layer?.animation(forKey:"dropdown.reveal")==nil,"Reduce Transparency also avoids temporary translucency")
  // The synthetic second window represents a genuine outside target and
  // does not change note content or invoke a real user app.
  let outside=NSWindow(contentRect:NSRect(x:40,y:40,width:220,height:160),styleMask:[.titled],backing:.buffered,defer:false)
  outside.isReleasedWhenClosed=false
  outside.orderFront(nil)
  let event=NSEvent.mouseEvent(with:.leftMouseDown,location:CGPoint(x:20,y:20),modifierFlags:[],timestamp:0,
    windowNumber:outside.windowNumber,context:nil,eventNumber:2,clickCount:1,pressure:1)!
  NSApp.sendEvent(event);spin()
  verify(menuBody()==nil,"Native click outside actual note dropdown dismisses")
  outside.orderOut(nil)
  app.window.makeKeyAndOrderFront(nil)
  ModernDropdown.setAnimationAccessibilityOverride(reduceMotion:nil,reduceTransparency:nil)
  let read = find("noteReadingToggle") as! NSButton
  read.performClick(nil);spin(0.5)
  try capture(ws.main.header,"\(prefix)-\(theme)-reading-header.png")
  read.performClick(nil);spin()
  let editorTextBeforeSettings=app.editor.string
  let selectedBeforeSettings=app.editor.selectedRange()
  app.showSettings(); spin()
  let settings = app.settingsController!, settingsWindow = settings.presentingWindow!, settingsTabs = settings.workspaceTabs!
  let settingsRoot=settings.workspaceSettingsView
  verify(ws.isSettingsVisible && settingsWindow===app.window && settingsRoot.window===app.window &&
    settings.window?.isVisible != true && find("noteDocumentTitle")==nil,"Settings occupies the main workspace without a second normal settings window or visible editor")
  verify(settingsTabs.tabViewItems.count==9 && Set(settingsTabs.tabViewItems.map(\.label))==Set(["Общие","Внешний вид","Редактор и чтение","Библиотека и хранение","Планирование","Виджеты","Сочетания клавиш","Экспорт","Учётная запись"]),
         "Exactly nine meaningful navigation sections remain; workspace commands moved to View")
  func settingsAction(_ id:String)->NSButton {
    guard let button=descend(settingsRoot).first(where:{($0.identifier?.rawValue==id || $0.accessibilityIdentifier()==id) && !$0.isHiddenOrHasHiddenAncestor}) as? NSButton,
      button.isEnabled else{fatalError("Missing reachable settings action "+id)}
    return button
  }
  settingsAction("settings.section.Интеграции").performClick(nil); spin()
  verify(settingsTabs.selectedTabViewItem?.label=="Виджеты","Actual left navigation selects the widgets settings")
  try capture(settingsRoot,"\(prefix)-\(theme)-settings-widgets.png")
  settingsAction("settings.section.Оформление").performClick(nil);spin()
  try capture(settingsRoot,"\(prefix)-\(theme)-settings-appearance.png")
  let actualPanelMenu=ws.viewMenu.items.first{$0.title=="Панели"}!.submenu!
  ws.menuNeedsUpdate(actualPanelMenu)
  let panelCommands=actualPanelMenu.items
  verify((ws.panelChoices+[("lock","Закрепить расположение панелей")]).allSatisfy{ id,title in
    panelCommands.contains{($0.representedObject as? String)==id && $0.title==(id=="editor" && ws.standardLayout ? "Фокус на заметке" : title) && $0.target===ws && $0.action==#selector(FloatingWorkspace.togglePanel(_:))}
  },"Every former panel switch has a real accessible View → Panels menu action")
  let layoutCommand=ws.viewMenu.items.first{$0.title=="Расположение панелей…"}!
  verify(NSApp.sendAction(layoutCommand.action!,to:layoutCommand.target,from:layoutCommand),"Real View layout-manager route remains accessible");spin()
  let manager=NSApp.windows.first{$0.identifier?.rawValue=="workspaceLayoutManager" && $0.isVisible}!
  func managerControl(_ id:String)->NSView?{descend(manager.contentView!).first{($0.identifier?.rawValue==id || $0.accessibilityIdentifier()==id) && !$0.isHiddenOrHasHiddenAncestor}}
  verify(managerControl("workspace.layouts.empty") != nil && managerControl("workspace.layouts.save") is NSButton &&
    managerControl("workspace.layouts.reset") is NSButton && managerControl("workspace.layouts.rowActions.0")==nil,
    "Empty native manager has only meaningful save/reset controls, no disabled CRUD row")
  try capture(manager.contentView!,"\(prefix)-\(theme)-settings-workspace.png")
  manager.performClose(nil);spin()
  ws.saveLayout(named:"QA Control Audit Fixture") // seed a synthetic row, actual CRUD route proven in SettingsRedesign
  verify(NSApp.sendAction(layoutCommand.action!,to:layoutCommand.target,from:layoutCommand),"Manager reopens with a stored layout");spin()
  let rowAction=managerControl("workspace.layouts.rowActions.0") as! NSButton
  rowAction.performClick(nil);spin()
  let layoutMenu=menuBody()!
  verify(Set(dropdownRows(layoutMenu).compactMap{$0.accessibilityLabel()})==Set(["Применить","Переименовать…","Удалить…"]),
    "Named layout context exposes real Apply/Rename/Delete instead of permanently visible disabled controls")
  sendKey(53,body:layoutMenu)
  manager.performClose(nil);spin()
  verify(ws.deleteLayout(named:"QA Control Audit Fixture"),"Remove synthetic named layout after context route audit")
  settingsWindow.makeKeyAndOrderFront(nil);spin()
  settingsAction("settings.section.Общие").performClick(nil);spin()
  try capture(settingsRoot,"\(prefix)-\(theme)-settings-general.png")
  let popup = descend(settingsRoot).compactMap { $0 as? ModernPopUpButton }.first {
    !$0.isHiddenOrHasHiddenAncestor && $0.itemArray.contains { $0.title.localizedCaseInsensitiveContains("Главн") }
  }!
  verify(popup.numberOfItems >= 2 && popup.intrinsicContentSize.height >= 28, "Settings select retains all choices and compact geometry")
  let oldSelection = popup.indexOfSelectedItem
  verify(!ModernDropdown.isPresenting(anchoredAt: popup),"Closed popup has no presented menu")
  popup.performClick(nil);spin()
  let body = menuBody()!
  verify(body.window?.parent === settingsWindow && dropdownRows(body).count == popup.numberOfItems,
         "Real settings popup is anchored to its own window with all options")
  verify(ModernDropdown.isPresenting(anchoredAt: popup),"Open popup exposes correct anchor state")
  try capture(popup, "\(prefix)-\(theme)-settings-anchor-open.png")
  try capture(body, "\(prefix)-\(theme)-settings-popup.png")
  sendKey(53,body:body)
  verify(menuBody() == nil && popup.indexOfSelectedItem == oldSelection && !ModernDropdown.isPresenting(anchoredAt: popup),"Escape does not change settings and resets anchor state")
  try capture(popup, "\(prefix)-\(theme)-settings-anchor-closed.png")
  popup.performClick(nil);spin(); let choosing=menuBody()!;sendKey(125,body:choosing);sendKey(36,body:choosing)
  verify(popup.indexOfSelectedItem != oldSelection && menuBody() == nil,"Keyboard chooses actual startup option")
  popup.selectItem(at:oldSelection);if let action=popup.action {_ = NSApp.sendAction(action,to:popup.target,from:popup)}
  settingsAction("settings.returnToApp").performClick(nil);spin()
  verify(!ws.isSettingsVisible && app.currentURL==first && app.editor.string==editorTextBeforeSettings &&
    app.editor.selectedRange()==selectedBeforeSettings && find("noteDocumentTitle") != nil,
    "Actual embedded Settings Back restores the same document, editor bytes, selection and toolbar")
  app.showNoteAttachments(); spin()
  let material = NSApp.windows.first {$0.isVisible && $0.windowController is NativeAttachmentsController}!
  try capture(material.contentView!,"\(prefix)-\(theme)-materials.png")
  let tab = descend(material.contentView!).compactMap{$0 as? ModernSegmentedControl}.first!
  verify(tab.presentation == .tabs && tab.selectedSegment == 0,"Actual materials uses the content-tab family")
  let ax = tab.accessibilityChildren()!.compactMap { $0 as? NSAccessibilityElement }
  verify(ax.count == 2 && ax.map{$0.accessibilityLabel() ?? ""} == ["Материалы","Где используется"],"Both tabs have real AX labels")
  verify(ax.allSatisfy{$0.accessibilityRole() == .radioButton} && ax[0].isAccessibilitySelected() && !ax[1].isAccessibilitySelected(),"AX radio semantics and selected state")
  let frames=ax.map{$0.accessibilityFrame()}
  verify(!frames[0].intersects(frames[1]) && frames.allSatisfy{!$0.isEmpty},"AX frames are the two distinct actual tab hit regions")
  let content = material.contentView!
  let feedback = descend(content).compactMap{$0 as? NSTextField}.first{$0.identifier?.rawValue=="attachments.feedback"}!
  let add = descend(content).compactMap{$0 as? ModernButton}.first{$0.identifier?.rawValue=="attachments.add"}!
  let open = descend(content).compactMap{$0 as? ModernButton}.first{$0.identifier?.rawValue=="attachments.open"}!
  let remove = descend(content).compactMap{$0 as? ModernButton}.first{$0.identifier?.rawValue=="attachments.remove"}!
  verify(add.isEnabled && !open.isEnabled && !remove.isEnabled,"Empty materials keeps only attach enabled")
  ModernSegmentedControl.reduceMotionOverride=false;ModernSegmentedControl.reduceTransparencyOverride=false
  verify(ax[1].accessibilityPerformPress() && tab.selectedSegment==1 && feedback.stringValue.contains("нигде"),"Actual accessibility press shows usages with correct content immediately")
  verify(ax[1].isAccessibilitySelected() && !add.isEnabled,"AX state tracks actual disabled action")
  let indicator=tab.layer?.sublayers?.first{$0.animation(forKey:"modern.tabs.position") != nil}
  verify(indicator != nil,"One actual indicator animation starts on selected tab; content is not delayed")
  spin(0.25)
  try capture(material.contentView!,"\(prefix)-\(theme)-material-usages.png")
  func tabKey(_ keyCode:UInt16) { let chars=keyCode == 123 ? "\u{F702}" : keyCode == 124 ? "\u{F703}" : " "; tab.keyDown(with:NSEvent.keyEvent(with:.keyDown, location:.zero,modifierFlags:[],timestamp:0,windowNumber:material.windowNumber,context:nil,characters:chars,charactersIgnoringModifiers:chars,isARepeat:false,keyCode:keyCode)! ) }
  ModernSegmentedControl.reduceMotionOverride=true
  tabKey(123)
  verify(tab.selectedSegment == 0 && add.isEnabled && tab.layer?.sublayers?.allSatisfy{$0.animation(forKey:"modern.tabs.position")==nil} == true,"Left arrow switches content with Reduce Motion, no movement")
  tabKey(124);verify(tab.selectedSegment == 1 && !add.isEnabled,"Right arrow switches actual usages")
  tabKey(49);verify(tab.selectedSegment == 1,"Space retains current radio choice")
  // Synthetic native mouse events hit the center exposed by VoiceOver.
  let point = material.convertFromScreen(NSRect(x:frames[0].midX,y:frames[0].midY,width:0,height:0)).origin
  func clickEvent(_ type:NSEvent.EventType)->NSEvent { NSEvent.mouseEvent(with:type,location:point,modifierFlags:[],timestamp:0,windowNumber:material.windowNumber,context:nil,eventNumber:1,clickCount:1,pressure:type == .leftMouseDown ? 1:0)! }
  tab.mouseDown(with:clickEvent(.leftMouseDown));tab.mouseUp(with:clickEvent(.leftMouseUp))
  verify(tab.selectedSegment == 0 && add.isEnabled,"Actual mouse down/up hits the rendered/AX segment consistently")
  tab.setEnabled(false,forSegment:1)
  verify(!ax[1].accessibilityPerformPress(),"Disabled AX segment cannot be activated")
  tabKey(124);verify(tab.selectedSegment == 0,"Keyboard skips disabled segment")
  tab.setEnabled(true,forSegment:1)
  let normalWidth=tab.intrinsicContentSize.width, normalHeight=tab.intrinsicContentSize.height
  tab.font = .systemFont(ofSize: 18,weight:.medium);tab.invalidateIntrinsicContentSize();content.layoutSubtreeIfNeeded();spin()
  verify(tab.intrinsicContentSize.width > normalWidth && tab.intrinsicContentSize.height > normalHeight,"Larger type grows tab geometry")
  try capture(content,"\(prefix)-\(theme)-materials-large-type.png")
  tab.font = .systemFont(ofSize: 13,weight:.medium);tab.invalidateIntrinsicContentSize();content.layoutSubtreeIfNeeded()
  ModernSegmentedControl.reduceMotionOverride=nil;ModernSegmentedControl.reduceTransparencyOverride=nil
  material.orderOut(nil)
}
// The old hybrid source is an ordinary note. Its context menu cannot
// expose a text/sketch toggle or a global document-creation command.
func noteDocuments() -> Set<String> {
  let iterator = FileManager.default.enumerator(at: fixture, includingPropertiesForKeys: [.isRegularFileKey],
    options: [.skipsHiddenFiles])!
  return Set(iterator.compactMap { ($0 as? URL) }.filter { ["md", "markdown", "txt"].contains($0.pathExtension.lowercased()) }.map(\.path))
}
// Opening secondary actions must not reintroduce a hybrid mode or global board creation.
func noBoardCommands(_ body:NSView) {
  func validate(_ panel:NSView) {
    verify(!dropdownRows(panel).contains{ let title=$0.accessibilityLabel() ?? ""
      return title.localizedCaseInsensitiveContains("доску") || title=="Открыть набросок"
    },"Neither level exposes a text/sketch mode or creates a separate board")
  }
  validate(body)
  guard let more=dropdownRows(body).first(where:{$0.accessibilityLabel()=="Другие действия"}) else { fatalError("Secondary note actions missing") }
  more.performClick(nil);spin()
  guard let secondary=menuBody() else { fatalError("Secondary menu failed to open") }
  validate(secondary)
  verify(dropdownRows(secondary).contains{$0.accessibilityLabel()=="На полотно дат…"},"The previous date-board action remains reachable")
  guard let back=dropdownRows(secondary).first(where:{$0.accessibilityLabel()=="Назад"}) else { fatalError("Cannot return to the title commands") }
  back.performClick(nil);spin()
}
app.openNote(canvasNote);spin()
let existing = noteDocuments()
let hybridMore=find("noteDocumentTitle") as! ModernButton
hybridMore.performClick(nil);spin()
guard let legacyMenu=menuBody() else{fatalError("Missing actual note menu")}
verify(dropdownRows(legacyMenu).contains(where:{$0.accessibilityLabel()=="Вид текста"}) &&
  !dropdownRows(legacyMenu).contains(where:{($0.accessibilityLabel() ?? "").localizedCaseInsensitiveContains("доску") || $0.accessibilityLabel()=="Открыть набросок"}) && ws.canvasBoard==nil,
  "Legacy source is text-only; no dual-mode or global creation action")
noBoardCommands(legacyMenu)
sendKey(53,body:legacyMenu)
verify(noteDocuments()==existing,"Opening and closing the context menu never creates a board")
app.openNote(first);spin()
let original=try String(contentsOf:first,encoding:.utf8)
let beforeCreation = noteDocuments()
let newMore=find("noteDocumentTitle") as! ModernButton
newMore.performClick(nil);spin()
guard let newMenu=menuBody() else{fatalError("Missing actual note menu")}
verify(!dropdownRows(newMenu).contains(where:{($0.accessibilityLabel() ?? "").localizedCaseInsensitiveContains("доску")}),
  "New board creation does not belong to a note's context menu")
noBoardCommands(newMenu)
try capture(newMenu,"\(prefix)-note-actions-no-board-creation.png")
sendKey(53,body:newMenu)
verify(noteDocuments()==beforeCreation,"Showing the note menu creates no documents")
guard let insertion=NSApp.mainMenu?.item(withTitle:"Вставка")?.submenu,
  let create=insertion.items.first(where:{$0.action == #selector(NotesApp.showNoteBoardFromMenu)})
else { fatalError("Missing real global separate-board action") }
insertion.delegate?.menuNeedsUpdate?(insertion) // Same callback as system menu presentation.
insertion.update()
verify(create.title=="Создать отдельную доску…" && create.isEnabled &&
  NSApp.sendAction(create.action!,to:create.target,from:create),"Explicit global action creates a separate board")
spin()
verify(app.currentDocumentKind == .board && app.currentURL != first && ws.canvasBoard?.allowsReturnToNote==false,
  "Actual global command creates an independent pure board, not a hybrid")
let preserved=try String(contentsOf:first,encoding:.utf8)
verify(preserved==original,"Global board creation leaves the source note bytes unchanged")
verify(noteDocuments().subtracting(beforeCreation).count==1 &&
  beforeCreation.isSubset(of: noteDocuments()),"Exactly one independent document is added, none removed")
let afterCreation=noteDocuments()
insertion.delegate?.menuNeedsUpdate?(insertion)
insertion.update()
print("Global board action after creation: \(create.title), kind=\(app.currentDocumentKind)")
verify(create.title=="Открыть доску" &&
  NSApp.sendAction(create.action!,to:create.target,from:create),"Existing board remains available through the global command")
spin()
verify(noteDocuments()==afterCreation,"Opening an existing board does not create duplicates")
try capture(ws.host,"\(prefix)-board-created-from-global-action.png")
app.window.orderOut(nil)
print("PASS ControlsAudit: \(auditChecks) checks, real before/after geometry, AX radio buttons, keyboard, disabled, Reduce Motion, settings popup")
