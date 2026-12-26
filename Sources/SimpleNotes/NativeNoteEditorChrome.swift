import Cocoa
import WebKit

struct MapReadingPosition {
  var y: Double = 0
  var path: [Int] = []
  var character: Int? = nil
  var offset: Double = 0
  var json: String {
    var values: [String: Any] = ["y": y, "path": path, "offset": offset]
    if let character { values["character"] = character }
    guard let data = try? JSONSerialization.data(withJSONObject: values) else { return "null" }
    return String(decoding: data, as: UTF8.self)
  }
}

struct MapNavigationEntry {
  var id: UUID?
  var path: URL
  var fileIdentity: NSObject?
  let reading: Bool
  let selection: NSRange
  let editorAnchor: NotesApp.EditorScrollAnchor?
  let editorOrigin: NSPoint
  let readingPosition: MapReadingPosition
}

struct MapHistoryKnownWrite {
  let source: URL
  let destination: URL
  let previousIdentity: NSObject
  let newIdentity: NSObject
  let id: UUID?

  func apply(to entry: MapNavigationEntry) -> MapNavigationEntry {
    guard entry.path == source, let identity = entry.fileIdentity,
      identity.isEqual(previousIdentity) else { return entry }
    var next = entry
    next.path = destination; next.fileIdentity = newIdentity
    if next.id == nil { next.id = id }
    return next
  }
}

final class MapReadingPositionHandler: NSObject, WKScriptMessageHandler {
  weak var owner: NotesApp?
  init(owner: NotesApp) { self.owner = owner }
  func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
    guard let owner, message.webView === owner.preview, message.frameInfo.isMainFrame,
      let body = message.body as? [String: Any], let identity = body["identity"] as? String,
      identity == owner.currentURL?.standardizedFileURL.path, let number = body["y"] as? NSNumber,
      number.doubleValue.isFinite else { return }
    let offset = (body["offset"] as? NSNumber)?.doubleValue ?? 0
    let path = (body["path"] as? [Int] ?? []).prefix(100).filter { $0 >= 0 }
    owner.previewReadingPositions[identity] = MapReadingPosition(y: max(0, number.doubleValue),
      path: Array(path), character: (body["character"] as? Int).flatMap { $0 >= 0 ? $0 : nil },
      offset: offset.isFinite ? offset : 0)
  }
}

extension NotesApp {
  /// One action for the visible signed Reading control, mini window and menu.
  /// The existing editor and WKWebView own their content; no duplicate note.
  @objc func toggleNoteReading() {
    let reading = mode.selectedSegment == 1 && floatingWorkspace?.canvasBoard == nil
    setNoteReading(!reading)
  }

  func setNoteReading(_ reading: Bool) {
    guard currentDocumentKind != .board, floatingWorkspace?.isEmptyDocumentScopeVisible != true else {
      floatingWorkspace?.canvasBoard?.focusCanvas()
      return
    }
    if isHomeVisible { showWorkArea() }
    if readingFocus.isActive {
      if reading { return }
      leaveReadingFocus()
    }
    if floatingWorkspace?.isStandardPlanningVisible == true { floatingWorkspace?.recordActiveNote() }
    if floatingWorkspace?.canvasBoard != nil { floatingWorkspace?.showRegularNote() }
    let targetMode = reading ? 1 : 0
    if mode.selectedSegment != targetMode { mode.selectedSegment = targetMode }
    changeMode()
    let responder: NSView = reading ? ((preview as NSView?) ?? previewContainer) : editor
    (responder.window ?? window)?.makeFirstResponder(responder)
  }

  func configureNoteReadingControl(_ button: ModernButton, identifier: String) {
    button.target = self
    button.action = #selector(toggleNoteReading)
    button.configureCompactCommand()
    button.focusRingType = .default
    button.setAccessibilityIdentifier(identifier)
    updateNoteReadingControl(button)
  }

  func updateNoteReadingControl(_ button: ModernButton) {
    let reading = mode.selectedSegment == 1 && floatingWorkspace?.canvasBoard == nil
    let title = reading ? "Редактировать" : "Чтение"
    button.title = title
    button.image = NSImage(systemSymbolName: reading ? "square.and.pencil" : "book", accessibilityDescription: nil)
    button.setAccessibilityLabel(title)
    let binding = noteActions.first { $0.id == (reading ? "editor" : "preview") }
      .map { actionBinding($0).0.isEmpty ? "" : " · " + bindingLabel($0) } ?? ""
    button.toolTip = title + binding
    button.invalidateIntrinsicContentSize()
    button.needsDisplay = true
  }

  func updateQuickReadingButton() { updateNoteReadingControl(quickReadingButton) }
}

extension NotesApp {
  /// No identity allocation simply to display a map or remember a transition.
  func currentMapDocumentID() -> UUID? {
    guard let url = currentURL, NoteLinkIdentity.containedRegularNote(url, root: root),
      let raw = try? String(contentsOf: url, encoding: .utf8),
      let id = try? NoteLinkIdentity.read(from: raw),
      noteLinkGraph?.ambiguousIDs.contains(id) != true else { return nil }
    return id
  }

  func mapNavigationEntry() -> MapNavigationEntry? {
    guard let path = currentURL else { return nil }
    return MapNavigationEntry(id: currentMapDocumentID(), path: path.standardizedFileURL,
      fileIdentity: (try? path.resourceValues(forKeys: [.fileResourceIdentifierKey]))?.fileResourceIdentifier as? NSObject,
      reading: mode.selectedSegment == 1, selection: editor.selectedRange(),
      editorAnchor: captureEditorScrollAnchor(), editorOrigin: editorScroll.contentView.bounds.origin,
      readingPosition: previewReadingPositions[path.standardizedFileURL.path] ?? .init())
  }

  @discardableResult func openGraphDocument(_ id: UUID, library: URL) -> Bool {
    guard root == library, !isMapNavigation else { return false }
    guard floatingWorkspace?.returnFromPersonalProfile(restoreFocus: false) != false else { return false }
    mapNavigationControlsEnabled = true
    let previous = mapNavigationEntry()
    let reading = mode.selectedSegment == 1
    isMapNavigation = true
    defer { isMapNavigation = false; floatingWorkspace?.syncBottomMap() }
    guard openMaterialNote(id, library: library) else { return false }
    if let previous, previous.path != currentURL?.standardizedFileURL {
      recordMapTransition(from: previous)
      if currentDocumentKind != .board { setNoteReading(reading) }
    }
    return true
  }

  private func updatedMapEntry(_ entry: MapNavigationEntry) -> MapNavigationEntry {
    lastMapHistoryKnownWrite?.apply(to: entry) ?? entry
  }

  /// A successful application-owned atomic replace can legitimately change
  /// inode and title. Update only history entries matching the exact old file
  /// identity; do not make a similar external replacement trusted.
  func remapMapHistoryAfterKnownWrite(from source: URL, to destination: URL,
    previousIdentity: NSObject?, id: UUID?) {
    guard let previousIdentity,
      let newIdentity = (try? destination.resourceValues(forKeys: [.fileResourceIdentifierKey]))?.fileResourceIdentifier as? NSObject
    else { return }
    let change = MapHistoryKnownWrite(source: source.standardizedFileURL,
      destination: destination.standardizedFileURL, previousIdentity: previousIdentity,
      newIdentity: newIdentity, id: id)
    lastMapHistoryKnownWrite = change
    mapBackHistory = mapBackHistory.map { change.apply(to: $0) }
    mapForwardHistory = mapForwardHistory.map { change.apply(to: $0) }
  }

  func recordMapTransition(from previous: MapNavigationEntry) {
    let previous = updatedMapEntry(previous)
    guard previous.path != currentURL?.standardizedFileURL else { return }
    mapBackHistory.append(previous)
    if mapBackHistory.count > 100 { mapBackHistory.removeFirst() }
    mapForwardHistory.removeAll()
  }

  /// A move performed by this app is known exactly; a rename observed only
  /// from the outside cannot relocate an unidentified history entry safely.
  func remapMapHistoryPaths(from source: URL, to target: URL) {
    func remap(_ entry: MapNavigationEntry) -> MapNavigationEntry {
      var next = entry
      let old = source.standardizedFileURL.path
      let path = entry.path.standardizedFileURL.path
      if path == old || path.hasPrefix(old + "/") {
        next.path = URL(fileURLWithPath: target.standardizedFileURL.path + path.dropFirst(old.count))
      }
      return next
    }
    mapBackHistory = mapBackHistory.map(remap); mapForwardHistory = mapForwardHistory.map(remap)
  }

  /// Explicitly assigning a UUID upgrades old exact-file history entries.
  func identifyMapHistoryEntry(at url: URL, id: UUID, previousFileIdentity: NSObject?) {
    func upgrade(_ entry: MapNavigationEntry) -> MapNavigationEntry {
      var next = entry
      if entry.id == nil, entry.path == url.standardizedFileURL,
        let identity = entry.fileIdentity, let previousFileIdentity,
        identity.isEqual(previousFileIdentity) { next.id = id }
      return next
    }
    mapBackHistory = mapBackHistory.map(upgrade); mapForwardHistory = mapForwardHistory.map(upgrade)
  }

  /// Use exact portable UUID or, for a note without ID, exact file identity.
  /// A supplied snapshot is freshly scanned by the calling operation; no
  /// title/path guessing and no fallback from a missing UUID.
  func resolveMapHistoryEntry(_ entry: MapNavigationEntry, freshIdentities: [UUID: URL]?) -> URL? {
    if let id = entry.id { return freshIdentities?[id] }
    guard NoteLinkIdentity.containedRegularNote(entry.path, root: root),
      let previousIdentity = entry.fileIdentity,
      let currentIdentity = (try? entry.path.resourceValues(forKeys: [.fileResourceIdentifierKey]))?.fileResourceIdentifier as? NSObject,
      previousIdentity.isEqual(currentIdentity) else { return nil }
    return entry.path
  }

  func prepareMapHistoryPresentation(_ entry: MapNavigationEntry, target: URL) {
    pendingMapReadingPosition = entry.reading ? (target.standardizedFileURL.path, entry.readingPosition) : nil
  }

  func restoreMapHistoryPresentation(_ entry: MapNavigationEntry) {
    guard currentDocumentKind != .board else { return }
    setNoteReading(entry.reading)
    if entry.reading {
      restorePendingMapReadingPosition()
    } else {
      let length = (editor.string as NSString).length
      let start = min(entry.selection.location, length)
      editor.setSelectedRange(NSRange(location: start, length: min(entry.selection.length, length - start)))
      editor.layoutSubtreeIfNeeded()
      if let anchor = entry.editorAnchor { restoreEditorScrollAnchor(anchor) }
      else {
        let clip = editorScroll.contentView
        let rect = clip.constrainBoundsRect(NSRect(origin: entry.editorOrigin, size: clip.bounds.size))
        clip.scroll(to: rect.origin); editorScroll.reflectScrolledClipView(clip)
      }
    }
  }

  @objc func mapNavigateBack() { navigateMapHistory(back: true) }
  @objc func mapNavigateForward() { navigateMapHistory(back: false) }
  private func navigateMapHistory(back: Bool) {
    guard !isMapNavigation, let entry = (back ? mapBackHistory.last : mapForwardHistory.last),
      let outgoing = mapNavigationEntry() else { return }
    let fresh = entry.id != nil ? (try? freshMaterialIdentities(library: root)) : nil
    guard let target = resolveMapHistoryEntry(entry, freshIdentities: fresh) else {
      status.stringValue = "Заметка в истории недоступна"; return
    }
    isMapNavigation = true
    defer { isMapNavigation = false; floatingWorkspace?.syncBottomMap() }
    prepareMapHistoryPresentation(entry, target: target)
    openNote(target)
    guard currentURL?.standardizedFileURL == target.standardizedFileURL else {
      pendingMapReadingPosition = nil; return
    }
    if back {
      mapBackHistory.removeLast(); mapForwardHistory.append(updatedMapEntry(outgoing))
    } else {
      mapForwardHistory.removeLast(); mapBackHistory.append(updatedMapEntry(outgoing))
    }
    restoreMapHistoryPresentation(entry)
  }

  @objc func toggleBottomMap() { floatingWorkspace?.toggleBottomMap() }
}

private final class QuickLibraryResultsTable: NSTableView {
  var onChoose: (() -> Void)?
  var onCancel: (() -> Void)?
  override func keyDown(with event: NSEvent) {
    if event.keyCode == 53 { onCancel?(); return }
    if event.keyCode == 36 || event.keyCode == 76 { onChoose?(); return }
    super.keyDown(with: event)
  }
}

/// A transient native document chooser. Its results reference the existing
/// index; showing/cancelling it never opens the library, runs applySearch(),
/// changes its scope, or reloads the document / reading viewport.
final class WorkspaceQuickLibrarySearch: NSObject, NSSearchFieldDelegate,
  NSTableViewDataSource, NSTableViewDelegate {
  private struct Match { let url: URL; let path: String; let snippet: String }
  private unowned let app: NotesApp
  private let library: URL
  private let hostWindow: NSWindow
  private let panel: NSPanel
  private let search = NSSearchField()
  private let table = QuickLibraryResultsTable()
  private let empty = NSTextField(labelWithString: "")
  private var matches: [Match] = []
  private weak var previousResponder: NSResponder?
  private weak var previousField: NSTextField?
  private var previousRange: NSRange?
  private var accepted: URL?
  private var invalidated = false

  init(app: NotesApp, host: NSWindow? = nil, initialQuery: String = "") {
    self.app = app; library = app.root.standardizedFileURL; hostWindow = host ?? app.window
    // Command palette: give results room without taking over a compact window.
    let size = NSSize(width: min(680, max(260, hostWindow.frame.width - 48)), height: min(420, max(210, hostWindow.frame.height - 100)))
    panel = NSPanel(contentRect: NSRect(origin: .zero, size: size),
      styleMask: [.titled], backing: .buffered, defer: false)
    super.init()
    panel.title = "Поиск по всем заметкам"; panel.isReleasedWhenClosed = false
    panel.identifier = .init("quickLibrarySearchPanel")
    panel.isFloatingPanel = false; panel.hidesOnDeactivate = false
    panel.sharingType = hostWindow.sharingType; panel.appearance = hostWindow.effectiveAppearance
    let body = NSView(frame: NSRect(origin: .zero, size: size))
    body.wantsLayer = true; body.layer?.backgroundColor = ModernPalette.surface.cgColor
    panel.contentView = body
    search.placeholderString = "Поиск по всем заметкам"
    search.stringValue = initialQuery
    search.sendsSearchStringImmediately = true; search.delegate = self
    search.setAccessibilityLabel("Поиск по всем заметкам")
    search.identifier = .init("quickLibrarySearchField"); search.setAccessibilityIdentifier("quickLibrarySearchField")
    let col = NSTableColumn(identifier: .init("indexedNote")); col.resizingMask = .autoresizingMask
    table.addTableColumn(col); table.headerView = nil; table.rowHeight = 42
    table.intercellSpacing = NSSize(width: 0, height: 2); table.backgroundColor = .clear
    table.identifier = .init("quickLibrarySearchResults"); table.setAccessibilityIdentifier("quickLibrarySearchResults")
    table.setAccessibilityLabel("Найденные заметки"); table.allowsEmptySelection = true
    table.usesAlternatingRowBackgroundColors = false; table.allowsColumnReordering = false
    table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
    table.target = self; table.action = #selector(chooseClickedResult)
    table.onChoose = { [weak self] in if let self { self.choose(row: self.table.selectedRow) } }
    table.onCancel = { [weak self] in self?.cancel(nil) }
    table.dataSource = self; table.delegate = self
    let scroll = NSScrollView(); scroll.drawsBackground = false; scroll.borderType = .noBorder
    scroll.hasVerticalScroller = true; scroll.autohidesScrollers = true; scroll.documentView = table
    empty.textColor = .secondaryLabelColor; empty.font = .systemFont(ofSize: 13)
    for view in [search, scroll, empty] as [NSView] {
      view.translatesAutoresizingMaskIntoConstraints = false; body.addSubview(view)
    }
    NSLayoutConstraint.activate([
      search.topAnchor.constraint(equalTo: body.topAnchor, constant: ModernSpacing.panelInset),
      search.leadingAnchor.constraint(equalTo: body.leadingAnchor, constant: ModernSpacing.panelInset),
      search.trailingAnchor.constraint(equalTo: body.trailingAnchor, constant: -ModernSpacing.panelInset),
      search.heightAnchor.constraint(equalToConstant: ModernSpacing.compactControl),
      scroll.leadingAnchor.constraint(equalTo: search.leadingAnchor), scroll.trailingAnchor.constraint(equalTo: search.trailingAnchor),
      scroll.topAnchor.constraint(equalTo: search.bottomAnchor, constant: ModernSpacing.sm),
      scroll.bottomAnchor.constraint(equalTo: body.bottomAnchor, constant: -ModernSpacing.md),
      empty.centerXAnchor.constraint(equalTo: scroll.centerXAnchor), empty.centerYAnchor.constraint(equalTo: scroll.centerYAnchor)
    ])
    // Escape and Return also work when VoiceOver/Tab focuses the results.
    panel.initialFirstResponder = search
  }
  func present(onFinish: @escaping () -> Void) {
    guard hostWindow.attachedSheet == nil else { onFinish(); return }
    previousResponder = hostWindow.firstResponder
    if let editor = previousResponder as? NSTextView, editor.isFieldEditor,
      let field = editor.delegate as? NSTextField { previousField = field; previousRange = editor.selectedRange() }
    updateResults()
    hostWindow.beginSheet(panel) { [weak self] _ in
      guard let self else { onFinish(); return }
      let target = self.accepted
      self.panel.orderOut(nil)
      self.matches.removeAll(); self.table.reloadData(); self.search.stringValue = ""
      guard !self.invalidated else { onFinish(); return }
      var opened = false
      if self.app.root.standardizedFileURL == self.library, let target,
        NoteLinkIdentity.containedRegularNote(target, root: self.library) {
        if self.app.quickMode { self.app.expandQuickNote() }
        self.app.openNote(target)
        opened = self.app.currentURL?.standardizedFileURL == target.standardizedFileURL
        // A successful selection outside the current folder/filter should be
        // visible in the library. Cancellation never changes that context.
        if opened, let navigation = self.app.nativeLibraryNavigation,
           self.app.findNode(target, in: self.app.tree) == nil || !self.app.searchQuery.isEmpty {
          navigation.selectScope(self.app.currentDocumentKind == .board ? .boards : .all)
          self.app.synchronizeLibrarySelection()
        }
        if opened {
          if let canvas = self.app.floatingWorkspace?.canvasBoard, !canvas.isHidden { canvas.focusCanvas() }
          else if self.app.mode.selectedSegment == 1, let preview = self.app.preview { preview.window?.makeFirstResponder(preview) }
          else { self.app.editor.window?.makeFirstResponder(self.app.editor) }
        }
      }
      if !opened {
        if let field = self.previousField, field.window === self.hostWindow {
          self.hostWindow.makeFirstResponder(field)
          if let range = self.previousRange, let editor = field.currentEditor() as? NSTextView,
            NSMaxRange(range) <= (editor.string as NSString).length { editor.setSelectedRange(range) }
        } else if let responder = self.previousResponder, (responder as? NSView)?.window === self.hostWindow {
          self.hostWindow.makeFirstResponder(responder)
        }
      }
      onFinish()
    }
    panel.makeFirstResponder(search)
  }
  func reloadVisibleIndex() { if panel.sheetParent != nil { updateResults(keepSelection: true) } }
  private func updateResults(keepSelection: Bool = false) {
    let selectedURL = keepSelection && matches.indices.contains(table.selectedRow) ? matches[table.selectedRow].url : nil
    guard app.root.standardizedFileURL == library else { invalidatePresentation(); return }
    let input = search.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
    let favoriteQuery = input.lowercased() == "is:favorite"
    let favorites: Set<String>? = favoriteQuery ? Set(app.favoritePaths) : nil
    let query = favoriteQuery ? "" : input
    var rows: [Match] = []
    func visit(_ nodes: [NoteNode]) {
      for node in nodes {
        if node.isFolder { visit(node.children); continue }
        guard let snippet = app.indexedSearchMatch(node, query: query, favorites: favorites) else { continue }
        rows.append(.init(url: node.url, path: app.relativePath(node.url), snippet: snippet))
      }
    }
    visit(app.allNotes)
    matches = rows
    table.reloadData()
    if !rows.isEmpty {
      let selected = selectedURL.flatMap { url in rows.firstIndex { $0.url == url } } ?? 0
      table.selectRowIndexes(IndexSet(integer: selected), byExtendingSelection: false)
      table.scrollRowToVisible(selected)
    }
    empty.stringValue = app.indexQueue.operationCount > 0 ? "Чтение библиотеки…" : (input.isEmpty ? "В библиотеке пока нет заметок" : "Ничего не найдено")
    empty.isHidden = !rows.isEmpty
  }
  func numberOfRows(in tableView: NSTableView) -> Int { matches.count }
  func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
    guard matches.indices.contains(row) else { return nil }
    let match = matches[row], id = NSUserInterfaceItemIdentifier("indexedNoteResult")
    let cell: NSTableCellView
    if let recycled = tableView.makeView(withIdentifier: id, owner: self) as? NSTableCellView { cell = recycled }
    else {
      cell = NSTableCellView(); cell.identifier = id
      let title = NSTextField(labelWithString: ""), detail = NSTextField(labelWithString: "")
      title.font = .systemFont(ofSize: 13, weight: .medium); detail.font = .systemFont(ofSize: 11)
      title.tag = 11; detail.tag = 12; detail.textColor = .secondaryLabelColor
      let stack = NSStackView(views: [title, detail]); stack.orientation = .vertical
      stack.alignment = .leading; stack.spacing = ModernSpacing.micro
      stack.translatesAutoresizingMaskIntoConstraints = false; cell.addSubview(stack)
      for field in [title, detail] { field.lineBreakMode = .byTruncatingTail; field.maximumNumberOfLines = 1 }
      NSLayoutConstraint.activate([
        stack.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: ModernSpacing.sm),
        stack.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -ModernSpacing.sm),
        stack.centerYAnchor.constraint(equalTo: cell.centerYAnchor)
      ])
    }
    (cell.viewWithTag(11) as? NSTextField)?.stringValue = match.url.deletingPathExtension().lastPathComponent
    (cell.viewWithTag(12) as? NSTextField)?.stringValue = match.snippet.isEmpty ? match.path : match.snippet
    cell.toolTip = match.path; return cell
  }
  func controlTextDidChange(_ obj: Notification) { updateResults() }
  func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
    switch commandSelector {
    case #selector(NSResponder.moveDown(_:)), #selector(NSResponder.moveUp(_:)):
      guard !matches.isEmpty else { return true }
      let next = min(matches.count - 1, max(0, table.selectedRow + (commandSelector == #selector(NSResponder.moveDown(_:)) ? 1 : -1)))
      table.selectRowIndexes(IndexSet(integer: next), byExtendingSelection: false); table.scrollRowToVisible(next)
      return true
    case #selector(NSResponder.insertNewline(_:)): choose(row: table.selectedRow); return true
    case #selector(NSResponder.cancelOperation(_:)): cancel(nil); return true
    default: return false
    }
  }
  @objc private func chooseClickedResult() { choose(row: table.clickedRow) }
  private func choose(row: Int) {
    guard matches.indices.contains(row), panel.sheetParent != nil else { return }
    accepted = matches[row].url; hostWindow.endSheet(panel)
  }
  func owns(_ sheet: NSWindow?) -> Bool { sheet === panel }
  func invalidatePresentation() {
    // A lock or library switch must never restore the old first responder or
    // deliver an already selected result after sheet dismissal.
    invalidated = true; matches.removeAll(); table.reloadData(); search.stringValue = ""
    previousResponder = nil; previousField = nil; cancel(nil); panel.orderOut(nil)
  }
  @objc func cancel(_ sender: Any?) {
    accepted = nil
    if let parent = panel.sheetParent { parent.endSheet(panel, returnCode: .cancel) }
  }
}
