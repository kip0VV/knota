import AppKit

// App-owned sheets edit a draft, never the active editor or profile. Both
// settings entry points use the same validated commit path; closing, Escape,
// Cancel and profile lock discard the draft.
@MainActor
class SettingsAppearancePickerController: NSWindowController, NSWindowDelegate {
  let body = NSStackView()
  let applyButton = ModernButton(title: "Применить", target: nil, action: nil)
  let cancelButton = ModernButton(title: "Отмена", target: nil, action: nil)
  let feedback = NSTextField(wrappingLabelWithString: "")
  var onDismiss: (() -> Void)?
  let pickerID: String
  private var finished = false

  init(id: String, title: String, size: NSSize) {
    pickerID = id
    let panel = NSPanel(contentRect: NSRect(origin: .zero, size: size),
                        styleMask: [.titled, .closable], backing: .buffered, defer: false)
    panel.title = title
    panel.identifier = .init(id)
    panel.isReleasedWhenClosed = false
    panel.sharingType = .none
    panel.appearance = NSApp.appearance
    super.init(window: panel)
    panel.delegate = self
    let root = NSView()
    root.identifier = .init(id + ".root")
    root.setAccessibilityIdentifier(id + ".root")
    root.wantsLayer = true
    root.layer?.backgroundColor = ModernPalette.canvas.cgColor
    panel.contentView = root
    body.orientation = .vertical
    body.alignment = .leading
    body.distribution = .fill
    body.spacing = ModernSpacing.md
    body.translatesAutoresizingMaskIntoConstraints = false
    root.addSubview(body)
    NSLayoutConstraint.activate([
      body.topAnchor.constraint(equalTo: root.topAnchor, constant: ModernSpacing.xl),
      body.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: ModernSpacing.xl),
      body.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -ModernSpacing.xl),
      body.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -ModernSpacing.xl)
    ])
    let heading = Self.label(title, size: 20, weight: .medium)
    append(heading, fullWidth: true)
    feedback.font = .systemFont(ofSize: 13)
    feedback.textColor = .systemRed
    feedback.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    feedback.setAccessibilityIdentifier(id + ".feedback")
    feedback.isHidden = true
    applyButton.role = .primary
    applyButton.target = self
    applyButton.action = #selector(applyDraft)
    applyButton.keyEquivalent = "\r"
    applyButton.identifier = .init(id + ".apply")
    applyButton.setAccessibilityIdentifier(id + ".apply")
    cancelButton.role = .secondary
    cancelButton.target = self
    cancelButton.action = #selector(cancelDraft)
    cancelButton.keyEquivalent = "\u{1b}"
    cancelButton.identifier = .init(id + ".cancel")
    cancelButton.setAccessibilityIdentifier(id + ".cancel")
  }
  required init?(coder: NSCoder) { nil }

  static func label(_ text: String, size: CGFloat = 13, weight: NSFont.Weight = .regular,
                    muted: Bool = false) -> NSTextField {
    let field = NSTextField(labelWithString: text)
    field.font = .systemFont(ofSize: size, weight: weight)
    field.textColor = muted ? ModernPalette.muted : ModernPalette.text
    field.lineBreakMode = .byTruncatingTail
    return field
  }
  func append(_ view: NSView, fullWidth: Bool = false) {
    body.addArrangedSubview(view)
    if fullWidth { view.widthAnchor.constraint(equalTo: body.widthAnchor).isActive = true }
  }
  func finishForm() {
    let spacer = NSView()
    spacer.setContentHuggingPriority(.init(1), for: .vertical)
    spacer.setContentCompressionResistancePriority(.init(1), for: .vertical)
    append(spacer, fullWidth: true)
    append(feedback, fullWidth: true)
    let buttonSpacer = NSView()
    buttonSpacer.setContentHuggingPriority(.init(1), for: .horizontal)
    let footer = NSStackView(views: [buttonSpacer, cancelButton, applyButton])
    footer.orientation = .horizontal; footer.alignment = .centerY; footer.spacing = ModernSpacing.sm
    append(footer, fullWidth: true)
    for button in [cancelButton, applyButton] {
      button.setContentHuggingPriority(.required, for: .horizontal)
      button.heightAnchor.constraint(greaterThanOrEqualToConstant: ModernSpacing.control).isActive = true
    }
  }
  func validationError(_ message: String?) {
    let text = message ?? ""
    feedback.stringValue = text
    feedback.isHidden = text.isEmpty
    applyButton.isEnabled = text.isEmpty
  }
  func showCommitError(_ error: Error) {
    feedback.stringValue = error.localizedDescription
    feedback.isHidden = false
    // The draft stays exactly as chosen and can be retried/cancelled.
    applyButton.isEnabled = true
  }
  /// Native Font/Color panels may still be open from another existing tool
  /// in this app. Starting the explicit Settings transaction replaces that
  /// chooser, not its persisted value. Enumerate existing windows only: do
  /// not instantiate NSColorPanel.shared or NSFontPanel.shared just to hide it.
  private func dismissLegacyAppearancePanels() {
    let existing = NSApp.windows.filter { ($0 is NSColorPanel || $0 is NSFontPanel) && $0.isVisible }
    guard !existing.isEmpty else { return }
    if existing.contains(where: { $0 is NSColorPanel }) {
      func deactivateColorWells(in view: NSView) {
        if let well = view as? NSColorWell, well.isActive { well.deactivate() }
        for child in view.subviews { deactivateColorWells(in: child) }
      }
      for window in NSApp.windows where !(window is NSColorPanel || window is NSFontPanel) {
        if let content = window.contentView { deactivateColorWells(in: content) }
      }
    }
    for panel in existing {
      panel.close()
      panel.orderOut(nil)
    }
  }
  @discardableResult func present(on owner: NSWindow) -> Bool {
    guard !finished, owner.attachedSheet == nil, NSApp.modalWindow == nil, let panel = window else { return false }
    dismissLegacyAppearancePanels()
    owner.beginSheet(panel) { [weak self] _ in self?.finishDismissal() }
    // AppKit can order a previously active auxiliary panel out lazily during
    // the sheet focus transition. Recheck only during this transaction; future
    // board color commands remain entirely unchanged.
    dismissLegacyAppearancePanels()
    DispatchQueue.main.async { [weak self] in
      guard let self, !self.finished, self.window?.sheetParent != nil else { return }
      self.dismissLegacyAppearancePanels()
    }
    return true
  }
  @objc func applyDraft() { }
  @objc func cancelDraft() { dismiss() }
  override func close() { dismiss() }
  func windowShouldClose(_ sender: NSWindow) -> Bool { dismiss(); return false }
  func dismiss() {
    guard !finished else { return }
    if let panel = window, let owner = panel.sheetParent {
      owner.endSheet(panel, returnCode: .cancel)
    }
    window?.orderOut(nil)
    finishDismissal()
  }
  private func finishDismissal() {
    guard !finished else { return }
    finished = true
    window?.delegate = nil
    window?.orderOut(nil)
    let completion = onDismiss
    onDismiss = nil
    completion?()
  }
}

struct SettingsAppearanceCommitError: LocalizedError {
  let message: String
  var errorDescription: String? { message }
}

@MainActor
final class SettingsFontPickerController: SettingsAppearancePickerController,
    NSSearchFieldDelegate, NSTableViewDataSource, NSTableViewDelegate {
  struct FontChoice {
    let name: String
    let title: String
    let family: String
    let isSystem: Bool
    func font(at size: Double) -> NSFont? {
      isSystem ? NSFont.systemFont(ofSize: size) : NSFont(name: name, size: size)
    }
  }
  private let search = NSSearchField()
  private let table = NSTableView()
  private let sizeField = NSTextField()
  private let stepper = NSStepper()
  private let sample = NSTextField(wrappingLabelWithString: "Короткая заметка.\nСохрани важную мысль.")
  private let choices: [FontChoice]
  private var filtered: [FontChoice] = []
  private var draft: FontChoice
  private var synchronizingSelection = false
  private let commit: (NSFont) throws -> Void

  init(fontName: String?, fontSize: Double, background: NSColor, foreground: NSColor,
       commit: @escaping (NSFont) throws -> Void) {
    let system = NSFont.systemFont(ofSize: 16)
    let systemChoice = FontChoice(name: system.fontName, title: "Системный", family: "System", isSystem: true)
    var names = Set(NSFontManager.shared.availableFonts)
    if let fontName { names.insert(fontName) }
    names.remove(system.fontName)
    let installed = names.compactMap { name -> FontChoice? in
      guard let font = NSFont(name: name, size: 16) else { return nil }
      return FontChoice(name: name, title: font.displayName ?? name, family: font.familyName ?? name, isSystem: false)
    }.sorted { a, b in
      let order = a.title.localizedStandardCompare(b.title)
      return order == .orderedSame ? a.name.localizedStandardCompare(b.name) == .orderedAscending : order == .orderedAscending
    }
    choices = [systemChoice] + installed
    draft = installed.first(where: { $0.name == fontName }) ?? systemChoice
    self.commit = commit
    super.init(id: "settings.fontPicker", title: "Шрифт заметки", size: NSSize(width: 550, height: 530))

    search.placeholderString = "Найти шрифт или начертание"
    search.delegate = self
    search.sendsSearchStringImmediately = true
    search.identifier = .init(pickerID + ".search")
    search.setAccessibilityIdentifier(pickerID + ".search")
    search.setAccessibilityLabel("Поиск шрифта")
    append(search, fullWidth: true)

    table.identifier = .init(pickerID + ".list")
    table.setAccessibilityIdentifier(pickerID + ".list")
    table.setAccessibilityLabel("Установленные шрифты и начертания")
    table.headerView = nil
    table.rowHeight = 28
    table.intercellSpacing = NSSize(width: 0, height: 2)
    table.allowsMultipleSelection = false
    table.allowsEmptySelection = true
    table.backgroundColor = ModernPalette.surface
    table.selectionHighlightStyle = .regular
    let column = NSTableColumn(identifier: .init("fontName"))
    column.resizingMask = .autoresizingMask
    table.addTableColumn(column)
    table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
    table.dataSource = self; table.delegate = self
    let list = OverlayThumbScrollView(frame: .zero)
    list.borderType = .noBorder
    list.drawsBackground = true; list.backgroundColor = ModernPalette.surface
    list.documentView = table
    list.installOverlayThumb()
    list.heightAnchor.constraint(equalToConstant: 170).isActive = true
    append(list, fullWidth: true)

    let sizeLabel = Self.label("Размер, пт", size: 14, weight: .medium)
    sizeField.stringValue = fontSize.formatted(.number.precision(.fractionLength(0...2)))
    sizeField.font = .monospacedDigitSystemFont(ofSize: 15, weight: .medium)
    sizeField.alignment = .center
    sizeField.delegate = self
    sizeField.identifier = .init(pickerID + ".size")
    sizeField.setAccessibilityIdentifier(pickerID + ".size")
    sizeField.setAccessibilityLabel("Размер шрифта в пунктах, от 10 до 28")
    sizeField.widthAnchor.constraint(equalToConstant: 68).isActive = true
    sizeField.heightAnchor.constraint(greaterThanOrEqualToConstant: 30).isActive = true
    stepper.minValue = 10; stepper.maxValue = 28; stepper.increment = 1
    stepper.doubleValue = fontSize
    stepper.target = self; stepper.action = #selector(stepSize)
    stepper.setAccessibilityLabel("Изменить размер шрифта")
    stepper.setAccessibilityIdentifier(pickerID + ".stepSize")
    let sizeRow = NSStackView(views: [sizeLabel, sizeField, stepper, NSView()])
    sizeRow.orientation = .horizontal; sizeRow.alignment = .centerY; sizeRow.spacing = ModernSpacing.sm
    append(sizeRow, fullWidth: true)

    let sampleTitle = Self.label("Предпросмотр", size: 13, weight: .medium)
    let previewCard = NSView()
    previewCard.wantsLayer = true
    previewCard.layer?.cornerRadius = 7
    previewCard.layer?.backgroundColor = background.cgColor
    previewCard.layer?.borderWidth = ModernPalette.increasedContrast ? 1.5 : 1
    previewCard.layer?.borderColor = ModernPalette.line.cgColor
    sample.textColor = foreground
    sample.maximumNumberOfLines = 0
    sample.lineBreakMode = .byWordWrapping
    sample.font = draft.font(at: fontSize)
    sample.identifier = .init(pickerID + ".preview")
    sample.setAccessibilityIdentifier(pickerID + ".preview")
    sample.setAccessibilityLabel("Образец текста с выбранным шрифтом")
    sample.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    sample.translatesAutoresizingMaskIntoConstraints = false
    previewCard.addSubview(sample)
    NSLayoutConstraint.activate([
      previewCard.heightAnchor.constraint(equalToConstant: 94),
      sample.leadingAnchor.constraint(equalTo: previewCard.leadingAnchor, constant: ModernSpacing.md),
      sample.trailingAnchor.constraint(equalTo: previewCard.trailingAnchor, constant: -ModernSpacing.md),
      sample.centerYAnchor.constraint(equalTo: previewCard.centerYAnchor),
      sample.topAnchor.constraint(greaterThanOrEqualTo: previewCard.topAnchor, constant: ModernSpacing.xs),
      sample.bottomAnchor.constraint(lessThanOrEqualTo: previewCard.bottomAnchor, constant: -ModernSpacing.xs)
    ])
    let previewGroup = NSStackView(views: [sampleTitle, previewCard]); previewGroup.orientation = .vertical
    previewGroup.alignment = .leading; previewGroup.spacing = ModernSpacing.xs
    previewCard.widthAnchor.constraint(equalTo: previewGroup.widthAnchor).isActive = true
    append(previewGroup, fullWidth: true)
    finishForm()
    window?.initialFirstResponder = search
    reloadFonts()
    updateDraft()
  }
  required init?(coder: NSCoder) { nil }

  private func fieldText(_ field: NSTextField) -> String {
    (field.currentEditor()?.string ?? field.stringValue).trimmingCharacters(in: .whitespacesAndNewlines)
  }
  private func sizeValue() -> Double? {
    guard let value = Double(fieldText(sizeField).replacingOccurrences(of: ",", with: ".")),
          value.isFinite, (10...28).contains(value) else { return nil }
    return value
  }
  private func reloadFonts() {
    let query = fieldText(search)
    filtered = query.isEmpty ? choices : choices.filter {
      [$0.name, $0.title, $0.family].contains { $0.localizedCaseInsensitiveContains(query) }
    }
    synchronizingSelection = true
    table.reloadData()
    if let row = filtered.firstIndex(where: { $0.name == draft.name }) {
      table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
      table.scrollRowToVisible(row)
    } else { table.deselectAll(nil) }
    synchronizingSelection = false
  }
  func numberOfRows(in tableView: NSTableView) -> Int { filtered.count }
  func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
    guard filtered.indices.contains(row) else { return nil }
    let font = filtered[row]
    let field = Self.label(font.title)
    field.setAccessibilityLabel(font.title + ", " + font.name)
    field.identifier = .init("settings.fontPicker.face." + font.name)
    return field
  }
  func tableViewSelectionDidChange(_ notification: Notification) {
    guard !synchronizingSelection, filtered.indices.contains(table.selectedRow) else { return }
    draft = filtered[table.selectedRow]
    updateDraft()
  }
  func controlTextDidChange(_ notification: Notification) {
    if notification.object as? NSSearchField === search { reloadFonts() }
    else if notification.object as? NSTextField === sizeField { updateDraft() }
  }
  @objc private func stepSize() {
    _ = window?.makeFirstResponder(nil)
    sizeField.stringValue = stepper.doubleValue.formatted(.number.precision(.fractionLength(0...2)))
    updateDraft()
  }
  private func updateDraft() {
    guard let size = sizeValue(), let font = draft.font(at: size) else {
      validationError("Укажи размер шрифта от 10 до 28 пт."); return
    }
    stepper.doubleValue = size
    sample.font = font
    sample.invalidateIntrinsicContentSize()
    validationError(nil)
  }
  @objc override func applyDraft() {
    guard window?.makeFirstResponder(nil) == true else { return }
    guard let size = sizeValue(), let font = draft.font(at: size) else {
      updateDraft(); return
    }
    do { try commit(font); dismiss() }
    catch { showCommitError(error) }
  }
}

@MainActor
final class SettingsAccentPickerController: SettingsAppearancePickerController, NSTextFieldDelegate {
  private let hexField = NSTextField()
  private let rawSwatch = NSView()
  private let effectivePreview = NSView()
  private let previewLabel = NSTextField(labelWithString: "Пример кнопки")
  private var sliders: [NSSlider] = []
  private var channelValues: [NSTextField] = []
  private let commit: (String) throws -> Void

  init(initialHex: String, commit: @escaping (String) throws -> Void) {
    self.commit = commit
    super.init(id: "settings.accentPicker", title: "Свой акцентный цвет", size: NSSize(width: 460, height: 390))
    let presets = ["olive", "sand", "rose", "mauve", "slate", "steel", "lilac"].compactMap { key -> SettingsAccentSwatch? in
      guard let entry = ModernPalette.accentOptions.first(where: { $0.0 == key }) else { return nil }
      let button = SettingsAccentSwatch(key: key, title: entry.1, target: self, action: #selector(pickPreset(_:)))
      button.identifier = .init(pickerID + ".preset." + key)
      button.setAccessibilityIdentifier(pickerID + ".preset." + key)
      return button
    }
    let presetRow = NSStackView(views: presets); presetRow.orientation = .horizontal; presetRow.spacing = ModernSpacing.xs
    append(presetRow)

    hexField.font = .monospacedDigitSystemFont(ofSize: 15, weight: .medium)
    hexField.delegate = self
    hexField.placeholderString = "#RRGGBB"
    hexField.identifier = .init(pickerID + ".hex")
    hexField.setAccessibilityIdentifier(pickerID + ".hex")
    hexField.setAccessibilityLabel("HEX цвет, шесть шестнадцатеричных цифр")
    hexField.widthAnchor.constraint(equalToConstant: 120).isActive = true
    hexField.heightAnchor.constraint(greaterThanOrEqualToConstant: 30).isActive = true
    let hexRow = NSStackView(views: [Self.label("HEX", size: 14, weight: .medium), hexField, NSView()])
    hexRow.orientation = .horizontal; hexRow.alignment = .centerY; hexRow.spacing = ModernSpacing.md
    append(hexRow, fullWidth: true)
    for (index, channel) in [("red", "Красный"), ("green", "Зелёный"), ("blue", "Синий")].enumerated() {
      let label = Self.label(channel.1, muted: true)
      label.widthAnchor.constraint(equalToConstant: 76).isActive = true
      let slider = NSSlider(value: 0, minValue: 0, maxValue: 255, target: self, action: #selector(channelChanged(_:)))
      slider.isContinuous = true; slider.tag = index
      slider.identifier = .init(pickerID + "." + channel.0)
      slider.setAccessibilityIdentifier(pickerID + "." + channel.0)
      slider.setAccessibilityLabel(channel.1 + ", от 0 до 255")
      slider.setContentHuggingPriority(.defaultLow, for: .horizontal)
      let value = Self.label("0", size: 13, muted: true)
      value.font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
      value.alignment = .right; value.widthAnchor.constraint(equalToConstant: 28).isActive = true
      sliders.append(slider); channelValues.append(value)
      let row = NSStackView(views: [label, slider, value]); row.orientation = .horizontal
      row.alignment = .centerY; row.spacing = ModernSpacing.sm
      append(row, fullWidth: true)
    }

    for view in [rawSwatch, effectivePreview] {
      view.wantsLayer = true; view.layer?.cornerRadius = 7
      view.layer?.borderWidth = 1; view.layer?.borderColor = ModernPalette.line.cgColor
      view.heightAnchor.constraint(equalToConstant: 40).isActive = true
    }
    rawSwatch.identifier = .init(pickerID + ".swatch")
    rawSwatch.setAccessibilityIdentifier(pickerID + ".swatch")
    rawSwatch.setAccessibilityElement(true); rawSwatch.setAccessibilityLabel("Выбранный цвет")
    effectivePreview.identifier = .init(pickerID + ".preview")
    effectivePreview.setAccessibilityIdentifier(pickerID + ".preview")
    effectivePreview.setAccessibilityElement(true); effectivePreview.setAccessibilityLabel("Предпросмотр акцента в интерфейсе")
    previewLabel.font = .systemFont(ofSize: 13, weight: .medium)
    previewLabel.setAccessibilityElement(false)
    previewLabel.translatesAutoresizingMaskIntoConstraints = false
    effectivePreview.addSubview(previewLabel)
    NSLayoutConstraint.activate([
      previewLabel.centerXAnchor.constraint(equalTo: effectivePreview.centerXAnchor),
      previewLabel.centerYAnchor.constraint(equalTo: effectivePreview.centerYAnchor)
    ])
    let raw = NSStackView(views: [Self.label("Выбранный цвет", muted: true), rawSwatch])
    let effective = NSStackView(views: [Self.label("В интерфейсе", muted: true), effectivePreview])
    for (stack, swatch) in [(raw, rawSwatch), (effective, effectivePreview)] {
      stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = ModernSpacing.xs
      swatch.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
    }
    let samples = NSStackView(views: [raw, effective]); samples.orientation = .horizontal
    samples.distribution = .fillEqually; samples.alignment = .top; samples.spacing = ModernSpacing.md
    append(samples, fullWidth: true)
    finishForm()
    window?.initialFirstResponder = hexField
    setHex(initialHex)
  }
  required init?(coder: NSCoder) { nil }

  private func normalizedHex(_ raw: String) -> String? {
    var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    if !value.hasPrefix("#") { value = "#" + value }
    guard value.count == 7, value.dropFirst().allSatisfy(\.isHexDigit), EditorStyle.color(value) != nil else { return nil }
    return value.uppercased()
  }
  private func currentHex() -> String? { normalizedHex(hexField.currentEditor()?.string ?? hexField.stringValue) }
  private func setHex(_ hex: String) {
    hexField.stringValue = normalizedHex(hex) ?? "#9A85E8"
    updatePreview()
  }
  private func updatePreview() {
    guard let hex = currentHex(), let selected = EditorStyle.color(hex), let rgb = UInt32(hex.dropFirst(), radix: 16) else {
      validationError("Введи шесть шестнадцатеричных цифр, например #A8AD78."); return
    }
    for (index, channel) in [Int((rgb >> 16) & 255), Int((rgb >> 8) & 255), Int(rgb & 255)].enumerated() {
      sliders[index].integerValue = channel
      channelValues[index].stringValue = String(channel)
    }
    let visible = ModernPalette.resolvedAccent(hex, dark: ModernPalette.dark, contrastEnhanced: ModernPalette.increasedContrast)
    rawSwatch.layer?.backgroundColor = selected.cgColor
    effectivePreview.layer?.backgroundColor = visible.cgColor
    previewLabel.textColor = ModernPalette.foreground(on: visible)
    rawSwatch.setAccessibilityValue(hex)
    effectivePreview.setAccessibilityValue(ModernPalette.rgbHex(visible) ?? hex)
    validationError(nil)
  }
  @objc private func channelChanged(_ sender: NSSlider) {
    let values = sliders.map { Int($0.doubleValue.rounded()) }
    guard values.count == 3 else { return }
    _ = window?.makeFirstResponder(nil)
    setHex(String(format: "#%02X%02X%02X", values[0], values[1], values[2]))
  }
  @objc private func pickPreset(_ sender: SettingsAccentSwatch) {
    let color = ModernPalette.resolvedAccent(sender.key, dark: ModernPalette.dark, contrastEnhanced: ModernPalette.increasedContrast)
    guard let hex = ModernPalette.rgbHex(color) else { return }
    _ = window?.makeFirstResponder(nil)
    setHex(hex)
  }
  func controlTextDidChange(_ notification: Notification) { updatePreview() }
  @objc override func applyDraft() {
    guard window?.makeFirstResponder(nil) == true else { return }
    guard let hex = currentHex() else { updatePreview(); return }
    do { try commit(hex); dismiss() }
    catch { showCommitError(error) }
  }
}
