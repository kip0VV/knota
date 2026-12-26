import Cocoa

// The settings view layer does not own preferences, commands or persistence.
// The controller supplies its actual controls; this common layout keeps their
// targets, values, identifiers, keyboard navigation and native roles intact.

@MainActor
private func settingsLabel(_ value: String, size: CGFloat,
                           weight: NSFont.Weight = .regular,
                           secondary: Bool = false) -> NSTextField {
  let label = NSTextField(wrappingLabelWithString: value)
  label.font = .systemFont(ofSize: size, weight: weight)
  label.textColor = secondary ? .secondaryLabelColor : .labelColor
  label.maximumNumberOfLines = 0
  label.lineBreakMode = .byWordWrapping
  label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
  label.setContentHuggingPriority(.required, for: .vertical)
  return label
}

@MainActor
private final class SettingsFormDocumentView: NSView {
  override var isFlipped: Bool { true }
}

@MainActor
private final class SettingsFormSeparator: NSView {
  override var intrinsicContentSize: NSSize {
    NSSize(width: NSView.noIntrinsicMetric, height: 1)
  }

  override init(frame: NSRect) {
    super.init(frame: frame)
    setAccessibilityElement(false)
  }

  required init?(coder: NSCoder) { nil }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    needsDisplay = true
  }

  override func draw(_ dirtyRect: NSRect) {
    let contrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
    let color = contrast ? NSColor.separatorColor : ModernControlColors(self).line
    color.setFill()
    bounds.fill()
  }
}

/// An independent, top-origin scroll page. Its readable column grows only to
/// 760 logical points, keeping related labels and controls near each other even
/// in a large main window. The short page has no artificial minimum height.
@MainActor
final class SettingsPageScrollView: NSScrollView {
  static let maximumContentWidth: CGFloat = 760
  let contentStack = NSStackView()
  let titleField: NSTextField
  let subtitleField: NSTextField?
  private let formDocument = SettingsFormDocumentView()

  init(title: String, subtitle: String? = nil) {
    titleField = settingsLabel(title, size: 23, weight: .semibold)
    subtitleField = subtitle.flatMap {
      $0.isEmpty ? nil : settingsLabel($0, size: 13, secondary: true)
    }
    super.init(frame: .zero)
    borderType = .noBorder
    hasVerticalScroller = true
    hasHorizontalScroller = false
    autohidesScrollers = true
    drawsBackground = false
    setContentCompressionResistancePriority(.defaultLow, for: .vertical)
    formDocument.translatesAutoresizingMaskIntoConstraints = false
    documentView = formDocument
    contentStack.orientation = .vertical
    contentStack.alignment = .leading
    contentStack.spacing = ModernSpacing.xxxl
    contentStack.translatesAutoresizingMaskIntoConstraints = false
    formDocument.addSubview(contentStack)

    let preferred = contentStack.widthAnchor.constraint(
      equalTo: formDocument.widthAnchor, constant: -2 * ModernSpacing.xl)
    // AppKit's window-size stay-put priority is 500. A readable-column
    // preference must never resize the containing user window to its cap.
    preferred.priority = .dragThatCannotResizeWindow
    NSLayoutConstraint.activate([
      formDocument.widthAnchor.constraint(equalTo: contentView.widthAnchor),
      contentStack.centerXAnchor.constraint(equalTo: formDocument.centerXAnchor),
      contentStack.widthAnchor.constraint(lessThanOrEqualToConstant: Self.maximumContentWidth),
      preferred,
      contentStack.topAnchor.constraint(equalTo: formDocument.topAnchor,
                                        constant: ModernSpacing.xxl),
      contentStack.bottomAnchor.constraint(equalTo: formDocument.bottomAnchor,
                                           constant: -ModernSpacing.xxxl)
    ])

    let heading = NSStackView(views: [titleField] + (subtitleField.map { [$0] } ?? []))
    heading.orientation = .vertical
    heading.alignment = .leading
    heading.spacing = ModernSpacing.sm
    contentStack.addArrangedSubview(heading)
    heading.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true
    for field in [titleField, subtitleField].compactMap({ $0 }) {
      field.widthAnchor.constraint(equalTo: heading.widthAnchor).isActive = true
    }
    contentStack.setCustomSpacing(ModernSpacing.xxl, after: heading)
  }

  required init?(coder: NSCoder) { nil }

  @discardableResult
  func addGroup(_ title: String, subtitle: String? = nil) -> SettingsFormGroup {
    let group = SettingsFormGroup(title: title, subtitle: subtitle)
    contentStack.addArrangedSubview(group)
    group.widthAnchor.constraint(equalTo: contentStack.widthAnchor).isActive = true
    return group
  }

  func scrollToTop() {
    layoutSubtreeIfNeeded()
    contentView.scroll(to: .zero)
    reflectScrolledClipView(contentView)
  }

  /// Scroll to the whole actual setting (including its explanatory text),
  /// without selecting, firing, or changing the control.
  @discardableResult
  func reveal(_ anchor: NSView, highlight: Bool = true) -> Bool {
    guard anchor.isDescendant(of: formDocument), !anchor.isHiddenOrHasHiddenAncestor else {
      return false
    }
    var cursor: NSView? = anchor
    var row: SettingsFormRow?
    while let view = cursor, view !== formDocument {
      if let found = view as? SettingsFormRow {
        row = found
        break
      }
      cursor = view.superview
    }
    layoutSubtreeIfNeeded()
    let target: NSView = row ?? anchor
    let rect = target.convert(target.bounds, to: formDocument)
    let maximum = max(0, formDocument.bounds.height - contentView.bounds.height)
    let top = min(maximum, max(0, rect.minY - ModernSpacing.xl))
    contentView.scroll(to: NSPoint(x: 0, y: top))
    reflectScrolledClipView(contentView)
    if highlight { row?.highlightForSearch() }
    return true
  }
}

/// A plain group, not another card. The separator is a noninteractive
/// hairline; extra breathing room is between groups, not between every row.
@MainActor
final class SettingsFormGroup: NSStackView {
  let titleField: NSTextField?
  let subtitleField: NSTextField?
  private let hasHeading: Bool
  private var itemCount = 0

  init(title: String, subtitle: String? = nil) {
    titleField = title.isEmpty ? nil : settingsLabel(title, size: 15, weight: .semibold)
    subtitleField = subtitle.flatMap {
      $0.isEmpty ? nil : settingsLabel($0, size: 12, secondary: true)
    }
    hasHeading = titleField != nil || subtitleField != nil
    super.init(frame: .zero)
    orientation = .vertical
    alignment = .leading
    spacing = 0
    if hasHeading {
      let fields = [titleField, subtitleField].compactMap { $0 }
      let header = NSStackView(views: fields)
      header.orientation = .vertical
      header.alignment = .leading
      header.spacing = ModernSpacing.xs
      appendFullWidth(header)
      for field in fields {
        field.widthAnchor.constraint(equalTo: header.widthAnchor).isActive = true
      }
      setCustomSpacing(ModernSpacing.sm, after: header)
    }
  }

  required init?(coder: NSCoder) { nil }

  private func appendFullWidth(_ view: NSView) {
    addArrangedSubview(view)
    view.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
  }

  private func separatorIfNeeded(_ separated: Bool) {
    if separated && (hasHeading || itemCount > 0) {
      let line = SettingsFormSeparator(frame: .zero)
      appendFullWidth(line)
      line.heightAnchor.constraint(equalToConstant: 1).isActive = true
    }
    itemCount += 1
  }

  @discardableResult
  func addRow(_ title: String, subtitle: String? = nil, controls: [NSView] = [],
              id: String? = nil, stacked: Bool = false) -> SettingsFormRow {
    separatorIfNeeded(true)
    let row = SettingsFormRow(title: title, subtitle: subtitle, controls: controls,
                              id: id, stacked: stacked)
    appendFullWidth(row)
    return row
  }

  /// A genuine existing compound view fits here: previews, a progress/status
  /// row, an expanded layout editor, etc. Its own controls are not rebuilt.
  @discardableResult
  func addContent(_ view: NSView, separated: Bool = true) -> NSView {
    separatorIfNeeded(separated)
    let wrapper = NSStackView(views: [view])
    wrapper.orientation = .vertical
    wrapper.alignment = .leading
    wrapper.edgeInsets = NSEdgeInsets(top: ModernSpacing.md, left: 0,
                                      bottom: ModernSpacing.md, right: 0)
    appendFullWidth(wrapper)
    view.widthAnchor.constraint(equalTo: wrapper.widthAnchor).isActive = true
    return view
  }
}

/// A real setting's title and useful secondary copy on the left, its existing
/// controls at their natural width on the right. When there is genuinely not
/// enough room for both, controls move beneath the title instead of clipping.
@MainActor
final class SettingsFormRow: NSStackView {
  let titleField: NSTextField
  let subtitleField: NSTextField?
  let controlContainer: NSStackView
  let controls: [NSView]
  let prefersStacked: Bool
  private let labelColumn = NSStackView()
  private var labelFillsRow: NSLayoutConstraint?
  private var controlsAtTrailingEdge: NSLayoutConstraint?
  private var searchGeneration = 0
  private(set) var searchHighlightVisible = false
  var isStacked: Bool { orientation == .vertical }

  init(title: String, subtitle: String? = nil, controls: [NSView] = [],
       id: String? = nil, stacked: Bool = false) {
    self.controls = controls
    prefersStacked = stacked
    titleField = settingsLabel(title, size: 14, weight: .medium)
    subtitleField = subtitle.flatMap {
      $0.isEmpty ? nil : settingsLabel($0, size: 12, secondary: true)
    }
    controlContainer = NSStackView(views: controls)
    super.init(frame: .zero)
    orientation = .horizontal
    // Gravity-area distribution packs both intrinsic columns at the leading
    // edge. Fill provides one fluid label column and a natural-width control.
    distribution = .fill
    alignment = .centerY
    spacing = ModernSpacing.lg
    edgeInsets = NSEdgeInsets(top: ModernSpacing.md, left: 0,
                              bottom: ModernSpacing.md, right: 0)
    wantsLayer = true
    layer?.cornerRadius = 6

    if let id {
      identifier = NSUserInterfaceItemIdentifier(id)
      setAccessibilityIdentifier(id)
    }
    // Preserve native control accessibility (switch, pop-up, push button).
    // Only supply a missing label; do not make a decorative row the AX action.
    if controls.count == 1, let control = controls.first as? NSControl,
       control.accessibilityLabel()?.isEmpty != false {
      control.setAccessibilityLabel(title)
    }

    labelColumn.orientation = .vertical
    labelColumn.alignment = .leading
    labelColumn.spacing = ModernSpacing.xs
    labelColumn.setContentHuggingPriority(.init(1), for: .horizontal)
    labelColumn.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    for field in [titleField, subtitleField].compactMap({ $0 }) {
      field.setContentHuggingPriority(.init(1),for:.horizontal)
      labelColumn.addArrangedSubview(field)
      field.widthAnchor.constraint(equalTo: labelColumn.widthAnchor).isActive = true
    }
    controlContainer.orientation = .horizontal
    controlContainer.distribution = .fill
    controlContainer.alignment = .centerY
    controlContainer.spacing = ModernSpacing.sm
    controlContainer.setContentHuggingPriority(.defaultHigh, for: .horizontal)
    controlContainer.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
    for control in controls {
      control.setContentHuggingPriority(.defaultHigh, for: .horizontal)
    }

    addArrangedSubview(labelColumn)
    addArrangedSubview(controlContainer)
    controlContainer.isHidden = controls.isEmpty
    labelFillsRow = labelColumn.widthAnchor.constraint(equalTo: widthAnchor)
    controlsAtTrailingEdge=controlContainer.trailingAnchor.constraint(equalTo:trailingAnchor)
    controlContainer.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor).isActive = true
    arrange(stacked:prefersStacked || controls.isEmpty,verticalControls:false)
  }

  required init?(coder: NSCoder) { nil }

  private func preferredWidth(of view: NSView) -> CGFloat {
    let intrinsic = view.intrinsicContentSize.width
    if intrinsic > 0 { return intrinsic }
    if let stack = view as? NSStackView {
      let sizes = stack.arrangedSubviews.filter { !$0.isHidden }.map { preferredWidth(of: $0) }
      if stack.orientation == .vertical { return sizes.max() ?? 0 }
      return sizes.reduce(0, +) + CGFloat(max(0, sizes.count - 1)) * stack.spacing
    }
    return max(0, view.fittingSize.width)
  }

  private func arrange(stacked: Bool, verticalControls: Bool) {
    let direction: NSUserInterfaceLayoutOrientation = stacked ? .vertical : .horizontal
    if orientation != direction {
      // Remove the previous full-width constraint before changing the axis,
      // otherwise a narrow layout can momentarily conflict with its controls.
      labelFillsRow?.isActive = false
      controlsAtTrailingEdge?.isActive = false
      orientation = direction
      alignment = stacked ? .leading : .centerY
      spacing = stacked ? ModernSpacing.sm : ModernSpacing.lg
    }
    labelFillsRow?.isActive = stacked
    // Only the horizontal layout anchors its controls at the shared right
    // edge; stacked rows keep controls below the label at natural width.
    controlsAtTrailingEdge?.isActive = !stacked && !controls.isEmpty
    let controlDirection: NSUserInterfaceLayoutOrientation = verticalControls ? .vertical : .horizontal
    if controlContainer.orientation != controlDirection {
      controlContainer.orientation = controlDirection
      controlContainer.alignment = verticalControls ? .leading : .centerY
    }
  }

  override func layout() {
    if bounds.width > 0 {
      let visible = controls.filter { !$0.isHidden }
      let preferred = visible.map(preferredWidth).reduce(0, +)
        + CGFloat(max(0, visible.count - 1)) * ModernSpacing.sm
      let minLabelWidth: CGFloat = 180
      let stacked = prefersStacked || visible.isEmpty
        || preferred + ModernSpacing.lg + minLabelWidth > bounds.width
      arrange(stacked: stacked, verticalControls: preferred > bounds.width)
    }
    super.layout()
  }

  /// Search emphasis is intentionally neither selected nor focused. It fades
  /// by clearing a tint after a short interval, with no delay before navigation
  /// and no motion or change to the actual preference.
  func highlightForSearch() {
    searchGeneration += 1
    let generation = searchGeneration
    searchHighlightVisible = true
    updateSearchTint()
    DispatchQueue.main.asyncAfter(deadline: .now() + 1.15) { [weak self] in
      guard let self, self.searchGeneration == generation else { return }
      self.searchHighlightVisible = false
      self.updateSearchTint()
    }
  }

  private func updateSearchTint() {
    if searchHighlightVisible {
      let look = ModernControlColors(self)
      let tint = look.accent.withAlphaComponent(0.13)
      let color = ModernPalette.reduceTransparency
        ? ModernPalette.opaqueTint(tint, over: ModernPalette.canvas) : tint
      layer?.backgroundColor = color.cgColor
    } else {
      layer?.backgroundColor = nil
    }
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    updateSearchTint()
  }
}

/// Factories for genuinely new presentation instances only. Existing control
/// instances with established actions/IDs should be passed through a row.
@MainActor
enum SettingsFormComponents {
  static func action(_ title: String, id: String? = nil, target: AnyObject?,
                     action: Selector?, role: ModernButton.Role = .secondary) -> ModernButton {
    let button = ModernButton(title: title, target: target, action: action)
    button.role = role
    button.isBordered = false
    button.setButtonType(.momentaryChange)
    button.focusRingType = .default
    identify(button, title: title, id: id)
    return button
  }

  static func toggle(_ title: String, id: String? = nil, target: AnyObject?,
                     action: Selector?, enabled: Bool = true, state: Bool) -> NSSwitch {
    let control = NSSwitch()
    control.controlSize = .small
    control.target = target
    control.action = action
    control.state = state ? .on : .off
    control.isEnabled = enabled
    control.focusRingType = .default
    identify(control, title: title, id: id)
    return control
  }

  static func selector(_ title: String, items: [String] = [], id: String? = nil,
                       target: AnyObject?, action: Selector?) -> ModernPopUpButton {
    let control = ModernPopUpButton(frame: .zero, pullsDown: false)
    control.addItems(withTitles: items)
    control.target = target
    control.action = action
    control.controlSize = .small
    control.focusRingType = .default
    control.isBordered = true
    identify(control, title: title, id: id)
    return control
  }

  private static func identify(_ control: NSControl, title: String, id: String?) {
    control.setAccessibilityLabel(title)
    if let id {
      control.identifier = NSUserInterfaceItemIdentifier(id)
      control.setAccessibilityIdentifier(id)
    }
  }
}

/// App-owned layout names and confirmations use the ordinary native controls
/// in a minimal panel. Unlike an NSAlert, this does not synchronously request
/// an app icon from IconServices (which can hang a headless CI session).
@MainActor
private final class SettingsPanelDecision: NSObject {
  @objc func accept(_ sender: Any?) { NSApp.stopModal(withCode: .alertFirstButtonReturn) }
  @objc func cancel(_ sender: Any?) { NSApp.stopModal(withCode: .alertSecondButtonReturn) }
}

@MainActor
func settingsLayoutDecision(title: String, description: String, confirm: String,
                            initialName: String? = nil, asksName: Bool = false) -> String? {
  let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 424, height: asksName ? 220 : 184),
                      styleMask: [.titled], backing: .buffered, defer: false)
  panel.title = title
  panel.isReleasedWhenClosed = false
  let body = NSView()
  panel.contentView = body
  let text = settingsLabel(description, size: 13, secondary: true)
  let name = NSTextField(string: initialName ?? "")
  name.placeholderString = "Название раскладки"
  name.setAccessibilityLabel("Название раскладки")
  let target = SettingsPanelDecision()
  let ok = ModernButton(title: confirm, target: target, action: #selector(SettingsPanelDecision.accept(_:)))
  ok.keyEquivalent = "\r"; ok.role = .primary
  let cancel = ModernButton(title: "Отмена", target: target, action: #selector(SettingsPanelDecision.cancel(_:)))
  cancel.keyEquivalent = "\u{1b}"; cancel.role = .secondary
  let buttons = NSStackView(views: [cancel, ok]); buttons.orientation = .horizontal; buttons.spacing = ModernSpacing.sm
  let stack = NSStackView(views: [text] + (asksName ? [name] : []) + [buttons])
  stack.orientation = .vertical; stack.alignment = .leading; stack.spacing = ModernSpacing.md
  stack.translatesAutoresizingMaskIntoConstraints = false
  body.addSubview(stack)
  NSLayoutConstraint.activate([
    stack.topAnchor.constraint(equalTo: body.topAnchor, constant: ModernSpacing.xl),
    stack.leadingAnchor.constraint(equalTo: body.leadingAnchor, constant: ModernSpacing.xl),
    stack.trailingAnchor.constraint(equalTo: body.trailingAnchor, constant: -ModernSpacing.xl),
    stack.bottomAnchor.constraint(lessThanOrEqualTo: body.bottomAnchor, constant: -ModernSpacing.xl),
    text.widthAnchor.constraint(equalTo: stack.widthAnchor),
    buttons.trailingAnchor.constraint(equalTo: stack.trailingAnchor)
  ])
  if asksName {
    name.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
    panel.initialFirstResponder = name
  } else { panel.initialFirstResponder = cancel }
  panel.center()
  let response = withExtendedLifetime(target) { NSApp.runModal(for: panel) }
  panel.orderOut(nil)
  guard response == .alertFirstButtonReturn else { return nil }
  return asksName ? name.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) : ""
}
