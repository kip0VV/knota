import Cocoa

/// A compact command surface for the existing persisted named layouts. It
/// owns no layout data and never modifies a note, map, or library by itself.
@MainActor
final class WorkspaceLayoutsManager: NSWindowController, NSTableViewDataSource, NSTableViewDelegate {
  struct Actions {
    let save: () -> Void
    let apply: (String) -> Bool
    let rename: (String) -> Void
    let remove: (String) -> Void
    let reset: () -> Bool
    let retry: () -> Void
  }

  private let actions: Actions
  private let table = WorkspaceLayoutsTable()
  private let scroll = OverlayThumbScrollView()
  private let feedback = NSStackView()
  private let status = NSTextField(wrappingLabelWithString: "")
  private let retryButton = ModernButton(title: "Повторить чтение", target: nil, action: nil)
  private let saveButton = ModernButton(title: "Сохранить текущую…", target: nil, action: nil)
  private let resetButton = ModernButton(title: "Вернуть стандартное расположение", target: nil, action: nil)
  private var names: [String] = []
  private var readFailed = false

  init(owner: NSWindow, actions: Actions) {
    self.actions = actions
    let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 470, height: 320),
      styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
    panel.title = "Расположение панелей"
    panel.identifier = .init("workspaceLayoutManager")
    panel.isReleasedWhenClosed = false; panel.isRestorable = false
    panel.isFloatingPanel = false; panel.hidesOnDeactivate = false
    panel.minSize = NSSize(width: 440, height: 240)
    panel.sharingType = owner.sharingType
    super.init(window: panel)

    let body = NSView()
    body.identifier = .init("workspace.layouts.root")
    body.setAccessibilityIdentifier("workspace.layouts.root")
    body.wantsLayer = true; panel.contentView = body
    table.identifier = .init("workspace.layouts.list")
    table.setAccessibilityIdentifier("workspace.layouts.list")
    table.setAccessibilityLabel("Сохранённые раскладки")
    table.headerView = nil; table.rowHeight = 38
    table.intercellSpacing = NSSize(width: 0, height: ModernSpacing.micro)
    table.allowsMultipleSelection = false; table.allowsEmptySelection = true
    table.selectionHighlightStyle = .regular
    table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
    let column = NSTableColumn(identifier: .init("workspace.layout.name")); column.resizingMask = .autoresizingMask
    table.addTableColumn(column); table.delegate = self; table.dataSource = self
    table.target = self; table.doubleAction = #selector(applySelected)
    table.onChoose = { [weak self] in self?.applySelected() }
    table.onContext = { [weak self] row in self?.contextMenu(for: row) }
    scroll.drawsBackground = false; scroll.borderType = .noBorder
    scroll.installOverlayThumb()
    scroll.documentView = table

    status.font = .systemFont(ofSize: 13); status.alignment = .center
    status.setAccessibilityIdentifier("workspace.layouts.empty")
    retryButton.target = self; retryButton.action = #selector(retry)
    retryButton.role = .secondary; retryButton.setAccessibilityIdentifier("workspace.layouts.retry")
    feedback.orientation = .vertical; feedback.alignment = .centerX; feedback.spacing = ModernSpacing.sm
    feedback.addArrangedSubview(status); feedback.addArrangedSubview(retryButton)
    status.widthAnchor.constraint(equalTo: feedback.widthAnchor).isActive = true

    saveButton.target = self; saveButton.action = #selector(save)
    saveButton.role = .primary; saveButton.setAccessibilityIdentifier("workspace.layouts.save")
    resetButton.target = self; resetButton.action = #selector(reset)
    resetButton.role = .secondary; resetButton.setAccessibilityIdentifier("workspace.layouts.reset")
    resetButton.setAccessibilityLabel("Вернуть стандартное расположение")
    resetButton.toolTip = "Вернуть стандартное расположение"
    let footer = NSStackView(views: [saveButton, NSView(), resetButton])
    footer.orientation = .horizontal; footer.alignment = .centerY; footer.spacing = ModernSpacing.sm
    for view in [scroll, feedback, footer] as [NSView] {
      body.addSubview(view); view.translatesAutoresizingMaskIntoConstraints = false
    }
    let inset = ModernSpacing.lg
    NSLayoutConstraint.activate([
      footer.leadingAnchor.constraint(equalTo: body.leadingAnchor, constant: inset),
      footer.trailingAnchor.constraint(equalTo: body.trailingAnchor, constant: -inset),
      footer.bottomAnchor.constraint(equalTo: body.bottomAnchor, constant: -inset),
      scroll.leadingAnchor.constraint(equalTo: body.leadingAnchor, constant: inset),
      scroll.trailingAnchor.constraint(equalTo: body.trailingAnchor, constant: -inset),
      scroll.topAnchor.constraint(equalTo: body.topAnchor, constant: inset),
      scroll.bottomAnchor.constraint(equalTo: footer.topAnchor, constant: -ModernSpacing.md),
      feedback.leadingAnchor.constraint(equalTo: scroll.leadingAnchor, constant: ModernSpacing.sm),
      feedback.trailingAnchor.constraint(equalTo: scroll.trailingAnchor, constant: -ModernSpacing.sm),
      feedback.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
      feedback.topAnchor.constraint(greaterThanOrEqualTo: scroll.topAnchor),
      feedback.bottomAnchor.constraint(lessThanOrEqualTo: scroll.bottomAnchor)
    ])
    panel.center()
    refreshStyle()
  }
  required init?(coder: NSCoder) { nil }

  func present() {
    showWindow(nil)
    window?.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
  }

  func update(names: [String], readFailed: Bool, selected preferred: String? = nil) {
    let previous = preferred ?? (self.names.indices.contains(table.selectedRow) ? self.names[table.selectedRow] : nil)
    self.names = names; self.readFailed = readFailed
    let hasRows = !readFailed && !names.isEmpty
    scroll.isHidden = !hasRows; feedback.isHidden = hasRows
    retryButton.isHidden = !readFailed
    // Empty is a normal creation state; do not show disabled Apply/Rename/
    // Delete controls. Corrupt source is visibly different and never writable.
    saveButton.isHidden = readFailed
    status.stringValue = readFailed ? "Не удалось прочитать раскладки. Исходные данные не изменены." : "Пока нет сохранённых раскладок."
    status.setAccessibilityIdentifier(readFailed ? "workspace.layouts.error" : "workspace.layouts.empty")
    table.reloadData()
    if hasRows {
      let row = previous.flatMap { names.firstIndex(of: $0) } ?? 0
      table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
      table.scrollRowToVisible(row)
    }
    refreshStyle()
    window?.recalculateKeyViewLoop()
  }
  func refreshStyle() {
    window?.appearance = NSApp.appearance
    window?.backgroundColor = ModernPalette.surface
    window?.contentView?.layer?.backgroundColor = ModernPalette.surface.cgColor
    status.textColor = readFailed ? .systemRed : ModernPalette.muted
    table.backgroundColor = ModernPalette.surface
    let selected = table.selectedRow
    table.reloadData()
    if names.indices.contains(selected), !readFailed {
      table.selectRowIndexes(IndexSet(integer: selected), byExtendingSelection: false)
    }
    table.needsDisplay = true
    [retryButton, saveButton, resetButton].forEach { $0.needsDisplay = true }
  }

  @objc private func save() { if !readFailed { actions.save() } }
  @objc private func retry() { actions.retry() }
  @objc private func reset() { if actions.reset() { close() } }
  @objc private func applySelected() {
    guard names.indices.contains(table.selectedRow), !readFailed else { return }
    if actions.apply(names[table.selectedRow]) { close() }
  }
  @objc private func applyItem(_ item: NSMenuItem) {
    guard let name = item.representedObject as? String, names.contains(name), !readFailed else { return }
    if actions.apply(name) { close() }
  }
  @objc private func renameItem(_ item: NSMenuItem) {
    guard let name = item.representedObject as? String, names.contains(name), !readFailed else { return }
    actions.rename(name)
  }
  @objc private func removeItem(_ item: NSMenuItem) {
    guard let name = item.representedObject as? String, names.contains(name), !readFailed else { return }
    actions.remove(name)
  }
  private func contextMenu(for row: Int) -> NSMenu? {
    guard !readFailed, names.indices.contains(row) else { return nil }
    table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
    let menu = NSMenu(title: "Действия с раскладкой")
    for (title, symbol, selector) in [
      ("Применить", "arrow.uturn.down", #selector(applyItem(_:))),
      ("Переименовать…", "pencil", #selector(renameItem(_:))),
      ("Удалить…", "trash", #selector(removeItem(_:)))
    ] {
      let item = NSMenuItem(title: title, action: selector, keyEquivalent: "")
      item.target = self; item.representedObject = names[row]
      item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
      menu.addItem(item)
    }
    return menu
  }
  @objc private func showRowActions(_ sender: NSButton) {
    guard let menu = contextMenu(for: sender.tag) else { return }
    ModernDropdown.present(menu: menu, anchor: sender)
  }
  func numberOfRows(in tableView: NSTableView) -> Int { readFailed ? 0 : names.count }
  func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { WorkspaceLayoutRow() }
  func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
    guard names.indices.contains(row) else { return nil }
    let cell = NSTableCellView()
    let title = NSTextField(labelWithString: names[row])
    title.font = .systemFont(ofSize: 13); title.textColor = ModernPalette.text
    title.lineBreakMode = .byTruncatingTail; title.toolTip = names[row]
    title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    let button = ModernButton.menuTrigger("Действия с раскладкой", target: self, action: #selector(showRowActions(_:)))
    button.tag = row
    button.setAccessibilityIdentifier("workspace.layouts.rowActions.\(row)")
    button.setAccessibilityLabel("Действия с раскладкой «" + names[row] + "»")
    for view in [title, button] as [NSView] { cell.addSubview(view); view.translatesAutoresizingMaskIntoConstraints = false }
    NSLayoutConstraint.activate([
      title.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: ModernSpacing.md),
      title.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
      title.trailingAnchor.constraint(equalTo: button.leadingAnchor, constant: -ModernSpacing.sm),
      button.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -ModernSpacing.sm),
      button.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
      button.widthAnchor.constraint(equalToConstant: ModernSpacing.compactControl),
      button.heightAnchor.constraint(equalToConstant: ModernSpacing.compactControl)
    ])
    cell.identifier = .init("workspace.layouts.row.\(row)")
    cell.setAccessibilityIdentifier("workspace.layouts.row.\(row)")
    cell.setAccessibilityLabel(names[row])
    return cell
  }
}

private final class WorkspaceLayoutRow: NSTableRowView {
  override func drawSelection(in dirtyRect: NSRect) {
    ModernPalette.inactiveSelection.setFill()
    NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 7, yRadius: 7).fill()
  }
}

private final class WorkspaceLayoutsTable: NSTableView {
  var onChoose: (() -> Void)?
  var onContext: ((Int) -> NSMenu?)?
  override func keyDown(with event: NSEvent) {
    switch event.keyCode {
    case 36, 76: onChoose?()
    case 53: window?.performClose(nil)
    default: super.keyDown(with: event)
    }
  }
  override func menu(for event: NSEvent) -> NSMenu? {
    let index = row(at: convert(event.locationInWindow, from: nil))
    return index >= 0 ? onContext?(index) : nil
  }
}
