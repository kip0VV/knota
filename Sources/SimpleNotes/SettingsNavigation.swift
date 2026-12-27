import Cocoa

/// Section IDs are the existing native tab identifiers, not preference keys.
struct SettingsSectionDescriptor {
  let id: String
  let title: String
  let symbol: String
  let group: String
  var keywords: [String] = []

  static let standard: [Self] = [
    .init(id: "Общие", title: "Общие", symbol: "gearshape", group: "Приложение", keywords: ["запуск", "старт"]),
    .init(id: "Оформление", title: "Внешний вид", symbol: "sun.max", group: "Приложение", keywords: ["оформление", "цвет", "тема"]),
    .init(id: "Редактор", title: "Редактор и чтение", symbol: "text.alignleft", group: "Приложение", keywords: ["текст", "заметка", "доска", "Markdown"]),
    .init(id: "Горячие клавиши", title: "Сочетания клавиш", symbol: "keyboard", group: "Приложение", keywords: ["горячие клавиши", "хоткей", "shortcut"]),
    .init(id: "Библиотека", title: "Библиотека и хранение", symbol: "folder", group: "Данные", keywords: ["файлы", "папка", "хранилище"]),
    .init(id: "Планирование", title: "Планирование", symbol: "calendar", group: "Данные", keywords: ["задачи", "календарь", "напоминания"]),
    .init(id: "Интеграции", title: "Виджеты", symbol: "square.grid.2x2", group: "Данные", keywords: ["виджет", "widget", "интеграции"]),
    .init(id: "Экспорт PDF", title: "Экспорт", symbol: "square.and.arrow.up", group: "Данные", keywords: ["PDF", "сохранить файл", "печать"]),
    .init(id: "Профиль", title: "Учётная запись", symbol: "person.crop.circle", group: "", keywords: ["учётная запись", "учетная запись", "профиль", "аккаунт", "приватность", "безопасность", "аватар", "имя", "локальная блокировка"])
  ]
}

/// Only explicitly registered, static setting captions are searchable.
/// Never derive indexing text from a path, field value, note, avatar, or secret.
@MainActor
final class SettingsSearchResult {
  let id: Int
  let sectionID: String
  let sectionTitle: String
  let title: String
  let synonyms: [String]
  weak var anchor: NSView?
  private let availability: (() -> Bool)?
  let prepareReveal: (() -> Void)?
  let performCommand: (() -> Bool)?

  init(id: Int, sectionID: String, sectionTitle: String, title: String,
       synonyms: [String], anchor: NSView?, available: (() -> Bool)?, prepareReveal: (() -> Void)?,
       performCommand: (() -> Bool)? = nil) {
    self.id = id; self.sectionID = sectionID; self.sectionTitle = sectionTitle
    self.title = title; self.synonyms = synonyms; self.anchor = anchor
    self.availability = available; self.prepareReveal = prepareReveal; self.performCommand = performCommand
  }

  var isAvailable: Bool {
    guard availability?() != false else { return false }
    if performCommand != nil { return true }
    guard let anchor else { return false }
    // A disclosure that can genuinely be opened is searchable even while
    // collapsed. Hidden/unavailable features are never searchable by default.
    if prepareReveal != nil { return true }
    var current: NSView? = anchor
    while let view = current, !(view is NSScrollView) {
      guard !view.isHidden else { return false }
      current = view.superview
    }
    return true
  }
}

private final class SettingsNavigationDocument: NSView {
  override var isFlipped: Bool { true }
}

/// Child of a semantic button: no independent pointer or accessibility target.
private final class SettingsProfileCaption: NSStackView {
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

private final class SettingsSearchTable: NSTableView {
  var onChoose: (() -> Void)?
  var onCancel: (() -> Void)?
  override func keyDown(with event: NSEvent) {
    switch event.keyCode {
    case 36, 76: onChoose?()
    case 53: onCancel?()
    default: super.keyDown(with: event)
    }
  }
}

private final class SettingsSearchRow: NSTableRowView {
  override func drawSelection(in dirtyRect: NSRect) {
    let fill = ModernPalette.inactiveSelection
    fill.setFill()
    NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 7, yRadius: 7).fill()
  }
}

/// Settings-only sidebar. The right page scrolls independently; a query
/// replaces just the category list and retains the current settings page.
@MainActor
final class SettingsNavigationView: NSView, NSSearchFieldDelegate, NSTableViewDataSource, NSTableViewDelegate {
  let searchField = NSSearchField()
  private let back = ModernButton(title: "Вернуться в приложение", target: nil, action: nil)
  private let sectionsStack = NSStackView()
  private let sectionScroll = OverlayThumbScrollView()
  private let resultsScroll = OverlayThumbScrollView()
  private let resultsTable = SettingsSearchTable()
  private let empty = NSTextField(wrappingLabelWithString: "Ничего не найдено. Попробуй другое название.")
  private let profileButton = ModernButton()
  private let profileAvatar = NSImageView()
  private let profileNameLabel = NSTextField(labelWithString: "Локальный профиль")
  private let profileCaption = NSTextField(labelWithString: "Учётная запись")
  private var sections = SettingsSectionDescriptor.standard
  private var sectionButtons: [String: ModernButton] = [:]
  private var groupLabels: [NSTextField] = []
  private var parameters: [SettingsSearchResult] = []
  private var positionedInitialSidebar = false
  private(set) var searchResults: [SettingsSearchResult] = []
  private(set) var selectedSectionID = "Общие"
  private(set) var lastRevealedParameter: SettingsSearchResult?
  var onReturn: (() -> Void)?
  var onSection: ((String) -> Void)?
  var onResult: ((SettingsSearchResult) -> Bool)?

  override init(frame: NSRect) {
    super.init(frame: frame)
    identifier = .init("settings.navigation")
    wantsLayer = true
    layer?.backgroundColor = ModernPalette.surface.cgColor
    back.configureCompactCommand()
    back.alignment = .left
    back.image = NSImage(systemSymbolName: "arrow.left", accessibilityDescription: nil)
    back.target = self; back.action = #selector(goBack)
    back.identifier = .init("settings.returnToApp")
    back.setAccessibilityIdentifier("settings.returnToApp")
    back.setAccessibilityLabel("Вернуться в приложение")
    back.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

    searchField.placeholderString = "Поиск настроек"
    searchField.sendsSearchStringImmediately = true
    searchField.delegate = self; searchField.target = self; searchField.action = #selector(queryChanged)
    searchField.bezelStyle = .roundedBezel
    searchField.identifier = .init("settings.search")
    searchField.setAccessibilityIdentifier("settings.search")
    searchField.setAccessibilityLabel("Поиск настроек")

    func configureScroll(_ scroll: OverlayThumbScrollView) {
      scroll.drawsBackground = false; scroll.borderType = .noBorder
      scroll.installOverlayThumb()
    }
    configureScroll(sectionScroll); configureScroll(resultsScroll)
    sectionScroll.identifier = .init("settings.sectionsScroll")
    resultsScroll.identifier = .init("settings.resultsScroll")
    let document = SettingsNavigationDocument()
    document.translatesAutoresizingMaskIntoConstraints = false
    sectionScroll.documentView = document
    sectionsStack.orientation = .vertical; sectionsStack.alignment = .leading
    sectionsStack.spacing = ModernSpacing.rowGap
    sectionsStack.translatesAutoresizingMaskIntoConstraints = false
    document.addSubview(sectionsStack)
    NSLayoutConstraint.activate([
      document.widthAnchor.constraint(equalTo: sectionScroll.contentView.widthAnchor),
      sectionsStack.leadingAnchor.constraint(equalTo: document.leadingAnchor),
      sectionsStack.trailingAnchor.constraint(equalTo: document.trailingAnchor),
      sectionsStack.topAnchor.constraint(equalTo: document.topAnchor, constant: ModernSpacing.xs),
      sectionsStack.bottomAnchor.constraint(equalTo: document.bottomAnchor, constant: -ModernSpacing.md)
    ])

    let column = NSTableColumn(identifier: .init("parameter")); column.resizingMask = .autoresizingMask
    resultsTable.addTableColumn(column); resultsTable.headerView = nil
    resultsTable.backgroundColor = .clear; resultsTable.intercellSpacing = NSSize(width: 0, height: ModernSpacing.micro)
    resultsTable.selectionHighlightStyle = .regular; resultsTable.allowsEmptySelection = true
    resultsTable.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
    resultsTable.dataSource = self; resultsTable.delegate = self
    resultsTable.target = self; resultsTable.action = #selector(chooseClickedResult)
    resultsTable.identifier = .init("settings.search.results")
    resultsTable.setAccessibilityIdentifier("settings.search.results")
    resultsTable.setAccessibilityLabel("Найденные параметры")
    resultsTable.onChoose = { [weak self] in if let self { self.chooseResult(self.resultsTable.selectedRow, focusControl: true) } }
    resultsTable.onCancel = { [weak self] in _ = self?.consumeSearchEscape() }
    resultsScroll.documentView = resultsTable
    resultsScroll.isHidden = true
    empty.font = .systemFont(ofSize: 12); empty.textColor = ModernPalette.muted
    empty.identifier = .init("settings.search.empty"); empty.setAccessibilityIdentifier("settings.search.empty")
    empty.isHidden = true

    for view in [back, searchField, sectionScroll, resultsScroll, empty] as [NSView] {
      addSubview(view); view.translatesAutoresizingMaskIntoConstraints = false
    }
    let inset = ModernSpacing.md
    NSLayoutConstraint.activate([
      back.leadingAnchor.constraint(equalTo: leadingAnchor, constant: inset),
      back.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -inset),
      back.topAnchor.constraint(equalTo: topAnchor, constant: ModernSpacing.lg),
      back.heightAnchor.constraint(equalToConstant: ModernSpacing.compactControl),
      searchField.leadingAnchor.constraint(equalTo: back.leadingAnchor),
      searchField.trailingAnchor.constraint(equalTo: back.trailingAnchor),
      searchField.topAnchor.constraint(equalTo: back.bottomAnchor, constant: ModernSpacing.lg),
      searchField.heightAnchor.constraint(equalToConstant: ModernSpacing.control),
      sectionScroll.leadingAnchor.constraint(equalTo: back.leadingAnchor),
      sectionScroll.trailingAnchor.constraint(equalTo: back.trailingAnchor),
      sectionScroll.topAnchor.constraint(equalTo: searchField.bottomAnchor, constant: ModernSpacing.md),
      sectionScroll.bottomAnchor.constraint(equalTo: bottomAnchor),
      resultsScroll.leadingAnchor.constraint(equalTo: sectionScroll.leadingAnchor),
      resultsScroll.trailingAnchor.constraint(equalTo: sectionScroll.trailingAnchor),
      resultsScroll.topAnchor.constraint(equalTo: sectionScroll.topAnchor),
      resultsScroll.bottomAnchor.constraint(equalTo: sectionScroll.bottomAnchor),
      empty.leadingAnchor.constraint(equalTo: sectionScroll.leadingAnchor, constant: ModernSpacing.sm),
      empty.trailingAnchor.constraint(equalTo: sectionScroll.trailingAnchor, constant: -ModernSpacing.sm),
      empty.topAnchor.constraint(equalTo: sectionScroll.topAnchor, constant: ModernSpacing.md)
    ])
    buildSections()
  }
  required init?(coder: NSCoder) { nil }
  override func layout() {
    super.layout()
    if !positionedInitialSidebar, window != nil, sectionScroll.bounds.height > 0 {
      positionedInitialSidebar = true
      sectionScroll.contentView.scroll(to: .zero)
      sectionScroll.reflectScrolledClipView(sectionScroll.contentView)
    }
  }

  func setSections(_ descriptors: [SettingsSectionDescriptor]) {
    sections = descriptors
    buildSections()
  }

  private func buildSections() {
    for view in sectionsStack.arrangedSubviews { sectionsStack.removeArrangedSubview(view); view.removeFromSuperview() }
    sectionButtons.removeAll(); groupLabels.removeAll()
    func add(_ view: NSView) {
      sectionsStack.addArrangedSubview(view)
      view.widthAnchor.constraint(equalTo: sectionsStack.widthAnchor).isActive = true
    }
    func group(_ title: String) {
      if let previous = sectionsStack.arrangedSubviews.last { sectionsStack.setCustomSpacing(ModernSpacing.lg, after: previous) }
      let label = NSTextField(labelWithString: title)
      label.font = .systemFont(ofSize: 12, weight: .medium); label.textColor = ModernPalette.muted
      groupLabels.append(label)
      let row = NSView(); label.translatesAutoresizingMaskIntoConstraints = false; row.addSubview(label)
      NSLayoutConstraint.activate([
        label.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: ModernSpacing.sm),
        label.trailingAnchor.constraint(lessThanOrEqualTo: row.trailingAnchor),
        label.topAnchor.constraint(equalTo: row.topAnchor), label.bottomAnchor.constraint(equalTo: row.bottomAnchor)
      ])
      add(row); sectionsStack.setCustomSpacing(ModernSpacing.xs, after: row)
    }
    if let profile = sections.first(where: { $0.id == "Профиль" }) {
      group("Профиль")
      profileButton.title = ""; configure(profileButton, descriptor: profile)
      profileButton.image = nil
      profileButton.subviews.forEach { $0.removeFromSuperview() }
      profileAvatar.imageScaling = .scaleProportionallyUpOrDown
      profileAvatar.wantsLayer = true; profileAvatar.layer?.cornerRadius = ModernSpacing.md
      profileAvatar.layer?.masksToBounds = true
      profileAvatar.widthAnchor.constraint(equalToConstant: ModernSpacing.xxl).isActive = true
      profileAvatar.heightAnchor.constraint(equalTo: profileAvatar.widthAnchor).isActive = true
      profileNameLabel.font = .systemFont(ofSize: 13, weight: .medium)
      profileNameLabel.lineBreakMode = .byTruncatingTail; profileNameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
      profileCaption.font = .systemFont(ofSize: 11); profileCaption.textColor = ModernPalette.muted
      profileCaption.lineBreakMode = .byTruncatingTail; profileCaption.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
      let labels = NSStackView(views: [profileNameLabel, profileCaption]); labels.orientation = .vertical
      labels.alignment = .leading; labels.spacing = ModernSpacing.micro
      let caption = SettingsProfileCaption(views: [profileAvatar, labels]); caption.orientation = .horizontal
      caption.alignment = .centerY; caption.spacing = ModernSpacing.sm
      caption.translatesAutoresizingMaskIntoConstraints = false; caption.setAccessibilityElement(false)
      for view in [profileAvatar, labels, profileNameLabel, profileCaption] as [NSView] { view.setAccessibilityElement(false) }
      profileButton.addSubview(caption)
      NSLayoutConstraint.activate([
        caption.leadingAnchor.constraint(equalTo: profileButton.leadingAnchor, constant: ModernSpacing.md),
        caption.trailingAnchor.constraint(equalTo: profileButton.trailingAnchor, constant: -ModernSpacing.sm),
        caption.centerYAnchor.constraint(equalTo: profileButton.centerYAnchor),
        profileButton.heightAnchor.constraint(equalToConstant: ModernSpacing.control + ModernSpacing.md)
      ])
      add(profileButton)
    }
    var previousGroup: String?
    for descriptor in sections where descriptor.id != "Профиль" {
      if previousGroup != descriptor.group { group(descriptor.group); previousGroup = descriptor.group }
      let button = ModernButton(title: descriptor.title, target: nil, action: nil)
      configure(button, descriptor: descriptor)
      button.image = NSImage(systemSymbolName: descriptor.symbol, accessibilityDescription: nil)?
        .withSymbolConfiguration(.init(pointSize: 14, weight: .regular))
      button.heightAnchor.constraint(equalToConstant: ModernSpacing.control).isActive = true
      add(button)
    }
    selectSection(selectedSectionID)
    refreshStyle()
  }

  private func configure(_ button: ModernButton, descriptor: SettingsSectionDescriptor) {
    button.role = .plain; button.font = .systemFont(ofSize: 13, weight: .regular)
    button.alignment = .left; button.isBordered = false; button.imagePosition = .imageLeading
    button.showsSelection = true; button.usesNeutralSelection = true
    button.setButtonType(.pushOnPushOff)
    button.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    button.identifier = .init("settings.section." + descriptor.id)
    button.setAccessibilityIdentifier("settings.section." + descriptor.id)
    button.setAccessibilityLabel(descriptor.title); button.toolTip = descriptor.title
    button.target = self; button.action = #selector(chooseSection(_:))
    sectionButtons[descriptor.id] = button
  }

  func setProfile(name: String?, avatar: NSImage?, canCreate: Bool) {
    let nameText = name ?? (canCreate ? "Локальный профиль" : "Профиль недоступен")
    profileNameLabel.stringValue = nameText
    profileNameLabel.toolTip = nameText
    profileAvatar.image = avatar ?? NSImage(systemSymbolName: name == nil ? "person.crop.circle.badge.plus" : "person.crop.circle.fill", accessibilityDescription: nil)
    profileAvatar.contentTintColor = avatar == nil ? ModernPalette.muted : nil
    profileButton.setAccessibilityLabel("Учётная запись, " + nameText)
  }

  func selectSection(_ id: String) {
    selectedSectionID = id
    for (key, button) in sectionButtons {
      button.state = key == id ? .on : .off
      button.needsDisplay = true
    }
  }

  @objc private func goBack() { _ = consumeSearchEscape(); onReturn?() }
  @objc private func chooseSection(_ sender: NSButton) {
    guard let id = sectionButtons.first(where: { $0.value === sender })?.key else { return }
    selectSection(id); onSection?(id)
  }
  func focusSearch() { window?.makeFirstResponder(searchField) }
  func focusCurrentSection() { if let button = sectionButtons[selectedSectionID] { window?.makeFirstResponder(button) } }

  /// Explicitly register actual controls/rows. Callers may provide a revealing
  /// action for a collapsed but accessible group, and an availability predicate.
  func registerParameter(sectionID: String, title: String, synonyms: [String] = [], anchor: NSView,
                         available: (() -> Bool)? = nil, prepareReveal: (() -> Void)? = nil) {
    guard let section = sections.first(where: { $0.id == sectionID }) else { return }
    parameters.append(.init(id: parameters.count, sectionID: sectionID, sectionTitle: section.title,
      title: title, synonyms: synonyms, anchor: anchor, available: available, prepareReveal: prepareReveal))
  }

  /// A real action outside the settings pages (for example the layout
  /// manager). It keeps the matching command searchable without introducing
  /// a dummy category, hidden form, or an inaccessible view anchor.
  func registerCommand(sectionTitle: String, title: String, synonyms: [String] = [],
                       available: (() -> Bool)? = nil, perform: @escaping () -> Bool) {
    parameters.append(.init(id: parameters.count, sectionID: "command", sectionTitle: sectionTitle,
      title: title, synonyms: synonyms, anchor: nil, available: available, prepareReveal: nil,
      performCommand: perform))
  }

  private func normalized(_ value: String) -> String {
    value.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "ru_RU"))
      .components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }.joined(separator: " ")
  }
  func matchingParameters(for query: String) -> [SettingsSearchResult] {
    let clean = normalized(query)
    let tokens = clean.split(separator: " ").map(String.init)
    guard !tokens.isEmpty else { return [] }
    return parameters.compactMap { parameter -> (SettingsSearchResult, Int)? in
      guard parameter.isAvailable else { return nil }
      let title = normalized(parameter.title)
      let aliases = normalized(parameter.synonyms.joined(separator: " "))
      let section = sections.first(where: { $0.id == parameter.sectionID })
      let categories = normalized(([parameter.sectionTitle] + (section?.keywords ?? [])).joined(separator: " "))
      var score = title == clean ? 100 : (title.hasPrefix(clean) ? 30 : 0)
      for token in tokens {
        if title.contains(token) { score += 12 }
        else if aliases.contains(token) { score += 8 }
        else if categories.contains(token) { score += 3 }
        else { return nil }
      }
      return (parameter, score)
    }.sorted { lhs, rhs in lhs.1 == rhs.1 ? lhs.0.id < rhs.0.id : lhs.1 > rhs.1 }.map { $0.0 }
  }

  @objc private func queryChanged() { updateResults() }
  func controlTextDidChange(_ notification: Notification) { updateResults() }
  func updateResults(keepSelection: Bool = false) {
    let query = searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
    let selected = keepSelection && searchResults.indices.contains(resultsTable.selectedRow) ? searchResults[resultsTable.selectedRow].id : nil
    let searching = !query.isEmpty
    searchResults = searching ? matchingParameters(for: query) : []
    sectionScroll.isHidden = searching
    resultsScroll.isHidden = !searching || searchResults.isEmpty
    empty.isHidden = !searching || !searchResults.isEmpty
    resultsTable.reloadData()
    if !searchResults.isEmpty {
      let row = selected.flatMap { id in searchResults.firstIndex(where: { $0.id == id }) } ?? 0
      selectResult(row)
    }
    window?.recalculateKeyViewLoop()
  }

  @discardableResult func consumeSearchEscape() -> Bool {
    guard !searchField.stringValue.isEmpty else { return false }
    clearQuery()
    updateResults()
    focusSearch()
    return true
  }
  private func clearQuery() {
    searchField.stringValue = ""
    if let editor = searchField.currentEditor() as? NSTextView {
      editor.string = ""; editor.setSelectedRange(NSRange(location: 0, length: 0))
    }
  }
  private func selectResult(_ row: Int) {
    guard searchResults.indices.contains(row) else { return }
    resultsTable.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
    resultsTable.scrollRowToVisible(row)
  }
  func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
    switch NSStringFromSelector(selector) {
    case "moveUp:": selectResult(max(0, resultsTable.selectedRow - 1)); return !searchResults.isEmpty
    case "moveDown:": selectResult(min(searchResults.count - 1, resultsTable.selectedRow + 1)); return !searchResults.isEmpty
    case "insertNewline:":
      guard !searchField.stringValue.isEmpty else { return false }
      chooseResult(resultsTable.selectedRow, focusControl: true); return true
    case "cancelOperation:": return consumeSearchEscape()
    default: return false
    }
  }
  @objc private func chooseClickedResult() {
    chooseResult(resultsTable.clickedRow >= 0 ? resultsTable.clickedRow : resultsTable.selectedRow)
  }
  private func chooseResult(_ row: Int, focusControl: Bool = false) {
    guard searchResults.indices.contains(row) else { return }
    let result = searchResults[row]
    guard result.isAvailable, onResult?(result) == true else { updateResults(keepSelection: true); return }
    lastRevealedParameter = result
    clearQuery(); updateResults()
    if result.performCommand == nil {
      selectSection(result.sectionID)
      if let button = sectionButtons[result.sectionID] { button.scrollToVisible(button.bounds) }
    }
    if focusControl, let anchor = result.anchor {
      // The keyboard may continue directly into the actual enabled setting
      // control after locating it; never trigger that control's action here.
      func firstFocusable(_ view: NSView) -> NSControl? {
        guard !view.isHidden else { return nil }
        if let field = view as? NSTextField, !field.isEditable && !field.isSelectable { return nil }
        if let control = view as? NSControl, control.isEnabled, control.acceptsFirstResponder { return control }
        return view.subviews.lazy.compactMap(firstFocusable).first
      }
      if let control = firstFocusable(anchor) { window?.makeFirstResponder(control) }
    }
  }
  @discardableResult func reveal(_ result: SettingsSearchResult, in tabs: NSTabView) -> Bool {
    guard result.isAvailable else { return false }
    if let command = result.performCommand { return command() }
    guard let anchor = result.anchor,
      let item = tabs.tabViewItems.first(where: { ($0.identifier as? String) == result.sectionID }),
      let page = item.view as? SettingsPageScrollView else { return false }
    tabs.selectTabViewItem(item)
    result.prepareReveal?()
    tabs.layoutSubtreeIfNeeded()
    return page.reveal(anchor, highlight: true)
  }

  func numberOfRows(in tableView: NSTableView) -> Int { searchResults.count }
  func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
    guard searchResults.indices.contains(row) else { return 44 }
    let width = max(120, tableView.bounds.width - ModernSpacing.sm * 2)
    let titleSize = (searchResults[row].title as NSString).boundingRect(with: NSSize(width: width, height: 1000),
      options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: NSFont.systemFont(ofSize: 13)], context: nil)
    return max(44, ceil(titleSize.height) + ModernSpacing.sm * 2 + ModernSpacing.lg)
  }
  func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { SettingsSearchRow() }
  func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
    guard searchResults.indices.contains(row) else { return nil }
    let result = searchResults[row]
    let cell = NSTableCellView()
    let title = NSTextField(wrappingLabelWithString: result.title); title.font = .systemFont(ofSize: 13)
    title.textColor = ModernPalette.text
    let category = NSTextField(labelWithString: result.sectionTitle); category.font = .systemFont(ofSize: 11)
    category.textColor = ModernPalette.muted; category.lineBreakMode = .byTruncatingTail
    let stack = NSStackView(views: [title, category]); stack.orientation = .vertical
    stack.alignment = .leading; stack.spacing = ModernSpacing.micro
    stack.translatesAutoresizingMaskIntoConstraints = false; cell.addSubview(stack)
    for label in [title, category] { label.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true }
    NSLayoutConstraint.activate([
      stack.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: ModernSpacing.sm),
      stack.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -ModernSpacing.sm),
      stack.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
      stack.topAnchor.constraint(greaterThanOrEqualTo: cell.topAnchor, constant: ModernSpacing.xs),
      stack.bottomAnchor.constraint(lessThanOrEqualTo: cell.bottomAnchor, constant: -ModernSpacing.xs)
    ])
    cell.identifier = .init("settings.search.result.\(result.id)")
    cell.setAccessibilityIdentifier("settings.search.result.\(result.id)")
    cell.setAccessibilityLabel(result.title + ", " + result.sectionTitle)
    return cell
  }

  func refreshStyle() {
    layer?.backgroundColor = ModernPalette.surface.cgColor
    searchField.backgroundColor = ModernPalette.surface; searchField.textColor = ModernPalette.text
    searchField.placeholderAttributedString = NSAttributedString(string:"Поиск настроек",attributes:[.foregroundColor:ModernPalette.muted,.font:NSFont.systemFont(ofSize:12)])
    if let fieldEditor=searchField.currentEditor() as? NSTextView { fieldEditor.textColor=ModernPalette.text;fieldEditor.insertionPointColor=ModernPalette.text }
    groupLabels.forEach { $0.textColor = ModernPalette.muted }
    profileNameLabel.textColor = ModernPalette.text; profileCaption.textColor = ModernPalette.muted
    empty.textColor = ModernPalette.muted
    selectSection(selectedSectionID)
    if !searchField.stringValue.isEmpty { updateResults(keepSelection: true) }
    needsDisplay = true
  }
}
