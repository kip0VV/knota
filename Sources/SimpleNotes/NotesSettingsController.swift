import Cocoa
import UniformTypeIdentifiers

final class CanvasSideButtonRecorder: NSView {
  private let caption = NSTextField(labelWithString: "")
  var onCapture: ((String) -> Void)?
  private(set) var mouseBinding: String? {
    didSet { updateCaption() }
  }

  init(binding: String?) {
    mouseBinding = binding
    super.init(frame: .zero)
    wantsLayer = true
    layer?.cornerRadius = 6
    layer?.backgroundColor = NSColor.controlBackgroundColor.cgColor
    caption.alignment = .center
    caption.translatesAutoresizingMaskIntoConstraints = false
    addSubview(caption)
    NSLayoutConstraint.activate([
      caption.centerYAnchor.constraint(equalTo: centerYAnchor),
      caption.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 5),
      caption.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -5),
    ])
    updateCaption()
  }

  required init?(coder: NSCoder) { nil }
  override var acceptsFirstResponder: Bool { true }
  override func hitTest(_ point: NSPoint) -> NSView? {
    super.hitTest(point) == nil ? nil : self
  }

  override func otherMouseDown(with event: NSEvent) {
    guard let binding = FreeCanvasShortcut.mouseBinding(for: event) else {
      super.otherMouseDown(with: event)
      return
    }
    window?.makeFirstResponder(self)
    mouseBinding = binding
    onCapture?(binding)
  }

  private func updateCaption() {
    caption.stringValue = mouseBinding.map(FreeCanvasShortcut.bindingLabel)
      ?? "Кнопка мыши"
  }
}

final class NotesSettingsController: NSWindowController, NSWindowDelegate, NSTabViewDelegate {
  /// One settings hierarchy, hosted by the application's main workspace.
  /// A window is allocated only for callers with no usable main host.
  let workspaceSettingsView = NSView(frame: NSRect(x:0,y:0,width:900,height:650))
  var onReturn: (() -> Void)?
  var presentingWindow: NSWindow? { workspaceSettingsView.window ?? window }
  let navigation = SettingsNavigationView(frame: .zero)
  private var visitedSettingsSections: Set<String> = []
  @objc private func returnToApp() { close() }
  override func close() {
    if let onReturn { onReturn() }
    else { super.close() }
  }
  override func showWindow(_ sender: Any?) {
    if onReturn != nil {
      presentingWindow?.makeKeyAndOrderFront(nil)
      return
    }
    // The usual route is NotesApp's in-window host. This fallback is for
    // an absent main workspace, never a competing second settings window.
    if window == nil {
      let size=NSSize(width:900,height:650)
      let fallback=NSWindow(contentRect:NSRect(origin:.zero,size:size),
        styleMask:[.titled,.closable,.resizable],backing:.buffered,defer:false)
      fallback.minSize=NSSize(width:640,height:430)
      fallback.title="Настройки knota";fallback.isReleasedWhenClosed=false
      fallback.delegate=self;fallback.backgroundColor=ModernPalette.surface
      window=fallback
      fallback.center()
    }
    if let fallback=window,workspaceSettingsView.window !== fallback {
      workspaceSettingsView.removeFromSuperview()
      workspaceSettingsView.frame=fallback.contentLayoutRect
      workspaceSettingsView.autoresizingMask=[.width,.height]
      fallback.contentView=workspaceSettingsView
    }
    super.showWindow(sender)
    focusWorkspaceSettings()
  }
  func tabView(_ tabView: NSTabView, didSelect tabViewItem: NSTabViewItem?) {
    guard let item = tabViewItem, let id = item.identifier as? String else { return }
    navigation.selectSection(id)
    if workspaceSettingsView.window != nil, visitedSettingsSections.insert(id).inserted,
      let page = item.view as? SettingsPageScrollView {
      page.scrollToTop()
    }
  }
  unowned let app: NotesApp
  let widgetEnabled = NSSwitch()
  private let refreshWidgets = ModernButton(title: "Обновить виджеты", target: nil, action: nil)
  private let widgetStatus = NSTextField(wrappingLabelWithString: "")
  let calendarIntegration = NSSwitch()
  let calendarStatus = NSTextField(wrappingLabelWithString: "")
  private let calendarPermissionsButton = ModernButton(title: "Разрешения macOS…", target: nil, action: nil)
  private let startupScreen = ModernPopUpButton(frame: .zero, pullsDown: false)
  var calendarAccessRequest: UUID?
  var calendarAccessError = ""
  var workspaceTabs: NSTabView?
  let theme = ModernPopUpButton(frame: .zero, pullsDown: false)
  private let accentChoice = ModernPopUpButton(frame: .zero, pullsDown: false)
  private let accentWell = NSColorWell()
  private let accentError = NSTextField(wrappingLabelWithString: "")
  private lazy var profileData = SettingsProfileData(app: app)
  private let contrastValue = NSTextField(labelWithString: "")
  private let accentAvailability = NSTextField(wrappingLabelWithString: "")
  private let notificationStatus = NSTextField(wrappingLabelWithString: "")
  private let widgetPrivacyLabel = NSTextField(wrappingLabelWithString: "")
  private let profileName = NSTextField(labelWithString: "")
  private let profilePicture = NSImageView()
  private let profileBio = NSTextField(wrappingLabelWithString: "")
  private let profileStatus = NSTextField(labelWithString: "")
  private let profileEdit = ModernButton(title: "Изменить профиль…", target: nil, action: nil)
  private let profilePageLink = ModernButton(title: "Открыть профиль", target: nil, action: nil)
  private let profileLockButton = ModernButton(title: "Заблокировать", target: nil, action: nil)
  private let profileProtection = NSSwitch()
  private let profileAutoLockChoice = ModernPopUpButton(frame: .zero, pullsDown: false)
  private let profilePrivacy = NSTextField(wrappingLabelWithString: "")
  private let profileAutoLock = NSTextField(wrappingLabelWithString: "")
  private let profileAccessError = NSTextField(wrappingLabelWithString: "")
  private let profileWidgetPrivacy = NSTextField(wrappingLabelWithString: "")
  // New private UI members. Existing keys, actions, and persisted values remain unchanged.
  private let editorFontValue = NSTextField(wrappingLabelWithString: "")
  private let editorTextSample = NSTextField(wrappingLabelWithString: "Так выглядит текст заметки. Пример текста для чтения и редактирования.")
  private let editorWidthChoice = ModernPopUpButton(frame: .zero, pullsDown: false)
  private let editorZoomChoice = ModernPopUpButton(frame: .zero, pullsDown: false)

  // Call at the end of settings refresh(), and optionally in app.applyEditorStyle()
  // so the native Font Manager's changes also update the visible sample immediately.
  func refreshEditorPresentation() {
    let style = app.editorStyle
    let baseFont = style.flatMap { NSFont(name: $0.fontName, size: $0.fontSize) } ?? .systemFont(ofSize: 16)
    let points = style?.fontSize ?? 16
    let fontTitle = style == nil ? "Системный" : baseFont.displayName ?? baseFont.fontName
    editorFontValue.stringValue = fontTitle + " · " + points.formatted(.number.precision(.fractionLength(0...1))) + " пт"
    editorFontValue.toolTip = editorFontValue.stringValue
    // A real native text sample with the same effective NSFont/colors as TextKit,
    // not a simulated markup screenshot or an editable/authoring control.
    editorTextSample.font = app.editor.font ?? .systemFont(ofSize: 16 * app.noteZoom)
    editorTextSample.backgroundColor = app.editor.backgroundColor
    editorTextSample.textColor = app.editor.textColor ?? .labelColor
    editorWidthChoice.selectItem(at: app.readableNoteWidth ? 0 : 1)
    // Keep an existing non-standard value selectable without rounding or
    // automatically writing defaults on opening this page.
    let zoom = app.noteZoom
    var steps = (50...200).filter { $0.isMultiple(of: 10) }.map { Double($0) / 100 }
    if !steps.contains(where: { abs($0 - zoom) < 0.00001 }) { steps.append(zoom); steps.sort() }
    let currentIndex = steps.firstIndex { abs($0 - zoom) < 0.00001 } ?? 5
    editorZoomChoice.removeAllItems()
    for step in steps {
      let caption = (step * 100).formatted(.number.precision(.fractionLength(0...1))) + "%"
      editorZoomChoice.addItem(withTitle: caption)
      editorZoomChoice.lastItem?.representedObject = step
    }
    editorZoomChoice.selectItem(at: currentIndex)
  }

  @objc private func changeReadingWidth() {
    app.setReadableNoteWidth(editorWidthChoice.indexOfSelectedItem == 0)
    refreshEditorPresentation()
  }

  @objc private func changeReadingZoom() {
    guard let zoom = editorZoomChoice.selectedItem?.representedObject as? Double, zoom.isFinite else { return }
    app.setNoteZoom(zoom)
    refreshEditorPresentation()
  }

  private var observingColorPanel=false
  @objc private func colorPanelClosed(_ notification: Notification) {
    // NSColorPanel has no OK/Cancel. If no new color was sent, restore the actual stored choice.
    refreshAccent()
  }
  private func openSettingsSection(_ id: String) {
    _ = navigation.consumeSearchEscape()
    workspaceTabs?.selectTabViewItem(withIdentifier: id)
    workspaceSettingsView.layoutSubtreeIfNeeded()
    (workspaceTabs?.selectedTabViewItem?.view as? SettingsPageScrollView)?.scrollToTop()
    presentingWindow?.makeFirstResponder(nil)
  }
  func showAccountSettings() { openSettingsSection("Профиль") }
  func showAppearance() {
    openSettingsSection("Оформление")
  }
  func showWorkspaceSettings() {
    openSettingsSection("Рабочее пространство")
  }
  func focusWorkspaceSettings() {
    if let tabs = workspaceTabs { tabView(tabs, didSelect: tabs.selectedTabViewItem) }
    // Opening Settings is not a keyboard selection of the first row. Keep
    // genuine focus visible, but do not paint a large accidental focus ring.
    if let view = presentingWindow?.firstResponder as? NSView,
      view.isDescendant(of: workspaceSettingsView) { return }
    presentingWindow?.makeFirstResponder(nil)
  }
  func focusSettingsSearch() { navigation.focusSearch() }
  @discardableResult func consumeSettingsSearchEscape() -> Bool { navigation.consumeSearchEscape() }
  func refreshNavigationProfile() {
    let profile = app.localProfileFooter
    navigation.setProfile(name: profile?.name, avatar: profile?.avatar, canCreate: app.canCreateLocalProfile)
    navigation.refreshStyle()
  }
  private func refreshAccent() {
    let value = ModernPalette.profileAccentChoice
    let option = value.hasPrefix("#") ? "custom" : value
    accentChoice.selectItem(at: ModernPalette.accentOptions.firstIndex { $0.0 == option } ?? 0)
    accentWell.isHidden = option != "custom"
    if option == "custom", let c=EditorStyle.color(value) { accentWell.color=c }
    let available = profileData.canEditProfile && app.localProfile != nil
    accentChoice.isEnabled = available; accentWell.isEnabled = available
    accentAvailability.stringValue = available ? "" : "Создай локальный профиль, чтобы сохранять свой акцент."
    accentAvailability.isHidden = available
  }
  @objc private func changeAccent(_ sender: NSControl) {
    guard ModernPalette.accentOptions.indices.contains(accentChoice.indexOfSelectedItem) else { return }
    var value = ModernPalette.accentOptions[accentChoice.indexOfSelectedItem].0
    if value == "custom" {
      if sender === accentChoice {
        // Start from the current color; merely cancelling the native panel does
        // not arbitrarily pick a new hue.
        accentWell.color = ModernPalette.accent
        accentWell.isHidden = false
        if !observingColorPanel {
          observingColorPanel=true
          NotificationCenter.default.addObserver(self,selector:#selector(colorPanelClosed(_:)),name:NSWindow.willCloseNotification,object:NSColorPanel.shared)
        }
        accentWell.activate(true)
        return
      }
      guard let hex=ModernPalette.rgbHex(accentWell.color) else {
        accentError.stringValue="Для акцента нужен сплошной цвет."; accentError.isHidden=false
        refreshAccent(); return
      }
      value=hex
    } else { accentWell.deactivate() }
    do {
      try app.setProfileAccent(value)
      accentError.stringValue=""; accentError.isHidden=true
    } catch {
      accentError.stringValue="Цвет не сохранён: " + error.localizedDescription
      accentError.isHidden=false
    }
    refreshAccent()
  }
  private var previews: [NSButton] = []
  @objc private func pickTheme(_ sender: NSButton) {
    theme.selectItem(at: sender.tag)
    changeTheme()
    refresh()
  }
  private func themePreview(_ index: Int) -> NSButton {
    let button = NSButton(title: ["Система", "Светлая", "Тёмная"][index], target: self, action: #selector(pickTheme(_:)))
    button.tag = index
    button.setButtonType(.pushOnPushOff)
    button.setAccessibilityLabel("Тема: " + button.title)
    button.setAccessibilityIdentifier("settings.appearance.\(index)")
    button.isBordered = false
    button.imagePosition = .imageAbove
    button.font = .systemFont(ofSize: 11, weight: .medium)
    button.wantsLayer = true
    button.layer?.cornerRadius = 10
    button.layer?.borderWidth = 1.5
    button.image = NSImage(size: NSSize(width: 92, height: 52), flipped: true) { rect in
      let accent = ModernPalette.color("#9985D1")
      func miniature(dark: Bool) {
        (dark ? ModernPalette.color("#17161D") : NSColor.white).setFill()
        NSBezierPath(roundedRect: rect.insetBy(dx: 2, dy: 3), xRadius: 5, yRadius: 5).fill()
        accent.withAlphaComponent(dark ? 0.26 : 0.20).setFill()
        NSBezierPath(roundedRect: NSRect(x: 6, y: 7, width: 22, height: 38), xRadius: 3, yRadius: 3).fill()
        for (line, length) in [39, 49, 30].enumerated() {
          accent.withAlphaComponent(line == 0 ? 1 : 0.55).setFill()
          NSRect(x: 34, y: 12 + line * 7, width: length, height: 3).fill()
        }
      }
      if index == 0 {
        // The system choice visibly represents both appearances, not a
        // duplicate of whichever appearance is currently active.
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: NSRect(x: rect.minX, y: rect.minY, width: rect.width / 2, height: rect.height)).addClip()
        miniature(dark: false)
        NSGraphicsContext.restoreGraphicsState()
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: NSRect(x: rect.midX, y: rect.minY, width: rect.width / 2, height: rect.height)).addClip()
        miniature(dark: true)
        NSGraphicsContext.restoreGraphicsState()
      } else { miniature(dark: index == 2) }
      return true
    }
    button.widthAnchor.constraint(equalToConstant: 104).isActive = true
    button.heightAnchor.constraint(equalToConstant: 82).isActive = true
    return button
  }
  let pdfNotes = ModernPopUpButton(frame: .zero, pullsDown: false)
  let pdfExport = ModernButton(title: "Экспортировать PDF…", target: nil, action: nil)
  let pdfStatus = NSTextField(wrappingLabelWithString: "")
  private let pdfProgress = NSProgressIndicator()
  private var pdfOutcome: (library: URL, note: URL?, message: String, isError: Bool)?
  let pdfExporter = NotePDFExporter()
  var pdfSelection = PDFNoteSelection(notes: [], preferred: nil)
  var exportingPDF = false
  private var switches: [NSSwitch] = []
  private var preferences: [NSButton] { [dates, notifications, favoriteNotesFirst] }
  private func preferenceSwitch(_ option: NSButton) -> NSSwitch {
    let toggle = NSSwitch()
    toggle.tag = preferences.firstIndex(of: option)!
    toggle.setAccessibilityLabel(option.title)
    let ids = ["noteDate", "notifications", "favoriteFirst"]
    toggle.setAccessibilityIdentifier("settings.preference." + ids[toggle.tag])
    toggle.focusRingType = .default
    toggle.controlSize = .small
    toggle.target = self
    toggle.action = #selector(changePreference(_:))
    switches.append(toggle)
    return toggle
  }
  @objc private func changePreference(_ sender: NSSwitch) {
    let option = preferences[sender.tag]
    option.state = sender.state
    toggle(option)
  }
  let dates = NSButton(checkboxWithTitle: "Показывать дату заметки", target: nil, action: nil)
  let notifications = NSButton(
    checkboxWithTitle: "Уведомления о заметках", target: nil, action: nil)
  let favoriteNotesFirst = NSButton(checkboxWithTitle: "Показывать избранные заметки сверху", target: nil, action: nil)
  let shortcut = NSTextField(labelWithString: "")
  var actionLabels: [String: NSTextField] = [:]
  private var canvasShortcutLabels: [FreeCanvasShortcut: NSTextField] = [:]
  private let canvasShortcutMode = ModernPopUpButton(frame: .zero, pullsDown: false)
  private let canvasShortcutStatus = NSTextField(wrappingLabelWithString: "")
  private let canvasBackground = ModernPopUpButton(frame: .zero, pullsDown: false)
  private let canvasBackgroundColor = NSColorWell()
  private let canvasGrid = ModernPopUpButton(frame: .zero, pullsDown: false)
  private let canvasBackgroundValues = ["theme", "light", "dark", "custom"]
  private let canvasGridOptions = [
    (value: "none", title: "Без узора"),
    (value: "sparse", title: "Точки: редко"),
    (value: "regular", title: "Точки: обычно"),
    (value: "dense", title: "Точки: часто"),
    (value: "squareSparse", title: "Клетка: крупная"),
    (value: "squareRegular", title: "Клетка: обычная"),
    (value: "squareDense", title: "Клетка: мелкая")
  ]
  let folder = NSTextField(wrappingLabelWithString: "")

  init(app: NotesApp) {
    self.app = app
    super.init(window: nil)
    let tabs = NSTabView()
    workspaceTabs = tabs
    tabs.translatesAutoresizingMaskIntoConstraints = false
    // Settings pages scroll their contents; their preferred document height
    // must not push the fixed header or collapse the available viewport.
    tabs.setContentCompressionResistancePriority(.defaultLow,for:.vertical)
    tabs.setContentHuggingPriority(.defaultLow,for:.vertical)
    let contentView=workspaceSettingsView
    contentView.identifier=NSUserInterfaceItemIdentifier("workspaceSettingsRoot")
    contentView.wantsLayer=true
    contentView.layer?.backgroundColor=ModernPalette.surface.cgColor
    tabs.tabViewType = .noTabsNoBorder
    tabs.delegate = self
    navigation.onReturn = { [weak self] in self?.close() }
    navigation.onSection = { [weak self] id in self?.workspaceTabs?.selectTabViewItem(withIdentifier: id) }
    navigation.onResult = { [weak self] result in
      guard let self, let tabs = self.workspaceTabs else { return false }
      return self.navigation.reveal(result, in: tabs)
    }
    navigation.translatesAutoresizingMaskIntoConstraints = false
    contentView.addSubview(navigation)
    tabs.wantsLayer = true
    tabs.layer?.backgroundColor = ModernPalette.canvas.cgColor
    contentView.addSubview(tabs)
    let divider = NSBox()
    divider.boxType = .separator
    divider.translatesAutoresizingMaskIntoConstraints = false
    contentView.addSubview(divider)
    NSLayoutConstraint.activate([
      navigation.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
      navigation.topAnchor.constraint(equalTo: contentView.topAnchor),
      navigation.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
      navigation.widthAnchor.constraint(equalToConstant: 224),
      divider.leadingAnchor.constraint(equalTo: navigation.trailingAnchor),
      divider.widthAnchor.constraint(equalToConstant: 1),
      divider.topAnchor.constraint(equalTo: contentView.topAnchor),
      divider.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
      tabs.leadingAnchor.constraint(equalTo: divider.trailingAnchor),
      tabs.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
      tabs.topAnchor.constraint(equalTo: contentView.topAnchor),
      tabs.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
    ])
    func tab(_ title: String, identifier: String? = nil, subtitle: String? = nil) -> SettingsPageScrollView {
      let id = identifier ?? title
      let item = NSTabViewItem(identifier: id)
      item.label = title
      let page = SettingsPageScrollView(title: title, subtitle: subtitle)
      page.drawsBackground = true; page.backgroundColor = ModernPalette.canvas
      page.identifier = .init("settings.page." + id)
      page.setAccessibilityIdentifier("settings.page." + id)
      item.view = page
      tabs.addTabViewItem(item)
      return page
    }
    // Keep established programmatic route IDs while giving each real group a page.
    let generalPage = tab("Общие", identifier: "Общие", subtitle: "Начальный экран и поведение приложения.")
    let appearancePage = tab("Внешний вид", identifier: "Оформление", subtitle: "Тема интерфейса и акцент выбранного профиля.")
    let editorPage = tab("Редактор и чтение", identifier: "Редактор", subtitle: "Настрой текст заметок и свободное полотно.")
    let libraryPage = tab("Библиотека и хранение", identifier: "Библиотека", subtitle: "Подключённая папка, избранное и доступ к файлам.")
    let workspacePage = tab("Рабочее пространство", identifier: "Рабочее пространство", subtitle: "Управляй сохранёнными раскладками и расположением панелей.")
    let planning = tab("Планирование", identifier: "Планирование", subtitle: "Напоминания и интеграция с календарём macOS.")
    let widget = tab("Виджеты", identifier: "Интеграции", subtitle: "Что отображают четыре виджета и как обновляются их данные.")
    let keyboard = tab("Сочетания клавиш", identifier: "Горячие клавиши", subtitle: "Назначай клавиши приложения и инструментов доски.")
    let export = tab("Экспорт", identifier: "Экспорт PDF", subtitle: "Создай PDF из заметки.")
    let profile = tab("Учётная запись", identifier: "Профиль", subtitle: "Данные локального профиля и доступ к knota.")

    @discardableResult
    func add(_ group: SettingsFormGroup, _ sectionID: String, _ title: String,
             help: String? = nil, controls: [NSView] = [], id: String? = nil,
             synonyms: [String] = [], stacked: Bool = false) -> SettingsFormRow {
      let row = group.addRow(title, subtitle: help, controls: controls, id: id, stacked: stacked)
      navigation.registerParameter(sectionID: sectionID, title: title, synonyms: synonyms + (help.map { [$0] } ?? []), anchor: row)
      return row
    }
    func button(_ title: String, _ action: Selector) -> NSButton {
      let button = ModernButton(title: title, target: self, action: action)
      button.role = .secondary
      button.setAccessibilityLabel(title)
      return button
    }
    func caption(_ field: NSTextField) {
      field.textColor = .secondaryLabelColor
      field.font = .systemFont(ofSize: 12)
      field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    }
    let launch = generalPage.addGroup("При запуске")
    startupScreen.addItems(withTitles: ["Главная", "Последняя заметка и расположение"])
    startupScreen.target = self; startupScreen.action = #selector(changeStartupScreen)
    startupScreen.setAccessibilityLabel("Начальный экран"); startupScreen.setAccessibilityIdentifier("settings.startupScreen")
    add(launch,"Общие","Начальный экран",help:"Выбери главную или продолжение работы с последней заметкой.",controls:[startupScreen],id:"settings.general.startup",synonyms:["запуск","открывать","главная","последняя заметка"])
    let windowCollection=generalPage.addGroup("Окна")
    add(windowCollection,"Общие","Оформление рабочих окон",help:"Рабочие раскладки и видимость панелей настраиваются отдельно.",controls:[button("Настроить…",#selector(goToWorkspaceSettings))],id:"settings.general.workspace",synonyms:["расположение","окна","раскладки"])

    let visual = appearancePage.addGroup("Визуальный стиль")
    theme.addItems(withTitles: ["Системная", "Светлая", "Тёмная"])
    theme.target = self; theme.action = #selector(changeTheme)
    previews = (0..<theme.numberOfItems).map(themePreview)
    let choices = NSStackView(views: previews); choices.spacing = ModernSpacing.iconGap
    add(visual,"Оформление","Цветовой режим",help:"Следуй теме macOS или выбери светлый либо тёмный интерфейс.",controls:[choices],id:"settings.appearance.mode",synonyms:["тема","темный","тёмная","светлая","система","dark","light"],stacked:true)
    contrastValue.font = .systemFont(ofSize:12); caption(contrastValue)
    add(visual,"Оформление","Повышенный контраст",help:"Учитывается системная настройка доступности macOS.",controls:[contrastValue],id:"settings.appearance.contrast",synonyms:["контрастность","доступность","increase contrast"])
    accentChoice.addItems(withTitles: ModernPalette.accentOptions.map { $0.1 })
    accentChoice.target=self; accentChoice.action = #selector(changeAccent(_:))
    accentChoice.setAccessibilityLabel("Акцентный цвет"); accentChoice.identifier = .init("settings.profileAccent")
    accentWell.target=self; accentWell.action = #selector(changeAccent(_:)); accentWell.isContinuous=false
    accentWell.identifier = .init("settings.profileAccent.custom"); accentWell.setAccessibilityLabel("Свой акцентный цвет")
    add(visual,"Оформление","Акцентный цвет",help:"Цвет выделения и активных элементов. Сохраняется в локальном профиле.",controls:[accentChoice,accentWell],id:"settings.appearance.accent",synonyms:["цвет интерфейса","свой цвет","accent","выделение"])
    caption(accentAvailability); visual.addContent(accentAvailability,separated:false)
    accentError.isHidden=true; accentError.textColor = .systemRed; visual.addContent(accentError,separated:false)

    let files = libraryPage.addGroup("Папка заметок")
    folder.isSelectable = true; folder.font = .systemFont(ofSize:12); folder.textColor = .secondaryLabelColor
    folder.maximumNumberOfLines = 1; folder.lineBreakMode = .byTruncatingMiddle
    add(files,"Библиотека","Подключённая библиотека",help:"Файлы остаются в выбранной папке. Смена подключения не перемещает и не удаляет их.",controls:[folder,button("Копировать путь",#selector(copyLibraryPath))],id:"settings.library.path",synonyms:["путь","папка","хранилище","расположение"],stacked:true)
    add(files,"Библиотека","Сменить библиотеку",help:"Открыть другую папку с заметками; при подключении к профилю создаётся резервная копия.",controls:[button("Выбрать папку…",#selector(changeFolder))],id:"settings.library.choose",synonyms:["сменить папку","перенос","выбрать библиотеку"])
    add(files,"Библиотека","Открыть файлы",controls:[button("В Finder",#selector(openFolder)),button("Папка темы",#selector(openTopic))],id:"settings.library.finder",synonyms:["открыть папку","finder"])
    let list = libraryPage.addGroup("Отображение")
    add(list,"Библиотека","Избранные заметки сверху",help:"Отмеченные звёздочкой записи идут перед обычными при сортировке.",controls:[preferenceSwitch(favoriteNotesFirst)],id:"settings.library.favorites",synonyms:["сортировка","звезда","закрепление"])
    let trashGroup=libraryPage.addGroup("Корзина")
    add(trashGroup,"Библиотека","Удалённые материалы",help:"Открыть доступную корзину. Файлы не удаляются окончательно этим действием.",controls:[button("Открыть…",#selector(openProfileTrash))],id:"settings.library.trash",synonyms:["корзина","удаление","восстановить"])

    let workspaceGroup = workspacePage.addGroup("Управление раскладками")
    if let workspace=app.floatingWorkspace {
      let controls=workspace.makeSettings { [weak self] title, synonyms, anchor in
        self?.navigation.registerParameter(sectionID:"Рабочее пространство", title:title, synonyms:synonyms, anchor:anchor)
      }
      controls.identifier = .init("settings.workspaceSection")
      workspaceGroup.addContent(controls,separated:false)
    }

    let notificationsGroup=planning.addGroup("Напоминания")
    add(notificationsGroup,"Планирование","Уведомления о заметках",help:"Получать уведомления о назначенных напоминаниях, если это разрешено macOS.",controls:[preferenceSwitch(notifications)],id:"settings.planning.notifications",synonyms:["напоминания","звук","уведомления"])
    caption(notificationStatus); notificationsGroup.addContent(notificationStatus,separated:false)
    add(notificationsGroup,"Планирование","Системные уведомления",controls:[button("Настройки macOS…",#selector(openNotificationPermissions))],id:"settings.planning.notificationPermissions",synonyms:["разрешение","системные настройки"])
    add(notificationsGroup,"Планирование","Список напоминаний",controls:[button("Открыть",#selector(openRemindersSource))],id:"settings.planning.reminders",synonyms:["напоминания","задачи"])
    let calendarGroup=planning.addGroup("Календарь")
    calendarIntegration.target = self; calendarIntegration.action = #selector(toggleCalendarIntegration)
    calendarIntegration.setAccessibilityIdentifier("settings.calendar.enabled"); calendarIntegration.setAccessibilityLabel("Интеграция с Календарём")
    calendarIntegration.controlSize = .small
    add(calendarGroup,"Планирование","Интеграция с Календарём",help:"Связывай заметки с событиями macOS; календарь выбирается для каждой заметки.",controls:[calendarIntegration],id:"settings.planning.calendar",synonyms:["календарь","событие","EventKit"])
    caption(calendarStatus); calendarStatus.setAccessibilityIdentifier("settings.calendar.status"); calendarGroup.addContent(calendarStatus,separated:false)
    calendarPermissionsButton.target=self; calendarPermissionsButton.action = #selector(openCalendarPermissions); calendarPermissionsButton.role = .secondary
    add(calendarGroup,"Планирование","Разрешения календаря",controls:[calendarPermissionsButton],id:"settings.planning.calendarPermission",synonyms:["разрешения","доступ macOS"])
    let planSources=planning.addGroup("Задачи и даты")
    add(planSources,"Планирование","План на день",help:"Редактировать дела и их порядок непосредственно в плане.",controls:[button("Открыть план",#selector(openDayPlanSource))],id:"settings.planning.dayPlan",synonyms:["задачи","дела"])
    add(planSources,"Планирование","Полотно дат",help:"Настраивать даты, расположение и оформление карточек на полотне.",controls:[button("Открыть полотно",#selector(openDateBoardSource))],id:"settings.planning.dateBoard",synonyms:["даты","карточки"])

    let widgetAccess=widget.addGroup("Доступ и обновление")
    widgetEnabled.target=self; widgetEnabled.action = #selector(toggleWidget)
    widgetEnabled.controlSize = .small; widgetEnabled.setAccessibilityIdentifier("settings.widgets.enabled"); widgetEnabled.setAccessibilityLabel("Публиковать данные в виджетах macOS")
    add(widgetAccess,"Интеграции","Публикация данных",help:"Разрешить виджетам получать данные подключённой библиотеки.",controls:[widgetEnabled],id:"settings.widgets.publish",synonyms:["виджеты","данные","публиковать"])
    caption(widgetStatus); widgetAccess.addContent(widgetStatus,separated:false)
    refreshWidgets.target=self; refreshWidgets.action = #selector(requestWidgetRefresh); refreshWidgets.role = .secondary; refreshWidgets.setAccessibilityIdentifier("settings.widgets.refresh")
    add(widgetAccess,"Интеграции","Обновление",help:"Запросить обновление; время отрисовки выбирает macOS.",controls:[refreshWidgets],id:"settings.widgets.update",synonyms:["обновить","синхронизация"])
    caption(widgetPrivacyLabel); widgetAccess.addContent(widgetPrivacyLabel,separated:false)
    for (index,source) in profileData.sources.enumerated() {
      let group=widget.addGroup(source.title,subtitle:source.details)
      let icon=NSImageView(image:NSImage(systemSymbolName:source.symbol,accessibilityDescription:nil) ?? NSImage())
      icon.contentTintColor = .secondaryLabelColor; icon.widthAnchor.constraint(equalToConstant:18).isActive=true; icon.heightAnchor.constraint(equalToConstant:18).isActive=true
      let action=button(source.actionTitle,#selector(openWidgetSource(_:))); action.tag=index
      action.identifier = .init("settings.widget.source."+source.kind.rawValue)
      add(group,"Интеграции","Источник и содержимое",help:"Данные текущей подключённой библиотеки. Размер и окраску выбирают в macOS.",controls:[icon,action],id:"settings.widget.row."+source.kind.rawValue,synonyms:[source.title,"виджеты",source.kind.rawValue])
      if let unavailable=profileData.sourceAvailability(source.kind) { let label=NSTextField(wrappingLabelWithString:unavailable); caption(label); group.addContent(label,separated:false) }
    }
    let widgetOS=widget.addGroup("Размещение на рабочем столе")
    widgetOS.addContent(NSTextField(wrappingLabelWithString:"Малый, средний и большой размеры выбираются в галерее виджетов macOS. Knota не изменяет настройки вида рабочего стола и не обещает мгновенное обновление."),separated:false)

    let pdf=export.addGroup("PDF")
    pdfNotes.setAccessibilityLabel("Заметка для экспорта в PDF"); pdfNotes.target=self; pdfNotes.action = #selector(selectPDFNote)
    add(pdf,"Экспорт PDF","Заметка",help:"PDF открытой заметки включает её несохранённые изменения.",controls:[pdfNotes],id:"settings.export.note",synonyms:["PDF","выбор заметки","экспорт"],stacked:true)
    pdfExport.target=self; pdfExport.action = #selector(exportPDF); pdfExport.role = .secondary
    add(pdf,"Экспорт PDF","Экспортировать документ",help:"Сохраняется версия для печати в PDF с читаемой светлой страницей.",controls:[pdfExport],id:"settings.export.pdf",synonyms:["PDF","печать","сохранить файл"])
    caption(pdfStatus); pdfStatus.setAccessibilityIdentifier("settings.pdf.status")
    pdfProgress.style = .spinning; pdfProgress.controlSize = .small; pdfProgress.isIndeterminate=true; pdfProgress.isDisplayedWhenStopped=false; pdfProgress.isHidden=true; pdfProgress.setAccessibilityLabel("Создаётся PDF")
    pdfProgress.widthAnchor.constraint(equalToConstant:16).isActive=true; pdfProgress.heightAnchor.constraint(equalToConstant:16).isActive=true
    let feedback=NSStackView(views:[pdfProgress,pdfStatus]); feedback.alignment = .centerY; feedback.spacing=8; pdf.addContent(feedback,separated:false)

    let identity=profile.addGroup("Данные профиля")
    profileEdit.target=self; profileEdit.action = #selector(editLocalProfile); profileEdit.role = .secondary
    profileEdit.setAccessibilityIdentifier("settings.account.edit")
    profileName.font = .systemFont(ofSize:13,weight:.medium)
    profileName.lineBreakMode = .byTruncatingTail
    profileName.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    profilePicture.imageScaling = .scaleProportionallyUpOrDown
    profilePicture.widthAnchor.constraint(equalToConstant:28).isActive=true; profilePicture.heightAnchor.constraint(equalToConstant:28).isActive=true
    profilePicture.setAccessibilityElement(false)
    add(identity,"Профиль","Имя и аватар",controls:[profilePicture,profileName,profileEdit],id:"settings.profile.name",synonyms:["имя","аватар","фото","профиль","создать профиль"])
    profileBio.lineBreakMode = .byWordWrapping
    caption(profileBio)
    let bioRow=add(identity,"Профиль","О себе",help:"Описание можно изменить на личной странице.",controls:[profileBio],id:"settings.account.bio",synonyms:["описание","подпись","био"],stacked:true)
    profileBio.widthAnchor.constraint(lessThanOrEqualTo:bioRow.widthAnchor).isActive=true
    caption(profileStatus)
    add(identity,"Профиль","Статус",help:"Данные хранятся на этом Mac.",controls:[profileStatus],id:"settings.account.status",synonyms:["локальный профиль"])
    profilePageLink.target=self; profilePageLink.action = #selector(openPersonalProfileFromSettings); profilePageLink.role = .secondary
    profilePageLink.setAccessibilityIdentifier("settings.account.openPage")
    add(identity,"Профиль","Мой профиль",help:"Деятельность и выбранные материалы на личной странице.",controls:[profilePageLink],id:"settings.account.page",synonyms:["личная страница","мои материалы","активность"])

    let privacy=profile.addGroup("Защита интерфейса")
    profileProtection.target=self; profileProtection.action = #selector(changeProfileProtection); profileProtection.controlSize = .small
    profileProtection.setAccessibilityLabel("Блокировка через Touch ID или системную проверку macOS")
    profileProtection.setAccessibilityIdentifier("settings.account.protectionToggle")
    add(privacy,"Профиль","Блокировка",help:"Системная проверка macOS защищает окна knota, но не шифрует Markdown.",controls:[profileProtection],id:"settings.profile.lock",synonyms:["Touch ID","безопасность","пароль","блокировка"])
    caption(profilePrivacy); profilePrivacy.setAccessibilityIdentifier("settings.account.protectionStatus"); privacy.addContent(profilePrivacy,separated:false)
    profileAutoLockChoice.target=self; profileAutoLockChoice.action = #selector(changeProfileAutoLock)
    profileAutoLockChoice.setAccessibilityLabel("Интервал автоблокировки")
    profileAutoLockChoice.setAccessibilityIdentifier("settings.account.lockTimeout")
    configureProfileAutoLockChoices()
    add(privacy,"Профиль","Автоблокировка",help:"Профиль блокируется после выбранного времени бездействия.",controls:[profileAutoLockChoice],id:"settings.profile.autoLock",synonyms:["таймер","автоблокировка","неактивность"])
    caption(profileAutoLock); profileAutoLock.setAccessibilityIdentifier("settings.account.timeoutStatus"); privacy.addContent(profileAutoLock,separated:false)
    profileLockButton.target=self; profileLockButton.action = #selector(lockLocalProfileNow); profileLockButton.role = .secondary
    add(privacy,"Профиль","Заблокировать сейчас",controls:[profileLockButton],id:"settings.profile.lockNow",synonyms:["lock","блокировать"])
    caption(profileAccessError); profileAccessError.textColor = .systemRed
    profileAccessError.setAccessibilityIdentifier("settings.account.protectionError")
    privacy.addContent(profileAccessError,separated:false); setAccountCaption(profileAccessError, visible:false)
    let profileWidgets=profile.addGroup("Приватность виджетов")
    caption(profileWidgetPrivacy); profileWidgets.addContent(profileWidgetPrivacy,separated:false)
    navigation.registerParameter(sectionID:"Профиль", title:"Приватность виджетов", synonyms:["скрыть текст","виджеты","защита данных"], anchor:profileWidgetPrivacy)

    // Editor & reading. All controls operate on existing preferences.
    let textAppearance = editorPage.addGroup("Текст заметки")
    editorFontValue.textColor = .secondaryLabelColor
    editorFontValue.font = .systemFont(ofSize: 12)
    editorFontValue.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    editorFontValue.setAccessibilityIdentifier("settings.editor.fontValue")
    let editFont = button("Изменить…", #selector(chooseFont))
    editFont.setAccessibilityLabel("Изменить шрифт и размер текста")
    add(textAppearance, "Редактор", "Шрифт и размер", help: "Основной шрифт заметки, одинаковый при редактировании и чтении.",
        controls: [editorFontValue, editFont], id: "settings.editor.font", synonyms: ["размер шрифта", "кегль", "текст", "типографика", "font", "size"])
    let sample = editorTextSample
    sample.isSelectable = false
    sample.isEditable = false
    sample.isBordered = false
    sample.drawsBackground = true
    sample.maximumNumberOfLines = 0
    sample.cell?.wraps = true
    sample.setContentHuggingPriority(.defaultLow, for: .horizontal)
    sample.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    sample.setAccessibilityLabel("Образец текста с текущим шрифтом и цветами редактора")
    sample.setAccessibilityIdentifier("settings.editor.preview")
    textAppearance.addContent(sample, separated: false)
    let changeStyle = button("Импортировать…", #selector(importStyle))
    changeStyle.setAccessibilityLabel("Импортировать стиль редактора")
    changeStyle.identifier = .init("settings.editor.importStyle")
    add(textAppearance, "Редактор", "Импорт стиля", help: "JSON со шрифтом, размером и необязательными цветами текста и фона.",
        controls: [changeStyle], id: "settings.editor.import", synonyms: ["импорт", "цвет текста", "фон заметки", "json"])
    let clearStyle = button("Сбросить", #selector(resetStyle))
    clearStyle.setAccessibilityLabel("Сбросить пользовательский стиль редактора")
    clearStyle.identifier = .init("settings.editor.resetStyle")
    add(textAppearance, "Редактор", "Стандартный стиль", help: "Вернуть системный шрифт и цвета темы. Текст заметок не изменится.",
        controls: [clearStyle], id: "settings.editor.reset", synonyms: ["сброс", "вернуть шрифт", "системный стиль"])

    let reading = editorPage.addGroup("Чтение")
    editorWidthChoice.addItems(withTitles: ["Комфортная ширина", "По ширине панели"])
    editorWidthChoice.target = self
    editorWidthChoice.action = #selector(changeReadingWidth)
    editorWidthChoice.identifier = .init("settings.editor.readingWidth")
    editorWidthChoice.setAccessibilityLabel("Ширина текста")
    add(reading, "Редактор", "Ширина текста", help: "Комфортная ширина ограничивает длину строки. По ширине панели текст занимает всё доступное место.",
        controls: [editorWidthChoice], id: "settings.editor.width", synonyms: ["длина строки", "чтение", "reading width", "полная ширина"])
    editorZoomChoice.target = self
    editorZoomChoice.action = #selector(changeReadingZoom)
    editorZoomChoice.identifier = .init("settings.editor.zoomChoice")
    editorZoomChoice.setAccessibilityLabel("Масштаб текста")
    add(reading, "Редактор", "Масштаб текста", help: "Увеличение и уменьшение текста при чтении и редактировании.",
        controls: [editorZoomChoice], id: "settings.editor.zoom", synonyms: ["размер", "масштаб", "увеличение", "zoom"])
    add(reading,"Редактор","Дата заметки",help:"Показывать дату над текстом в режиме чтения.",controls:[preferenceSwitch(dates)],id:"settings.editor.date",synonyms:["дата","время заметки"])
    // Focus mode is a per-window command, not a persistent preference.

    let canvasAppearance = editorPage.addGroup("Доска")
    canvasBackground.addItems(withTitles: ["Как в приложении", "Светлый", "Тёмный", "Свой цвет"])
    for option in canvasGridOptions {
      if option.value == "sparse" || option.value == "squareSparse" {
        canvasGrid.menu?.addItem(.separator())
      }
      canvasGrid.addItem(withTitle: option.title)
      canvasGrid.lastItem?.representedObject = option.value
    }
    canvasBackground.identifier = .init("settings.canvas.background")
    canvasBackground.setAccessibilityLabel("Фон доски")
    canvasBackgroundColor.identifier = .init("settings.canvas.backgroundColor")
    canvasBackgroundColor.setAccessibilityLabel("Свой цвет фона доски")
    canvasGrid.identifier = .init("settings.canvas.grid")
    canvasGrid.setAccessibilityLabel("Узор доски")
    for control in [canvasBackground as NSControl, canvasBackgroundColor, canvasGrid] {
      control.target = self
      control.action = #selector(changeCanvasAppearance(_:))
    }
    add(canvasAppearance, "Редактор", "Фон доски", help: "Цвет поверхности свободного полотна.",
        controls: [canvasBackground, canvasBackgroundColor], id: "settings.canvas.backgroundRow", synonyms: ["полотно", "фон", "цвет", "canvas"])
    add(canvasAppearance, "Редактор", "Узор доски", help: "Линии или точки помогают ориентироваться на полотне.",
        controls: [canvasGrid], id: "settings.canvas.gridRow", synonyms: ["сетка", "клетка", "точки", "grid"])
    refreshCanvasAppearance()
    refreshEditorPresentation()

    // Keyboard. Dynamic inventory: never hard-code a subset of app.noteActions.
    let quickKeyboard = keyboard.addGroup("Быстрая заметка")
    shortcut.font = .monospacedSystemFont(ofSize: 12, weight: .medium)
    shortcut.textColor = .secondaryLabelColor
    let editGlobalShortcut = button("Изменить…", #selector(changeShortcut))
    editGlobalShortcut.identifier = .init("settings.keyboard.quickNote")
    editGlobalShortcut.setAccessibilityLabel("Изменить сочетание быстрой заметки")
    add(quickKeyboard, "Горячие клавиши", "Из любого приложения",
        help: "Глобальное сочетание для открытия мини-заметки.",
        controls: [shortcut, editGlobalShortcut], id: "settings.keyboard.quick", synonyms: ["быстрая заметка", "глобальная клавиша", "мини-заметка", "shortcut"])
    var activeActionTitle = ""
    var activeActionGroup: SettingsFormGroup?
    for action in app.noteActions {
      if activeActionGroup == nil || action.group != activeActionTitle {
        activeActionTitle = action.group
        activeActionGroup = keyboard.addGroup(action.group)
      }
      guard let activeActionGroup else { continue }
      let label = NSTextField(labelWithString: app.bindingLabel(action))
      label.font = .monospacedSystemFont(ofSize: 12, weight: .medium)
      label.textColor = .secondaryLabelColor
      label.alignment = .right
      actionLabels[action.id] = label
      let edit = button("Изменить…", #selector(changeActionShortcut(_:)))
      edit.identifier = .init(action.id) // Keep actual command binding.
      edit.setAccessibilityLabel("Изменить сочетание: " + action.title)
      add(activeActionGroup, "Горячие клавиши", action.title, controls: [label, edit],
          id: "settings.keyboard.action." + action.id, synonyms: ["сочетание", "горячая клавиша", action.id])
    }
    let appReset = keyboard.addGroup("Сочетания приложения")
    let resetAppKeys = button("Сбросить", #selector(resetActionShortcuts))
    resetAppKeys.setAccessibilityLabel("Вернуть стандартные сочетания приложения")
    add(appReset, "Горячие клавиши", "Стандартные сочетания", help: "Восстановить назначения команд приложения. Глобальная клавиша быстрой заметки и клавиши доски сохранятся.",
        controls: [resetAppKeys], id: "settings.keyboard.resetApp", synonyms: ["вернуть", "сброс клавиш"])

    let canvasKeys = keyboard.addGroup("Инструменты доски")
    canvasShortcutMode.addItems(withTitles: ["По нажатию", "При удержании"])
    canvasShortcutMode.item(at: 0)?.representedObject = FreeCanvasShortcutMode.toggle.rawValue
    canvasShortcutMode.item(at: 1)?.representedObject = FreeCanvasShortcutMode.hold.rawValue
    canvasShortcutMode.target = self
    canvasShortcutMode.action = #selector(changeCanvasShortcutMode(_:))
    canvasShortcutMode.identifier = .init("settings.keyboard.canvasMode")
    canvasShortcutMode.setAccessibilityLabel("Режим горячих клавиш инструментов")
    add(canvasKeys, "Горячие клавиши", "Выбор инструмента", help: "По нажатию инструмент остаётся активным. При удержании предыдущий инструмент возвращается после отпускания.",
        controls: [canvasShortcutMode], id: "settings.keyboard.canvasModeRow", synonyms: ["доска", "полотно", "удержание", "переключение"])
    for action in FreeCanvasShortcut.allCases {
      let label = NSTextField(labelWithString: "")
      label.font = .monospacedSystemFont(ofSize: 12, weight: .medium)
      label.textColor = .secondaryLabelColor
      label.alignment = .right
      canvasShortcutLabels[action] = label
      let edit = button("Изменить…", #selector(editCanvasShortcut(_:)))
      edit.identifier = .init(action.rawValue) // Keep current one-letter/side-button recorder route.
      edit.setAccessibilityLabel("Изменить сочетание: " + action.title)
      add(canvasKeys, "Горячие клавиши", action.title, controls: [label, edit],
          id: "settings.keyboard.canvas." + action.rawValue, synonyms: ["доска", "инструмент", "клавиша", action.rawValue])
    }
    let resetCanvasKeys = button("Сбросить", #selector(resetCanvasShortcuts))
    resetCanvasKeys.setAccessibilityLabel("Вернуть стандартные клавиши доски")
    add(canvasKeys, "Горячие клавиши", "Стандартные клавиши доски", controls: [resetCanvasKeys],
        id: "settings.keyboard.resetCanvas", synonyms: ["доска", "сброс", "восстановить"])
    canvasShortcutStatus.textColor = .secondaryLabelColor
    canvasShortcutStatus.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    canvasKeys.addContent(canvasShortcutStatus, separated: false)
    refreshCanvasShortcuts()

    for control in [dates,notifications] { control.target=self; control.action=#selector(toggle(_:)) }
    tabView(tabs, didSelect: tabs.selectedTabViewItem)
    refreshWidgetSettings()

  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  @objc private func goToWorkspaceSettings() { showWorkspaceSettings() }
  @objc private func copyLibraryPath() {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(app.root.path, forType: .string)
  }
  @objc private func openProfileTrash() { app.showProfileTrash() }
  @objc private func editLocalProfile() {
    guard profileData.canEditProfile else { return }
    close(); profileData.openProfile()
  }
  @objc private func openPersonalProfileFromSettings() {
    guard profileData.canOpenProfilePage else { return }
    close(); profileData.openProfilePage()
  }
  @objc private func lockLocalProfileNow() { profileData.lockProfile() }
  @objc private func changeProfileProtection() {
    let desired = profileProtection.state == .on
    // Keep the last confirmed state while the system request is pending.
    profileProtection.state = profileData.protectionEnabled ? .on : .off
    guard profileData.canChangeProtection else { refreshAccountSettings(); return }
    profileProtection.isEnabled = false; profileAutoLockChoice.isEnabled = false
    profilePrivacy.stringValue = "Ожидается системная проверка macOS…"
    setAccountCaption(profileAccessError, visible:false)
    profileEdit.isEnabled = false; profilePageLink.isEnabled = false; profileLockButton.isEnabled = false
    Task { @MainActor [weak self] in
      guard let self else { return }
      do {
        try await self.profileData.changeProtection(desired)
      } catch {
        self.profileAccessError.stringValue = error.localizedDescription
        self.setAccountCaption(self.profileAccessError, visible:true)
      }
      self.refreshAccountSettings()
    }
  }
  @objc private func changeProfileAutoLock() {
    setAccountCaption(profileAccessError, visible:false)
    do { try profileData.changeAutoLock(profileAutoLockChoice.selectedTag()) }
    catch {
      profileAccessError.stringValue = error.localizedDescription
      setAccountCaption(profileAccessError, visible:true)
    }
    refreshAccountSettings()
  }
  private func configureProfileAutoLockChoices() {
    let value = profileData.autoLockMinutes
    guard profileAutoLockChoice.numberOfItems == 0 || profileAutoLockChoice.indexOfItem(withTag:value) < 0 else {
      profileAutoLockChoice.selectItem(withTag:value); return
    }
    let intervals = Array(Set([0,1,5,15,30,60,1440,value])).sorted()
    profileAutoLockChoice.removeAllItems()
    for minutes in intervals {
      profileAutoLockChoice.addItem(withTitle: minutes == 0 ? "Только вручную" : "\(minutes) мин")
      profileAutoLockChoice.lastItem?.tag = minutes
    }
    profileAutoLockChoice.selectItem(withTag:value)
  }
  private func setAccountCaption(_ label: NSTextField, visible: Bool) {
    // SettingsFormGroup.addContent owns a dedicated padded wrapper. Hiding
    // both keeps an inactive error/help line from leaving a blank row.
    label.isHidden = !visible
    label.superview?.isHidden = !visible
  }
  private func refreshAccountSettings() {
    profileName.stringValue = profileData.profileSummary; profileName.toolTip = profileData.profileSummary
    profilePicture.image = profileData.profileAvatar; profileBio.stringValue = profileData.profileBio
    profileStatus.stringValue = profileData.localStatus
    profileEdit.title = profileData.profileActionTitle; profileEdit.isEnabled = profileData.canEditProfile
    profilePageLink.isEnabled = profileData.canOpenProfilePage
    profileProtection.state = profileData.protectionEnabled ? .on : .off
    profileProtection.isEnabled = profileData.canChangeProtection
    configureProfileAutoLockChoices()
    profileAutoLockChoice.isEnabled = profileData.canChangeAutoLock
    profileLockButton.isEnabled = profileData.canLockProfile
    profilePrivacy.stringValue = profileData.privacySummary
    profileAutoLock.stringValue = profileData.automaticLockSummary
    setAccountCaption(profileAutoLock, visible:!profileData.canChangeAutoLock)
    profileWidgetPrivacy.stringValue = profileData.widgetPrivacySummary
  }
  @objc private func openWidgetSource(_ sender:NSButton) {
    guard profileData.sources.indices.contains(sender.tag) else { return }
    let source=profileData.sources[sender.tag].kind
    close(); profileData.openSource(source)
  }
  @objc private func openDateBoardSource() { close(); profileData.openSource(.dateCanvas) }
  @objc private func openDayPlanSource() { close(); profileData.openSource(.dayPlan) }
  @objc private func openRemindersSource() { close(); app.showAllReminders() }
  @objc private func openNotificationPermissions() {
    if let url=URL(string:"x-apple.systempreferences:com.apple.preference.notifications") { NSWorkspace.shared.open(url) }
  }

  @objc private func changeStartupScreen() {
    app.defaults.set(startupScreen.indexOfSelectedItem == 0, forKey: "startupShowHome")
  }

  @objc private func toggleWidget() {
    guard WidgetBoardBridge.available else { refreshWidgetSettings(); return }
    let enabled = widgetEnabled.state == .on
    app.defaults.set(enabled, forKey: "widgetEnabled")
    if enabled {
      app.refreshDesktopWidgets()
    } else {
      WidgetBoardBridge.clearSnapshots()
    }
    refreshWidgetSettings()
  }

  @objc private func requestWidgetRefresh() {
    guard WidgetBoardBridge.available && app.defaults.bool(forKey: "widgetEnabled") else {
      refreshWidgetSettings()
      return
    }
    app.refreshDesktopWidgets()
    widgetStatus.stringValue = "Обновление запрошено. Время следующей отрисовки определяет macOS."
  }

  private func refreshWidgetSettings() {
    let available = WidgetBoardBridge.available
    let enabled = app.defaults.bool(forKey: "widgetEnabled")
    widgetEnabled.isEnabled = available
    widgetEnabled.state = enabled ? .on : .off
    refreshWidgets.isEnabled = available && enabled
    widgetStatus.stringValue = profileData.widgetStatus
    widgetPrivacyLabel.stringValue = profileData.widgetPrivacySummary
  }

  /// Theme changes must update the layer-backed surfaces as well as native
  /// text. A settings window can remain open while the main theme changes.
  func refreshStyle() {
    refreshAccent()
    theme.selectItem(at: ["system", "light", "dark"].firstIndex(of: app.defaults.string(forKey: "appearance") ?? "system") ?? 0)
    for button in previews {
      let selected = button.tag == theme.indexOfSelectedItem
      button.state = selected ? .on : .off
      button.layer?.borderColor = (selected ? ModernPalette.accent : ModernPalette.line).cgColor
      button.layer?.borderWidth = selected ? 2 : 1
    }
    if let tabs = workspaceTabs { tabView(tabs, didSelect: tabs.selectedTabViewItem) }
    refreshNavigationProfile()
    // The mounted root is opaque; don't recolor the underlying main host.
    window?.backgroundColor = ModernPalette.surface
    workspaceSettingsView.layer?.backgroundColor = ModernPalette.surface.cgColor
    workspaceTabs?.layer?.backgroundColor = ModernPalette.canvas.cgColor
    workspaceTabs?.tabViewItems.compactMap { $0.view as? SettingsPageScrollView }.forEach {
      $0.backgroundColor = ModernPalette.canvas
    }
    workspaceSettingsView.needsDisplay = true
  }

  func refresh() {
    refreshWidgetSettings()
    startupScreen.selectItem(at: app.shouldShowHomeOnStartup ? 0 : 1)
    refreshStyle()
    dates.state = app.showDates ? .on : .off
    favoriteNotesFirst.state = app.prioritizeFavoriteNotes ? .on : .off
    notifications.state = app.notificationsEnabled ? .on : .off
    for control in switches {
      control.state = preferences[control.tag].state
      control.isEnabled = preferences[control.tag].isEnabled
    }
    shortcut.stringValue =
      (app.defaults.string(forKey: "quickNoteLabel") ?? "Не назначено")
    folder.stringValue = app.root.path
    folder.toolTip = app.root.path
    notificationStatus.stringValue = profileData.notificationsStatus
    profileData.refreshNotificationStatus { [weak self] in
      guard let self else { return }; self.notificationStatus.stringValue = self.profileData.notificationsStatus
    }
    refreshAccountSettings()
    contrastValue.stringValue = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast ? "Включён" : "Системный / выключен"
    refreshEditorPresentation()
    refreshPDFNotes()
    refreshCalendarSettings()
    app.floatingWorkspace?.refreshControls()
    for action in app.noteActions {
      actionLabels[action.id]?.stringValue = app.bindingLabel(action)
    }
    refreshCanvasShortcuts()
    refreshCanvasAppearance()
  }

  private func refreshCanvasAppearance() {
    let background = app.defaults.string(forKey: "freeCanvas.background") ?? "theme"
    let grid = app.defaults.string(forKey: "freeCanvas.grid") ?? "regular"
    canvasBackground.selectItem(at: canvasBackgroundValues.firstIndex(of: background) ?? 0)
    let selectedGrid = canvasGrid.itemArray.first { ($0.representedObject as? String) == grid }
      ?? canvasGrid.itemArray.first { ($0.representedObject as? String) == "regular" }
    canvasGrid.select(selectedGrid)
    canvasBackgroundColor.isEnabled = background == "custom"
    let hex = app.defaults.string(forKey: "freeCanvas.backgroundHex") ?? "#242428"
    let rgb = UInt32(hex.dropFirst(hex.hasPrefix("#") ? 1 : 0), radix: 16) ?? 0x242428
    canvasBackgroundColor.color = NSColor(srgbRed: CGFloat((rgb >> 16) & 255) / 255,
      green: CGFloat((rgb >> 8) & 255) / 255, blue: CGFloat(rgb & 255) / 255, alpha: 1)
  }

  @objc private func changeCanvasAppearance(_ sender: NSControl) {
    if sender === canvasBackground, canvasBackgroundValues.indices.contains(canvasBackground.indexOfSelectedItem) {
      let value = canvasBackgroundValues[canvasBackground.indexOfSelectedItem]
      app.defaults.set(value, forKey: "freeCanvas.background")
      canvasBackgroundColor.isEnabled = value == "custom"
    } else if sender === canvasGrid, let value = canvasGrid.selectedItem?.representedObject as? String {
      app.defaults.set(value, forKey: "freeCanvas.grid")
    } else if sender === canvasBackgroundColor, let color = canvasBackgroundColor.color.usingColorSpace(.sRGB) {
      let channel: (CGFloat) -> Int = { Int((min(1, max(0, $0)) * 255).rounded()) }
      app.defaults.set(String(format: "#%02X%02X%02X",
        channel(color.redComponent), channel(color.greenComponent), channel(color.blueComponent)),
        forKey: "freeCanvas.backgroundHex")
    } else { return }
    NotificationCenter.default.post(name: Notification.Name("SimpleNotesFreeCanvasAppearanceChanged"), object: nil)
  }

  @objc private func changeCanvasShortcutMode(_ sender: NSPopUpButton) {
    guard let raw = sender.selectedItem?.representedObject as? String,
      let mode = FreeCanvasShortcutMode(rawValue: raw) else { return }
    app.defaults.set(mode.rawValue, forKey: FreeCanvasShortcutMode.key)
  }

  private func refreshCanvasShortcuts() {
    let mode = FreeCanvasShortcutMode.current(app.defaults)
    canvasShortcutMode.select(canvasShortcutMode.itemArray.first { ($0.representedObject as? String) == mode.rawValue })
    for action in FreeCanvasShortcut.allCases {
      canvasShortcutLabels[action]?.stringValue = FreeCanvasShortcut.bindingLabel(action.binding(app.defaults))
    }
  }

  @objc private func editCanvasShortcut(_ sender: NSButton) {
    guard let rawValue = sender.identifier?.rawValue,
      let action = FreeCanvasShortcut(rawValue: rawValue)
    else { return }
    let current = action.binding(app.defaults)
    let hasMouseButton = FreeCanvasShortcut.mouseButton(in: current) != nil
    let field = NSTextField(string: hasMouseButton ? "" : current.uppercased())
    field.frame = NSRect(x: 0, y: 35, width: 300, height: 24)
    field.placeholderString = "Одна буква"
    field.setAccessibilityLabel("Клавиша для инструмента «" + action.title + "»")
    let mouseRecorder = CanvasSideButtonRecorder(binding: hasMouseButton ? current : nil)
    mouseRecorder.frame = NSRect(x: 0, y: 0, width: 300, height: 28)
    mouseRecorder.onCapture = { [weak field] _ in field?.stringValue = "" }
    let inputs = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 59))
    inputs.addSubview(field)
    inputs.addSubview(mouseRecorder)
    let alert = makeKnotaAlert()
    alert.messageText = "Сочетание для инструмента «" + action.title + "»"
    alert.accessoryView = inputs
    alert.addButton(withTitle: "Назначить")
    alert.addButton(withTitle: "Отключить")
    alert.addButton(withTitle: "Отмена")
    alert.window.initialFirstResponder = field
    switch alert.runModal() {
    case .alertFirstButtonReturn:
      let text = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
      let value: String
      if text.count == 1, text.first?.isLetter == true { value = text }
      else if text.isEmpty, let mouseBinding = mouseRecorder.mouseBinding { value = mouseBinding }
      else {
        canvasShortcutStatus.stringValue = "Сочетание не изменено: введи одну букву или нажми кнопку мыши."
        return
      }
      if let other = FreeCanvasShortcut.allCases.first(where: { $0 != action && $0.binding(app.defaults) == value }) {
        canvasShortcutStatus.stringValue = FreeCanvasShortcut.bindingLabel(value) + " уже назначено: «" + other.title + "»."
        return
      }
      app.defaults.set(value, forKey: action.key)
      canvasShortcutStatus.stringValue = "Сочетание назначено: «" + action.title + "»."
    case .alertSecondButtonReturn:
      app.defaults.set("", forKey: action.key)
      canvasShortcutStatus.stringValue = "Клавиша отключена: «" + action.title + "»."
    default:
      return
    }
    refreshCanvasShortcuts()
  }

  @objc private func resetCanvasShortcuts() {
    for action in FreeCanvasShortcut.allCases { app.defaults.removeObject(forKey: action.key) }
    refreshCanvasShortcuts()
    canvasShortcutStatus.stringValue = "Стандартные клавиши доски восстановлены."
  }

  func windowDidBecomeKey(_ notification: Notification) { app.refreshCalendarControls() }

  func refreshCalendarSettings() {
    if app.calendarBackend.authorization == .authorized { calendarAccessError = "" }
    calendarIntegration.isEnabled = calendarAccessRequest == nil
    calendarPermissionsButton.isHidden = false
    calendarIntegration.state = (app.calendarIntegrationAvailable || calendarAccessRequest != nil) ? .on : .off
    if calendarAccessRequest != nil {
      calendarStatus.stringValue = "Подтверди доступ в системном запросе macOS…"
    } else if !calendarAccessError.isEmpty {
      calendarStatus.stringValue = calendarAccessError
    } else {
      switch app.calendarBackend.authorization {
      case .authorized:
        calendarStatus.stringValue = app.calendarIntegrationAvailable
          ? "Календарь подключён."
          : "Календарь отключён."
      case .notDetermined:
        calendarStatus.stringValue = "При подключении macOS запросит доступ."
      case .limited:
        calendarStatus.stringValue = "Для обновления событий нужен полный доступ к Календарю."
      case .denied:
        calendarStatus.stringValue = "Разреши доступ к Календарю в настройках macOS."
      }
    }
  }
  @objc func toggleCalendarIntegration() {
    calendarAccessError = ""
    guard calendarIntegration.state == .on else {
      calendarAccessRequest = nil
      app.defaults.set(false, forKey: "calendarIntegrationEnabled")
      app.refreshCalendarControls()
      return
    }
    if app.calendarBackend.authorization == .authorized {
      app.defaults.set(true, forKey: "calendarIntegrationEnabled")
      app.refreshCalendarControls()
      return
    }
    let request = UUID()
    calendarAccessRequest = request
    app.defaults.set(false, forKey: "calendarIntegrationEnabled")
    refreshCalendarSettings()
    app.calendarBackend.requestAccess { [weak self] allowed, error in
      guard let self = self, self.calendarAccessRequest == request else { return }
      self.calendarAccessRequest = nil
      let enabled = allowed && self.app.calendarBackend.authorization == .authorized
      self.app.defaults.set(enabled, forKey: "calendarIntegrationEnabled")
      if !enabled {
        self.calendarAccessError = error?.localizedDescription ?? "Разрешение не предоставлено. Кнопки календаря скрыты; доступ можно изменить в системных настройках macOS."
      }
      self.app.refreshCalendarControls()
    }
  }
  @objc func openCalendarPermissions() {
    NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars")!)
  }

  func refreshPDFNotes() {
    let preferred = pdfSelection.selectedURL ?? app.currentURL
    do {
      var scanner = NoteIndexScanner(root: app.root, order: [:], cache: [:])
      func files(_ nodes: [NoteNode]) -> [URL] {
        nodes.flatMap { $0.isFolder ? files($0.children) : [$0.url] }
      }
      let notes = files(try scanner.scan()).sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
      pdfSelection = PDFNoteSelection(notes: notes, preferred: preferred)
      pdfNotes.removeAllItems()
      pdfNotes.addItems(withTitles: notes.map { String($0.path.dropFirst(app.root.path.count + 1)) })
      pdfNotes.selectItem(at: pdfSelection.selectedIndex)
      pdfNotes.isEnabled = !exportingPDF && !notes.isEmpty
      pdfExport.isEnabled = !exportingPDF && pdfSelection.selectedURL != nil
      refreshPDFStatus()
    } catch {
      pdfSelection = PDFNoteSelection(notes: [], preferred: nil)
      pdfNotes.removeAllItems()
      pdfNotes.isEnabled = false
      pdfExport.isEnabled = false
      if !exportingPDF {
        pdfOutcome = (app.root, nil, error.localizedDescription, true)
      }
      refreshPDFStatus()
    }
  }
  private func refreshPDFStatus() {
    pdfProgress.isHidden = !exportingPDF
    if exportingPDF {
      pdfProgress.startAnimation(nil)
      pdfStatus.textColor = .secondaryLabelColor
      pdfStatus.stringValue = "Создаётся PDF…"
      return
    }
    pdfProgress.stopAnimation(nil)
    if let outcome = pdfOutcome,
       outcome.library == app.root && outcome.note == pdfSelection.selectedURL {
      pdfStatus.textColor = outcome.isError ? .systemRed : .secondaryLabelColor
      pdfStatus.stringValue = outcome.message
    } else {
      pdfOutcome = nil
      pdfStatus.textColor = .secondaryLabelColor
      pdfStatus.stringValue = pdfSelection.notes.isEmpty ? "Сначала сохрани хотя бы одну заметку." : ""
    }
  }
  @objc func selectPDFNote() {
    pdfOutcome = nil
    pdfSelection.selectedIndex = pdfNotes.indexOfSelectedItem
    pdfExport.isEnabled = !exportingPDF && pdfSelection.selectedURL != nil
    refreshPDFStatus()
  }
  @objc func exportPDF() {
    guard !exportingPDF else { return }
    guard !app.saveInProgress else {
      pdfOutcome = (app.root, pdfSelection.selectedURL, "Дождись завершения сохранения заметки и повтори экспорт.", true)
      refreshPDFStatus()
      return
    }
    let sourceLibrary = app.root
    do {
      try pdfSelection.export { url in
        let note: NoteVersion
        if url == app.currentURL {
          note = NoteVersion(title: app.titleField.stringValue, body: app.editor.string)
        } else {
          note = NoteVersion.read(try String(contentsOf: url, encoding: .utf8), url: url)
        }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.nameFieldStringValue = url.deletingPathExtension().lastPathComponent + ".pdf"
        guard panel.runModal() == .OK, let destination = panel.url else { return }
        guard let resources = Bundle.main.resourceURL else { throw CocoaError(.fileReadNoSuchFile) }
        exportingPDF = true
        pdfOutcome = nil
        pdfExport.isEnabled = false
        pdfNotes.isEnabled = false
        refreshPDFStatus()
        pdfExporter.export(note: note, to: destination, resources: resources) { [weak self] result in
          guard let self = self else { return }
          self.exportingPDF = false
          self.pdfExport.isEnabled = self.pdfSelection.selectedURL != nil
          self.pdfNotes.isEnabled = !self.pdfSelection.notes.isEmpty
          switch result {
          case .success(let destination):
            self.pdfOutcome = (sourceLibrary, url, "PDF сохранён: " + destination.path, false)
          case .failure(let error):
            self.pdfOutcome = (sourceLibrary, url, "Ошибка экспорта: " + error.localizedDescription, true)
          }
          self.refreshPDFStatus()
        }
      }
    } catch {
      pdfOutcome = (sourceLibrary, pdfSelection.selectedURL, "Ошибка экспорта: " + error.localizedDescription, true)
      refreshPDFStatus()
    }
  }

  @objc func chooseFont() { app.chooseEditorFont() }
  @objc func importStyle() { app.importEditorStyle() }
  @objc func resetStyle() { app.resetEditorStyle() }
  @objc func changeTheme() {
    let item = NSMenuItem()
    item.representedObject = ["system", "light", "dark"][theme.indexOfSelectedItem]
    app.changeTheme(item)
  }
  @objc func toggle(_ sender: NSButton) {
    switch sender {
    case dates: app.toggleDate()
    case favoriteNotesFirst:
      app.defaults.set(sender.state == .on, forKey: "prioritizeFavoriteNotes")
      app.applySearch()
    default:
      if sender.state == .on {
        app.enableNotifications { [weak self] granted in
          if granted { self?.app.rescheduleReminders() }
          self?.refresh()
        }
      } else {
        app.toggleNotifications()
      }
    }
    refresh()
  }
  @objc func changeShortcut() {
    app.configureQuickNoteShortcut()
    refresh()
  }
  @objc func changeFolder() {
    app.chooseStorage()
    refresh()
  }
  @objc func changeActionShortcut(_ sender: NSButton) {
    guard let id = sender.identifier?.rawValue else { return }
    app.configureActionShortcut(id)
    refresh()
  }
  @objc func resetActionShortcuts() {
    if let key = app.defaults.string(forKey: "quickNoteServiceCharacter"),
      let conflict = app.noteActions.first(where: {
        $0.key == key
          && $0.modifiers
            == app.eventModifiers(UInt32(app.defaults.integer(forKey: "quickNoteModifiers")))
      })
    {
      app.showError(
        "Стандартное сочетание «\(conflict.title)» занято быстрой заметкой. Сначала измени её сочетание."
      )
      return
    }
    app.defaults.removeObject(forKey: "actionShortcuts")
    app.updateActionShortcuts()
    refresh()
  }
  @objc func openFolder() { app.openAllNotes() }
  @objc func openTopic() { app.openFolder() }
}

/// Keep actions adjacent on wide pages; stack the same live controls when
/// the main window is narrow rather than clipping labels or forcing it wider.
private final class SettingsActionRow: NSStackView {
  private let spacer=NSView()
  init(controls:[NSView]) {
    super.init(frame:.zero)
    orientation = .horizontal;alignment = .centerY;spacing = ModernSpacing.md
    for control in controls {
      control.setContentHuggingPriority(.defaultHigh,for:.horizontal)
      addArrangedSubview(control)
    }
    spacer.setContentHuggingPriority(.init(1),for:.horizontal)
    addArrangedSubview(spacer)
  }
  required init?(coder:NSCoder){nil}
  override func layout() {
    if bounds.width>0 {
      let controls=arrangedSubviews.filter{$0 !== spacer && !$0.isHidden}
      let widths=controls.map{max(0,$0.intrinsicContentSize.width)}
      let required=widths.reduce(0,+)+CGFloat(max(0,widths.count-1))*ModernSpacing.md
      let narrow=required>bounds.width
      let desired:NSUserInterfaceLayoutOrientation=narrow ? .vertical : .horizontal
      if orientation != desired {
        orientation=desired;alignment=narrow ? .leading : .centerY
        spacer.isHidden=narrow
      }
    }
    super.layout()
  }
}
private final class SettingsDocumentView: NSView {
  override var isFlipped: Bool { true }
}
