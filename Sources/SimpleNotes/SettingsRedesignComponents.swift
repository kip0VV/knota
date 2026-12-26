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

/// Apply only within form contents, never the accepted settings navigation.
/// Keep custom theme thumbnails/swatches and ordinary app controls intact.
@MainActor
private func styleSettingsControl(_ view: NSView, textActions: Bool = false) {
  if let popUp = view as? ModernPopUpButton {
    if !popUp.usesCompactSettingsStyle {
      popUp.usesCompactSettingsStyle = true
      popUp.controlSize = .small
      if !popUp.pullsDown { popUp.isBordered = true }
    }
    return
  }
  if let segmented = view as? ModernSegmentedControl, segmented.presentation != .tabs {
    if segmented.presentation != .settings { segmented.presentation = .settings }
    return
  }
  if let toggle = view as? NSSwitch { toggle.controlSize = .small; return }
  if let button = view as? ModernButton {
    if textActions && button.role != .menu && button.imagePosition != .imageOnly && !button.usesCompactSettingsStyle {
      button.usesCompactSettingsStyle = true
      button.font = .systemFont(ofSize: 12, weight: .medium)
      button.controlSize = .small
    }
    return
  }
  // Compound page content may contain genuine selectors; do not restyle
  // bespoke buttons nested in previews or other visual samples.
  for child in view.subviews { styleSettingsControl(child, textActions: false) }
}

/// Actual Settings page surface. Its two left corners meet the sidebar
/// without a permanent separator, gutter, or overlay over page content.
/// Clip the native scrolling pages to that same shape; their existing
/// interior form margins and right edge remain unchanged.
@MainActor
final class SettingsContentPane: NSView {
  override init(frame: NSRect) {
    super.init(frame: frame)
    identifier = .init("settings.contentPane")
    wantsLayer = true
    layer?.cornerRadius = ModernSpacing.md
    layer?.maskedCorners = [.layerMinXMinYCorner, .layerMinXMaxYCorner]
    layer?.cornerCurve = .continuous
    layer?.masksToBounds = true
    refreshStyle()
  }

  required init?(coder: NSCoder) { nil }

  func refreshStyle() {
    layer?.backgroundColor = ModernPalette.canvas.cgColor
  }
}

@MainActor
private final class SettingsFormDocumentView: NSView {
  override var isFlipped: Bool { true }
}

/// An independent, top-origin scroll page with the same full-width content
/// lane and design-grid margins in every section. The short page has no
/// artificial minimum height; controls retain intrinsic widths.
@MainActor
final class SettingsPageScrollView: OverlayThumbScrollView {
  static let contentInset: CGFloat = ModernSpacing.xl
  let contentStack = NSStackView()
  let titleField: NSTextField
  let subtitleField: NSTextField?
  private let formDocument = SettingsFormDocumentView()

  init(title: String, subtitle: String? = nil) {
    titleField = settingsLabel(title, size: 24, weight: .regular)
    subtitleField = subtitle.flatMap {
      $0.isEmpty ? nil : settingsLabel($0, size: 13, secondary: true)
    }
    super.init(frame: .zero)
    borderType = .noBorder
    drawsBackground = false
    setContentCompressionResistancePriority(.defaultLow, for: .vertical)
    formDocument.translatesAutoresizingMaskIntoConstraints = false
    documentView = formDocument;installOverlayThumb()
    contentStack.orientation = .vertical
    contentStack.alignment = .leading
    contentStack.spacing = ModernSpacing.xl
    contentStack.translatesAutoresizingMaskIntoConstraints = false
    formDocument.addSubview(contentStack)

    // Preserve the actual window's user-selected width during responsive
    // reflow. A wide child can briefly have its previous layout; the form
    // prefers both equal margins rather than forcing the NSWindow to grow.
    let fillLane = contentStack.widthAnchor.constraint(equalTo: formDocument.widthAnchor,
      constant: -2 * Self.contentInset)
    fillLane.priority = .dragThatCannotResizeWindow
    NSLayoutConstraint.activate([
      formDocument.widthAnchor.constraint(equalTo: contentView.widthAnchor),
      contentStack.centerXAnchor.constraint(equalTo: formDocument.centerXAnchor),
      fillLane,
      contentStack.topAnchor.constraint(equalTo: formDocument.topAnchor,
                                        constant: ModernSpacing.xl),
      contentStack.bottomAnchor.constraint(equalTo: formDocument.bottomAnchor,
                                           constant: -ModernSpacing.xxl)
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
    contentStack.setCustomSpacing(ModernSpacing.lg, after: heading)
  }

  required init?(coder: NSCoder) { nil }

  func refreshChromeContrast() {
    // NSTabView detaches inactive page views. Their effectiveAppearance can
    // temporarily report Aqua while the application and its page canvas are
    // dark. Resolve the common Settings palette once from the same authority
    // as the canvas, then update each actual semantic label (including hidden
    // rows) before the tab is exposed. Never recolor authored note previews.
    let primary = ModernPalette.text
    let secondary = ModernPalette.muted
    backgroundColor = ModernPalette.canvas
    titleField.textColor = primary
    subtitleField?.textColor = secondary
    func walk(_ view: NSView) {
      if let row = view as? SettingsFormRow {
        row.titleField.textColor = primary
        row.subtitleField?.textColor = secondary
        row.refreshControlContrast()
      } else if let group = view as? SettingsFormGroup {
        group.titleField?.textColor = primary
        group.subtitleField?.textColor = secondary
      } else if let identity = view as? SettingsProfileRow {
        identity.refreshStyle()
      }
      view.needsDisplay = true
      for child in view.subviews { walk(child) }
      // Hidden arranged rows can be detached by NSStackView as well. Keep
      // their semantic labels ready for later visibility changes.
      if let stack = view as? NSStackView {
        for child in stack.arrangedSubviews where child.superview !== stack { walk(child) }
      }
    }
    walk(contentStack)
  }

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
    if highlight {
      row?.highlightForSearch()
      (anchor as? SettingsProfileRow)?.highlightForSearch()
    }
    return true
  }
}

/// A plain group, not another card. The separator is a noninteractive
/// breathing room; the controls and group headings provide hierarchy.
@MainActor
final class SettingsFormGroup: NSStackView {
  let titleField: NSTextField?
  let subtitleField: NSTextField?
  private let hasHeading: Bool
  /// Use the same quiet separator between settings throughout the app.
  /// Explicit Appearance dividers remain valid for compound content.
  var separatesRows = true

  init(title: String, subtitle: String? = nil) {
    titleField = title.isEmpty ? nil : settingsLabel(title, size: 14, weight: .medium)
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
  func addRule() { appendFullWidth(SettingsFormRule()) }

  @discardableResult
  func addRow(_ title: String, subtitle: String? = nil, controls: [NSView] = [],
              id: String? = nil, stacked: Bool = false) -> SettingsFormRow {
    let row = SettingsFormRow(title: title, subtitle: subtitle, controls: controls,
                              id: id, stacked: stacked)
    if separatesRows, arrangedSubviews.contains(where: { $0 is SettingsFormRow }),
       !(arrangedSubviews.last is SettingsFormRule) {
      appendFullWidth(SettingsFormRule(followedBy: row))
    }
    appendFullWidth(row)
    return row
  }

  override func layout() {
    // Status captions can sit between parameters. A divider belongs to the
    // next parameter, not to the caption; if that row is unavailable, the
    // divider disappears as well. Never leave a line before the first row.
    var hasVisibleRow = false
    for view in arrangedSubviews {
      if let rule = view as? SettingsFormRule, let next = rule.followedBy {
        let hidden = !hasVisibleRow || next.isHidden
        if rule.isHidden != hidden { rule.isHidden = hidden }
      } else if view is SettingsFormRow && !view.isHidden {
        hasVisibleRow = true
      }
    }
    super.layout()
  }

  /// A genuine existing compound view fits here: previews, a progress/status
  /// row, an expanded layout editor, etc. Its own controls are not rebuilt.
  @discardableResult
  func addContent(_ view: NSView, separated: Bool = true) -> NSView {
    styleSettingsControl(view)
    let wrapper = NSStackView(views: [view])
    wrapper.orientation = .vertical
    wrapper.alignment = .leading
    wrapper.edgeInsets = NSEdgeInsets(top: ModernSpacing.sm, left: 0,
                                      bottom: ModernSpacing.sm, right: 0)
    appendFullWidth(wrapper)
    view.widthAnchor.constraint(equalTo: wrapper.widthAnchor).isActive = true
    return view
  }
}

@MainActor
final class SettingsFormRule: NSView {
  private(set) weak var followedBy: SettingsFormRow?
  init(followedBy row: SettingsFormRow? = nil) {
    followedBy = row
    super.init(frame: .zero)
    setContentCompressionResistancePriority(.required, for: .vertical)
    setContentHuggingPriority(.required, for: .vertical)
  }
  required init?(coder: NSCoder) { nil }
  override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: 1) }
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
  override func isAccessibilityElement() -> Bool { false }
  override func draw(_ dirtyRect: NSRect) {
    let look = ModernControlColors(self)
    // Section dividers are decorative, not focus boundaries; readable text
    // and essential control outlines carry the increased contrast.
    look.line.withAlphaComponent(ModernPalette.increasedContrast ? 0.70 : 0.40).setFill()
    bounds.fill()
  }
}

/// The entire account identity is one native button. It is intentionally a
/// navigation row, not a second profile form or three near-identical actions.
@MainActor
final class SettingsProfileRow: NSButton {
  let avatarView = NSImageView()
  let nameField = NSTextField(labelWithString: "")
  let bioField = NSTextField(labelWithString: "")
  private let chevron = NSImageView(image: NSImage(systemSymbolName: "chevron.right", accessibilityDescription: nil) ?? NSImage())
  private var pointerInside = false
  private var searchGeneration = 0
  private(set) var searchHighlightVisible = false

  override init(frame: NSRect) {
    super.init(frame: frame)
    title = ""
    isBordered = false
    setButtonType(.momentaryChange)
    focusRingType = .default
    identifier = .init("settings.account.openPage")
    setAccessibilityIdentifier("settings.account.openPage")
    avatarView.identifier = .init("settings.account.avatar")
    avatarView.imageScaling = .scaleProportionallyUpOrDown
    nameField.identifier = .init("settings.profile.name")
    nameField.font = .systemFont(ofSize: 16, weight: .medium)
    bioField.identifier = .init("settings.account.bio")
    bioField.font = .systemFont(ofSize: 13)
    for field in [nameField, bioField] {
      field.lineBreakMode = .byTruncatingTail
      field.maximumNumberOfLines = 1
    }
    // The button is the only accessible element; children merely draw the
    // identity and are not separate focusable actions.
    for view in [avatarView, nameField, bioField, chevron] as [NSView] {
      view.setAccessibilityElement(false)
      addSubview(view)
    }
  }
  required init?(coder: NSCoder) { nil }
  override var intrinsicContentSize: NSSize {
    NSSize(width: NSView.noIntrinsicMetric, height: 60)
  }
  override var focusRingMaskBounds: NSRect { bounds.insetBy(dx: 1, dy: 1) }
  override func drawFocusRingMask() {
    NSColor.black.setFill()
    NSBezierPath(roundedRect: focusRingMaskBounds, xRadius: 6, yRadius: 6).fill()
  }
  override func hitTest(_ point: NSPoint) -> NSView? {
    super.hitTest(point) == nil ? nil : self
  }
  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    trackingAreas.forEach(removeTrackingArea)
    addTrackingArea(NSTrackingArea(rect: .zero,
      options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
  }
  override func mouseEntered(with event: NSEvent) { pointerInside = true; needsDisplay = true }
  override func mouseExited(with event: NSEvent) { pointerInside = false; needsDisplay = true }
  override func viewWillMove(toWindow newWindow: NSWindow?) {
    pointerInside = false
    super.viewWillMove(toWindow: newWindow)
  }
  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    refreshStyle()
  }
  func update(name: String, bio: String, avatar: NSImage?, action: String, enabled: Bool) {
    nameField.stringValue = name
    bioField.stringValue = bio
    bioField.isHidden = bio.isEmpty
    avatarView.image = avatar
    chevron.isHidden = !enabled
    isEnabled = enabled
    setAccessibilityLabel([action, name, bio].filter { !$0.isEmpty }.joined(separator: ", "))
    needsLayout = true
    refreshStyle()
  }
  func refreshStyle() {
    // Account can also be detached during a theme change. Use the actual
    // Settings palette instead of its temporarily inherited Aqua appearance.
    let muted = ModernPalette.muted
    let disabled = muted.blended(withFraction: ModernPalette.increasedContrast ? 0.16 : 0.24,
                                 of: ModernPalette.canvas) ?? muted
    nameField.textColor = isEnabled ? ModernPalette.text : disabled
    bioField.textColor = isEnabled ? muted : disabled
    avatarView.contentTintColor = muted
    chevron.contentTintColor = muted
    if chevron.isHidden == isEnabled { chevron.isHidden = !isEnabled; needsLayout = true }
    needsDisplay = true
  }
  override func layout() {
    super.layout()
    let avatarSize: CGFloat = 44
    let avatarFrame = NSRect(x: 0, y: floor((bounds.height-avatarSize)/2), width: avatarSize, height: avatarSize)
    avatarView.frame = avatarFrame
    let textX = avatarFrame.maxX + ModernSpacing.md
    let glyph = ModernSpacing.icon
    chevron.frame = NSRect(x: max(textX, bounds.width-glyph-ModernSpacing.xs),
                           y: floor((bounds.height-glyph)/2), width: glyph, height: glyph)
    let textWidth = max(0, (chevron.isHidden ? bounds.width : chevron.frame.minX-ModernSpacing.md)-textX)
    let nameHeight: CGFloat = 20
    let bioHeight: CGFloat = 17
    let textHeight = nameHeight + (bioField.isHidden ? 0 : ModernSpacing.xs+bioHeight)
    let bottom = floor((bounds.height-textHeight)/2)
    nameField.frame = NSRect(x: textX, y: bottom+textHeight-nameHeight, width: textWidth, height: nameHeight)
    bioField.frame = NSRect(x: textX, y: bottom, width: textWidth, height: bioHeight)
  }
  override func draw(_ dirtyRect: NSRect) {
    let look = ModernControlColors(self)
    let pointer = window?.isKeyWindow == true && pointerInside
      && window.map { visibleRect.contains(convert($0.mouseLocationOutsideOfEventStream, from: nil)) } == true
    let tint: NSColor? = searchHighlightVisible ? look.accent.withAlphaComponent(0.13)
      : isEnabled && isHighlighted ? look.pressed : isEnabled && pointer ? look.hover : nil
    if let tint {
      let fill = ModernPalette.reduceTransparency ? ModernPalette.opaqueTint(tint, over: ModernPalette.canvas) : tint
      fill.setFill()
      NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
    }
  }
  func highlightForSearch() {
    searchGeneration += 1
    let generation = searchGeneration
    searchHighlightVisible = true
    needsDisplay = true
    DispatchQueue.main.asyncAfter(deadline: .now()+1.15) { [weak self] in
      guard let self, self.searchGeneration == generation else { return }
      self.searchHighlightVisible = false
      self.needsDisplay = true
    }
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
  private let trailingSpace = NSView()
  private var labelFillsRow: NSLayoutConstraint?
  private var labelColumnPreferredWidth: NSLayoutConstraint?
  private var searchGeneration = 0
  private(set) var searchHighlightVisible = false
  var isStacked: Bool { orientation == .vertical }
  /// One optical starting line for the control column. Controls retain their
  /// own natural width and do not stretch all the way to the form edge.
  var controlColumnLeadingX: CGFloat { floor(bounds.width * 0.43) }

  init(title: String, subtitle: String? = nil, controls: [NSView] = [],
       id: String? = nil, stacked: Bool = false) {
    self.controls = controls
    prefersStacked = stacked
    titleField = settingsLabel(title, size: 14)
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
    edgeInsets = NSEdgeInsets(top: ModernSpacing.sm, left: 0,
                              bottom: ModernSpacing.sm, right: 0)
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
      styleSettingsControl(control, textActions: true)
      control.setContentHuggingPriority(.defaultHigh, for: .horizontal)
    }

    addArrangedSubview(labelColumn)
    addArrangedSubview(controlContainer)
    trailingSpace.setAccessibilityElement(false)
    trailingSpace.setContentHuggingPriority(.init(1), for: .horizontal)
    trailingSpace.setContentCompressionResistancePriority(.init(1), for: .horizontal)
    addArrangedSubview(trailingSpace)
    setCustomSpacing(0, after: controlContainer)
    controlContainer.isHidden = controls.isEmpty
    labelFillsRow = labelColumn.widthAnchor.constraint(equalTo: widthAnchor)
    let preferred = labelColumn.widthAnchor.constraint(equalToConstant: 1)
    preferred.priority = .dragThatCannotResizeWindow
    labelColumnPreferredWidth = preferred
    controlContainer.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor).isActive = true
    // A horizontal NSStackView can ignore vertical edgeInsets in its fitting
    // height with centerY alignment. Enforce the design-system clearance on
    // both real columns, rather than relying on an intrinsic-size guess.
    NSLayoutConstraint.activate([
      heightAnchor.constraint(greaterThanOrEqualToConstant: ModernSpacing.compactControl + 2 * ModernSpacing.sm),
      heightAnchor.constraint(greaterThanOrEqualTo: labelColumn.heightAnchor, constant: 2 * ModernSpacing.sm),
      heightAnchor.constraint(greaterThanOrEqualTo: controlContainer.heightAnchor, constant: 2 * ModernSpacing.sm)
    ])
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
      labelColumnPreferredWidth?.isActive = false
      orientation = direction
      alignment = stacked ? .leading : .centerY
      spacing = stacked ? ModernSpacing.sm : ModernSpacing.lg
    }
    labelFillsRow?.isActive = stacked
    // The control column shares a leading alignment; trailing flexible space
    // belongs to the form, not to the selector's hit target.
    labelColumnPreferredWidth?.isActive = !stacked && !controls.isEmpty
    trailingSpace.isHidden = stacked || controls.isEmpty
    let controlDirection: NSUserInterfaceLayoutOrientation = verticalControls ? .vertical : .horizontal
    if controlContainer.orientation != controlDirection {
      controlContainer.orientation = controlDirection
      controlContainer.alignment = verticalControls ? .leading : .centerY
    }
  }

  func refreshControlContrast() {
    let elevated = ModernPalette.increasedContrast
    for control in controls {
      control.needsDisplay = true
      // Preserve the actual NSSwitch; give its silhouette a clearer border
      // when the app opts in, without overriding macOS's switch behavior.
      if let toggle = control as? NSSwitch {
        toggle.wantsLayer = true
        toggle.layer?.cornerRadius = min(10, toggle.bounds.height / 2)
        toggle.layer?.borderWidth = elevated && toggle.isEnabled ? 1 : 0
        toggle.layer?.borderColor = ModernPalette.borderColor(
          dark: ModernPalette.dark, enhanced: true).cgColor
      }
    }
  }

  override func layout() {
    if bounds.width > 0 {
      let visible = controls.filter { !$0.isHidden }
      let preferred = visible.map(preferredWidth).reduce(0, +)
        + CGFloat(max(0, visible.count - 1)) * ModernSpacing.sm
      let viewportWidth = enclosingScrollView.map { max(1,$0.contentView.bounds.width-2*SettingsPageScrollView.contentInset) } ?? bounds.width
      let availableWidth = min(bounds.width, viewportWidth)
      let controlLeading = floor(availableWidth * 0.43)
      let labelWidth = max(1, controlLeading - ModernSpacing.lg)
      if let constraint = labelColumnPreferredWidth, abs(constraint.constant - labelWidth) > 0.1 {
        constraint.constant = labelWidth
      }
      let minLabelWidth: CGFloat = 148
      let stacked = prefersStacked || visible.isEmpty
        || labelWidth < minLabelWidth || preferred + controlLeading > availableWidth
      arrange(stacked: stacked, verticalControls: preferred > availableWidth)
    }
    super.layout()
    refreshControlContrast()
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
