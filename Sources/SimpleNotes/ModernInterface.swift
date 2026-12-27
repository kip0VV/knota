import Cocoa
import SwiftUI

/// Use the bundled bitmap in native alerts instead of the default lazy
/// IconServices representation. On macOS, that XPC service can block a
/// modal window while its first frame is drawn, including on hosted runners.
/// The message, button actions, keyboard behavior and NSAlert itself stay native.
@MainActor private enum NativeAlertIcon {
  static let image: NSImage = {
    if let url = Bundle.main.url(forResource: "AppIcon", withExtension: "icns"),
       let bitmap = NSImage(contentsOf: url), !bitmap.representations.isEmpty {
      return bitmap
    }
    // Minimal explicit fallback for stripped-down native QA bundles. Avoid
    // NSWorkspace/icon(forFile:) and named app icons which re-enter IconServices.
    return NSImage(size: NSSize(width: 64, height: 64), flipped: false) { rect in
      NSColor.controlAccentColor.setFill()
      NSBezierPath(roundedRect: rect.insetBy(dx: 4, dy: 4), xRadius: 12, yRadius: 12).fill()
      NSColor.white.setStroke()
      let sheet = NSBezierPath(roundedRect: rect.insetBy(dx: 18, dy: 14), xRadius: 3, yRadius: 3)
      sheet.lineWidth = 2
      sheet.stroke()
      let lines = NSBezierPath()
      for y in [24.0, 32.0, 40.0] { lines.move(to: NSPoint(x: 25, y: y)); lines.line(to: NSPoint(x: 39, y: y)) }
      lines.lineWidth = 2
      lines.stroke()
      return true
    }
  }()
}

@MainActor func makeKnotaAlert() -> NSAlert {
  let alert = NSAlert()
  alert.icon = NativeAlertIcon.image
  return alert
}

/// knota chrome uses logical macOS points. See docs/design-system.md.
/// Do not apply these to document coordinates, saved layout geometry, or the
/// system's own controls. Optical corrections may use half a grid step.
enum ModernSpacing {
  static let micro: CGFloat = 2
  static let xs: CGFloat = 4
  static let dense: CGFloat = 6
  static let sm: CGFloat = 8
  static let md: CGFloat = 12
  static let lg: CGFloat = 16
  static let xl: CGFloat = 20
  static let xxl: CGFloat = 24
  static let xxxl: CGFloat = 32
  static let panelGap = md
  static let panelInset = lg
  static let sidebarInset = md
  static let rowInset = sm
  static let rowGap = xs
  static let iconGap = sm
  static let controlGap = xs
  static let compactControl: CGFloat = 28
  static let control: CGFloat = 32
  static let icon: CGFloat = 16
  static let menuInset = dense // compact floating menu; equal on all edges
  static let canvasInset = md
}

/// Original AppKit implementation inspired by Notesnook's quiet, flat workspace.
/// No third-party code, artwork, fonts or brand assets are embedded.
enum ModernPalette {
  static var dark: Bool { (NSApp.appearance ?? NSApp.effectiveAppearance).bestMatch(from: [.darkAqua, .aqua]) == .darkAqua }
  static var canvas: NSColor { dark ? GraphitePalette.canvas : color("#FFFFFF") }
  static var surface: NSColor { dark ? GraphitePalette.surface : color("#F7F8FA") }
  static var sidebar: NSColor { dark ? GraphitePalette.sidebar : color("#F0F1F4") }
  // V4 window gutter and home cards share the same existing matte palettes.
  static var workspaceBackground: NSColor {
    color(dark ? (UserDefaults.standard.string(forKey: "appearance") == "matteOrange" ? "#1B1714" : "#171715") : "#E9EAEE")
  }
  static var cardSurface: NSColor { surface }
  static let panelGap = ModernSpacing.panelGap
  static let panelRadius: CGFloat = 16
  // App contrast is a device-local UI preference, not an override of the
  // user's system accessibility preference. AppKit retains ownership of its
  // system high-contrast appearance; our custom chrome opts in separately.
  static let contrastPreferenceKey = "interfaceContrast"
  static func enhancedContrast(preference: String?, system: Bool) -> Bool {
    system || preference == "enhanced"
  }
  static var increasedContrast: Bool {
    enhancedContrast(preference: UserDefaults.standard.string(forKey: contrastPreferenceKey),
      system: NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast)
  }
  static func borderColor(dark: Bool, enhanced: Bool) -> NSColor {
    color(enhanced ? (dark ? "#77776E" : "#767B87") : (dark ? "#393934" : "#E3E5EA"))
  }
  static func primaryText(dark: Bool, enhanced: Bool) -> NSColor {
    color(enhanced ? (dark ? "#FFFFFF" : "#14151A") : (dark ? "#EBE9E2" : "#242630"))
  }
  static func secondaryText(dark: Bool, enhanced: Bool) -> NSColor {
    color(enhanced ? (dark ? "#E2E1D9" : "#30343B") : (dark ? "#A8A7A0" : "#656973"))
  }
  static var line: NSColor { borderColor(dark: dark, enhanced: increasedContrast) }
  static var text: NSColor { primaryText(dark: dark, enhanced: increasedContrast) }
  static var muted: NSColor { secondaryText(dark: dark, enhanced: increasedContrast) }
  // One local profile is active. The persisted choice is applied by its owner
  // only after a successful read/write; colors themselves are never persisted.
  private final class AccentCache: @unchecked Sendable {
    private let lock=NSLock()
    private var choice="default"
    func read()->String { lock.lock(); defer { lock.unlock() }; return choice }
    func write(_ value:String) { lock.lock(); defer { lock.unlock() }; choice=value }
  }
  private static let profileAccentCache=AccentCache()
  static var profileAccentChoice:String {
    get { profileAccentCache.read() }
    set { profileAccentCache.write(newValue) }
  }
  static let accentOptions = [("default", "По умолчанию"), ("system", "Системный"),
    ("violet", "Фиолетовый"), ("blue", "Синий"), ("teal", "Бирюзовый"),
    ("orange", "Оранжевый"), ("pink", "Розовый"),
    ("olive", "Оливковый"), ("sand", "Песочный"), ("rose", "Пыльно-розовый"),
    ("mauve", "Серо-розовый"), ("slate", "Серо-синий"), ("steel", "Стальной"),
    ("lilac", "Лиловый"), ("custom", "Свой цвет")]
  static var accent: NSColor { accent(inDark: dark) }
  static func accent(inDark dark: Bool) -> NSColor {
    resolvedAccent(profileAccentChoice, dark: dark, contrastEnhanced: increasedContrast)
  }
  static func resolvedAccent(_ choice: String, dark: Bool, contrastEnhanced: Bool) -> NSColor {
    let fallback = dark ? (UserDefaults.standard.string(forKey: "appearance") == "matteOrange" ? "#DCA16C" : "#9A85E8") : "#497FE0"
    let swatches = ["violet": "#9A85E8", "blue": "#497FE0", "teal": "#148C86", "orange": "#C97832", "pink": "#C26895", "olive": "#A8AD78", "sand": "#C9AB81", "rose": "#C28F86",
      "mauve": "#A58890", "slate": "#899CBF", "steel": "#7892A1", "lilac": "#B39BC4"]
    let raw: NSColor
    if choice == "system" {
      var resolved: NSColor?
      NSAppearance(named: dark ? .darkAqua : .aqua)?.performAsCurrentDrawingAppearance { resolved = NSColor.controlAccentColor.usingColorSpace(.sRGB) }
      raw = resolved ?? color(fallback)
    } else {
      let hex = choice.count == 7 && choice.first == "#" && choice.dropFirst().allSatisfy(\.isHexDigit) ? choice : (swatches[choice] ?? fallback)
      raw = EditorStyle.color(hex) ?? color(fallback)
    }
    let background = color(dark ? "#262622" : "#F0F1F4")
    let minimum: CGFloat = contrastEnhanced ? 4.5 : 3.0
    guard contrast(raw, background) < minimum else { return raw }
    return color(contrastingHex(raw, over:background, minimum:minimum))
  }
  /// Only generated UI in a reading surface should use this. Authored Markdown
  /// color and the user's chosen reading background stay unchanged.
  static func cssAccent(inDark dark:Bool, background:NSColor, text:Bool = true)->String {
    contrastingHex(accent(inDark:dark), over:background, minimum:text ? 4.5 : 3.0)
  }
  static func rgbHex(_ color:NSColor)->String? {
    guard let rgb=color.usingColorSpace(.sRGB) else { return nil }
    func byte(_ value:CGFloat)->Int { Int((min(1,max(0,value))*255).rounded()) }
    return String(format:"#%02X%02X%02X",byte(rgb.redComponent),byte(rgb.greenComponent),byte(rgb.blueComponent))
  }
  private static func contrastingHex(_ candidate:NSColor, over background:NSColor, minimum:CGFloat)->String {
    let source=rgbHex(candidate) ?? "#497FE0"
    if contrast(color(source),background) >= minimum { return source }
    // CSS and persisted RGB use eight-bit channels; evaluate the quantized
    // output during the search so rounding cannot undo the contrast guarantee.
    let end:NSColor=contrast(.black,background) > contrast(.white,background) ? .black : .white
    var best=rgbHex(end)!, lo:CGFloat=0, hi:CGFloat=1
    for _ in 0..<10 {
      let t=(lo+hi)/2
      let hex=rgbHex(candidate.blended(withFraction:t,of:end) ?? end) ?? best
      if contrast(color(hex),background) >= minimum { best=hex; hi=t } else { lo=t }
    }
    return best
  }
  static func contrast(_ a:NSColor,_ b:NSColor)->CGFloat {
    func luminance(_ c:NSColor)->CGFloat {
      let rgb=c.usingColorSpace(.sRGB) ?? c
      func linear(_ v:CGFloat)->CGFloat { v <= 0.04045 ? v/12.92 : pow((v+0.055)/1.055,2.4) }
      return 0.2126*linear(rgb.redComponent)+0.7152*linear(rgb.greenComponent)+0.0722*linear(rgb.blueComponent)
    }
    let x=luminance(a), y=luminance(b); return (max(x,y)+0.05)/(min(x,y)+0.05)
  }
  static func foreground(on fill:NSColor)->NSColor {
    let darkInk=color("#141414")
    if contrast(darkInk,fill) >= 4.5 { return darkInk }
    return contrast(.black,fill) > contrast(.white,fill) ? .black : .white
  }
  static var accentForeground: NSColor { foreground(on: accent) }
  static var selection: NSColor { accent.withAlphaComponent(dark ? 0.19 : 0.12) }
  static var hover: NSColor { dark ? NSColor.white.withAlphaComponent(0.07) : NSColor.black.withAlphaComponent(0.06) }
  static var pressed: NSColor { dark ? NSColor.white.withAlphaComponent(0.13) : NSColor.black.withAlphaComponent(0.11) }
  static var inactiveSelection: NSColor {
    color(dark ? (UserDefaults.standard.string(forKey: "appearance") == "matteOrange" ? "#41372D" : "#383833") : "#DFE2E8")
  }
  static var reduceTransparency: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency }
  /// Resolve a tint against its known opaque backdrop instead of exposing layers behind a panel.
  static func opaqueTint(_ tint: NSColor, over background: NSColor) -> NSColor {
    guard tint.alphaComponent > 0 else { return background }
    return background.blended(withFraction: tint.alphaComponent, of: tint.withAlphaComponent(1)) ?? background
  }
  static var canvasHex: String { dark ? (UserDefaults.standard.string(forKey: "appearance") == "matteOrange" ? "#211C18" : "#191917") : "#FFFFFF" }
  static var textHex: String { increasedContrast ? (dark ? "#FFFFFF" : "#14151A") : (dark ? "#EBE9E2" : "#242630") }
  static func color(_ hex: String) -> NSColor { EditorStyle.color(hex)! }
}

final class ModernButton: NSButton {
  enum Role { case plain, muted, secondary, primary, danger, menu }
  var role = Role.plain { didSet { needsDisplay = true } }
  var showsSelection = false { didSet { needsDisplay = true } }
  // Settings navigation is a structural selection, not an accent action.
  // Opt in per control; all other buttons preserve their existing state styling.
  var usesNeutralSelection = false { didSet { needsDisplay = true } }
  var usesCompactSettingsStyle = false {
    didSet { invalidateIntrinsicContentSize(); needsDisplay = true }
  }
  var compactTitlebar = false { didSet { invalidateIntrinsicContentSize(); needsDisplay = true } }
  var iconTintOverride: NSColor? { didSet { needsDisplay = true } }
  private var hovering = false
  private var pointerPressing = false

  // The button draws its own chrome, so supply AppKit with the matching focus
  // silhouette. AppKit controls when a keyboard focus ring is shown.
  override class var defaultFocusRingType: NSFocusRingType { .default }
  override var focusRingMaskBounds: NSRect { bounds.insetBy(dx: 2, dy: 2) }
  override func drawFocusRingMask() {
    NSColor.black.setFill()
    NSBezierPath(roundedRect: focusRingMaskBounds, xRadius: 6, yRadius: 6).fill()
  }

  /// Compact signed header commands share the exact same measured footprint.
  /// Selection is a persistent, neutral mode only when explicitly requested.
  func configureCompactCommand(selectedState: Bool = false) {
    role = .plain
    font = .systemFont(ofSize: 12, weight: .medium)
    isBordered = false
    controlSize = .small
    compactTitlebar = true
    showsSelection = selectedState
    imagePosition = .imageLeading
    setButtonType(selectedState ? .pushOnPushOff : .momentaryChange)
    setContentHuggingPriority(.required, for: .horizontal)
    setContentCompressionResistancePriority(.required, for: .horizontal)
  }

  func compactCommandWidth(for title: String, iconOnly: Bool = false) -> CGFloat {
    let height = max(ModernSpacing.compactControl, (font?.pointSize ?? 12) + ModernSpacing.lg)
    if iconOnly || title.isEmpty { return height }
    return measureLabel(title) + 2 * horizontalContentPadding + ModernSpacing.icon + ModernSpacing.xs
  }

  static func menuTrigger(_ label: String, target: AnyObject?, action: Selector?) -> ModernButton {
    let button = ModernButton(title: "", target: target, action: action)
    button.role = .menu
    button.setButtonType(.momentaryChange)
    button.isBordered = false
    button.focusRingType = .default
    button.setAccessibilityLabel(label)
    button.toolTip = label
    return button
  }

  private var isActiveWindow: Bool { window?.isKeyWindow == true && NSApp.isActive }
  private var containsPointer: Bool {
    guard let window = window else { return false }
    return visibleRect.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil))
  }
  private var isHovering: Bool { isEnabled && isActiveWindow && hovering && containsPointer }
  private var isPressing: Bool {
    guard isEnabled, isActiveWindow else { return false }
    // Menu anchors ignore stale native NSButton state while tracking their popup.
    // The real pointer gesture may still display a momentary down state.
    if role == .menu { return pointerPressing && containsPointer }
    if pointerPressing { return isHighlighted && containsPointer }
    return isHighlighted // AppKit can highlight keyboard/key-equivalent activation too.
  }
  var hasTransientHighlight: Bool { isHovering || isPressing }
  var hasPersistentSelection: Bool { role != .menu && showsSelection && state == .on }
  func resetTransientHighlight() {
    hovering = false
    pointerPressing = false
    highlight(false)
    needsDisplay = true
  }
  override func viewWillMove(toWindow newWindow: NSWindow?) {
    NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil)
    NotificationCenter.default.removeObserver(self, name: NSWindow.didBecomeKeyNotification, object: nil)
    super.viewWillMove(toWindow: newWindow)
    resetTransientHighlight()
  }
  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if let window = window {
      NotificationCenter.default.addObserver(self, selector: #selector(windowResignedKey(_:)),
        name: NSWindow.didResignKeyNotification, object: window)
      NotificationCenter.default.addObserver(self, selector: #selector(windowBecameKey(_:)),
        name: NSWindow.didBecomeKeyNotification, object: window)
    }
  }
  @objc private func windowResignedKey(_ notification: Notification) { resetTransientHighlight() }
  @objc private func windowBecameKey(_ notification: Notification) { needsDisplay = true }
  override func highlight(_ flag: Bool) {
    super.highlight(flag)
    needsDisplay = true
  }
  override func mouseDown(with event: NSEvent) {
    pointerPressing = true
    needsDisplay = true
    defer { pointerPressing = false; highlight(false); needsDisplay = true }
    super.mouseDown(with: event)
  }
  private var displayTitle: String { imagePosition == .imageOnly || (image != nil && title == "Button") ? "" : title }
  private var hasTrailingImage: Bool { image != nil && !displayTitle.isEmpty && imagePosition == .imageTrailing }
  private var iconWidth: CGFloat { image == nil ? 0 : hasTrailingImage ? 11 : 16 }
  private var iconGap: CGFloat { iconWidth == 0 || displayTitle.isEmpty ? 0 : hasTrailingImage ? ModernSpacing.dense : (compactTitlebar || usesCompactSettingsStyle) ? ModernSpacing.xs : ModernSpacing.iconGap }
  private var horizontalContentPadding: CGFloat { usesCompactSettingsStyle ? ModernSpacing.sm : compactTitlebar ? ModernSpacing.dense : ModernSpacing.md }
  private func measureLabel(_ value: String) -> CGFloat {
    ceil((value as NSString).size(withAttributes: [.font: font ?? NSFont.systemFont(ofSize: 12, weight: .medium)]).width)
  }
  var measuredLabelWidth: CGFloat { measureLabel(displayTitle) }
  private var drawingContentPadding: CGFloat {
    if alignment == .left || compactTitlebar { return horizontalContentPadding }
    // Preserve the existing compact fallback in regular centred buttons
    // whose parent supplies less than their preferred content width.
    if displayTitle.isEmpty { return ModernSpacing.dense }
    let remainingPerSide = (bounds.width - measuredLabelWidth - iconWidth - iconGap) / 2
    return max(ModernSpacing.dense, min(horizontalContentPadding, remainingPerSide))
  }
  var availableTitleWidth: CGFloat {
    max(0, bounds.width - 2 * drawingContentPadding - iconWidth - iconGap)
  }
  override var intrinsicContentSize: NSSize {
    let height: CGFloat = max(controlSize == .small || usesCompactSettingsStyle ? ModernSpacing.compactControl : ModernSpacing.control, (font?.pointSize ?? 12) + ModernSpacing.lg)
    return NSSize(width: displayTitle.isEmpty ? height : measuredLabelWidth + 2 * horizontalContentPadding + iconWidth + iconGap, height: height)
  }
  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    trackingAreas.forEach(removeTrackingArea)
    addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
  }
  override func mouseEntered(with event: NSEvent) { hovering = true; needsDisplay = true }
  override func mouseExited(with event: NSEvent) { hovering = false; needsDisplay = true }
  override func draw(_ dirtyRect: NSRect) {
    let selected = hasPersistentSelection
    let look = ModernControlColors(self)
    let hover = isHovering, pressed = isPressing
    var background: NSColor = .clear
    if ModernDropdown.isPresenting(anchoredAt: self) && isEnabled {
      background = look.accent.withAlphaComponent(0.14)
    } else if role == .primary && isEnabled && isActiveWindow {
      // Brighten rather than darken the fill: the dark label keeps its AA contrast.
      background = look.accent.blended(withFraction: pressed ? 0.18 : hover ? 0.09 : 0,
        of: .white) ?? look.accent
    } else if selected && usesNeutralSelection {
      let opacity = look.modeSelected.alphaComponent + (pressed ? 0.08 : hover ? 0.04 : 0)
      background = look.modeSelected.withAlphaComponent(
        isActiveWindow ? min(1, opacity) : max(0.06, look.modeSelected.alphaComponent - 0.03))
    } else if selected || role == .primary {
      background = isEnabled && isActiveWindow ? look.accent.withAlphaComponent(0.15) : look.modeSelected
      if isEnabled && (hover || pressed) {
        background = look.accent.withAlphaComponent(pressed ? 0.27 : 0.22)
      }
    } else if isEnabled && pressed {
      background = look.pressed
    } else if isEnabled && hover {
      background = look.hover
    } else if role == .secondary {
      background = look.hover
    }
    if background.alphaComponent > 0 {
      if ModernPalette.reduceTransparency {
        background = ModernPalette.opaqueTint(background, over: look.surface)
      }
      background.setFill()
      NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 7, yRadius: 7).fill()
    }
    if ModernPalette.increasedContrast && isEnabled &&
      (role == .secondary || role == .primary || selected || hasTransientHighlight) {
      let outline = NSBezierPath(roundedRect: bounds.insetBy(dx: 1.5, dy: 1.5), xRadius: 7, yRadius: 7)
      (selected && isActiveWindow ? look.accent : look.line).setStroke()
      outline.lineWidth = 1.25; outline.stroke()
    } else if usesCompactSettingsStyle && role == .secondary && isEnabled {
      let outline = NSBezierPath(roundedRect: bounds.insetBy(dx: 1.5, dy: 1.5), xRadius: 6, yRadius: 6)
      look.line.withAlphaComponent(0.65).setStroke(); outline.lineWidth = 0.75; outline.stroke()
    }
    let color: NSColor = !isEnabled ? look.disabled
      : role == .primary && isActiveWindow ? ModernPalette.foreground(on: background) : role == .danger ? .systemRed
      : role == .muted && !hasTransientHighlight && !selected ? look.muted : look.text
    if role == .menu {
      // Draw the dots at natural size. Only a genuine hover/down can tint the
      // backdrop; stale selected or highlighted native state never latches it.
      color.setFill()
      let diameter: CGFloat = 3
      for offset in [-5.0, 0.0, 5.0] {
        let x = bounds.midX + CGFloat(offset) - diameter / 2
        let y = bounds.midY - diameter / 2
        NSBezierPath(ovalIn: NSRect(x: x, y: y, width: diameter, height: diameter)).fill()
      }
      return
    }
    let paragraph = NSMutableParagraphStyle()
    paragraph.lineBreakMode = .byTruncatingTail
    let attributes: [NSAttributedString.Key: Any] = [.font: font ?? NSFont.systemFont(ofSize: 12, weight: .medium),
      .foregroundColor: color, .paragraphStyle: paragraph]
    let textSize = (displayTitle as NSString).size(withAttributes: attributes)
    let horizontalPadding = drawingContentPadding
    let displayedTextWidth = min(measuredLabelWidth, availableTitleWidth)
    let total = displayedTextWidth + iconWidth + iconGap
    var x = alignment == .left ? horizontalPadding : max(horizontalPadding, (bounds.width - total) / 2)
    func drawIcon(at startX: CGFloat) {
      guard let image = image, iconWidth > 0 else { return }
      // Respect the configured symbol's aspect ratio for a fine trailing
      // chevron instead of stretching it into a heavy square V.
      let nativeSize = image.size
      let factor = min(iconWidth / max(1, nativeSize.width), iconWidth / max(1, nativeSize.height))
      let size = NSSize(width: max(1, nativeSize.width * factor), height: max(1, nativeSize.height * factor))
      let iconRect = NSRect(x: startX + (iconWidth - size.width) / 2,
        y: (bounds.height - size.height) / 2, width: size.width, height: size.height)
      // The small disclosure chevron is secondary to the title, not a
      // separate action; retain the entire existing button hit target.
      let iconColor = (isEnabled ? iconTintOverride : nil) ?? (hasTrailingImage && isEnabled && !selected && role != .primary ? look.muted : color)
      let tinted = NSImage(size: size, flipped: false) { rect in
        image.draw(in: rect)
        iconColor.setFill()
        rect.fill(using: .sourceAtop)
        return true
      }
      tinted.draw(in: iconRect)
    }
    if !hasTrailingImage && iconWidth > 0 {
      drawIcon(at: x)
      x += iconWidth + iconGap
    }
    if displayedTextWidth > 0 && !displayTitle.isEmpty {
      (displayTitle as NSString).draw(in: NSRect(x: x, y: (bounds.height - textSize.height) / 2,
        width: displayedTextWidth, height: textSize.height), withAttributes: attributes)
    }
    if hasTrailingImage { drawIcon(at: x + displayedTextWidth + iconGap) }

  }
}

/// The application uses two selection families, not a single filled native
/// bezel: content tabs have one moving underline, tool modes a quiet surface.
/// Preserve NSSegmentedControl's item/cell/target/action/AX model.
final class ModernSegmentedControl: NSSegmentedControl {
  enum Presentation { case tabs, modes, settings }
  var presentation = Presentation.modes {
    didSet { invalidateIntrinsicContentSize(); needsLayout = true; needsDisplay = true; updateIndicator(animated: false) }
  }
  private let indicator = CALayer()
  private var hoverSegment: Int?
  private var pressedSegment: Int?
  private var pressedOrigin: Int?
  private var hoverTracking: NSTrackingArea?
  private var didSetup = false
  private var previousIndicatorSegment = -1
  private var lastBounds = NSRect.zero
  private var accessibilitySegments: [ModernSegmentAccessibility] = []
  static var reduceMotionOverride: Bool?
  static var reduceTransparencyOverride: Bool?

  override var selectedSegment: Int {
    didSet {
      guard oldValue != selectedSegment else { return }
      updateIndicator(animated: true)
      needsDisplay = true
      NSAccessibility.post(element: self, notification: .valueChanged)
      for element in accessibilitySegments { NSAccessibility.post(element: element, notification: .valueChanged) }
    }
  }
  override class var defaultFocusRingType: NSFocusRingType { .default }
  override var focusRingMaskBounds: NSRect { bounds.insetBy(dx: 2, dy: 2) }
  override func drawFocusRingMask() {
    NSColor.black.setFill()
    NSBezierPath(roundedRect: focusRingMaskBounds, xRadius: 6, yRadius: 6).fill()
  }
  private var labelFont: NSFont {
    presentation == .settings ? .systemFont(ofSize: 12, weight: .regular) : (font ?? .systemFont(ofSize: 13, weight: .medium))
  }
  private var active: Bool { window?.isKeyWindow == true && NSApp.isActive }
  private var controlHeight: CGFloat {
    if presentation == .settings { return ModernSpacing.compactControl }
    return max(ModernSpacing.compactControl, ceil(labelFont.ascender - labelFont.descender + labelFont.leading) + ModernSpacing.md)
  }
  private func naturalWidth(_ index: Int) -> CGFloat {
    let label = label(forSegment: index) ?? ""
    let titleWidth = ceil((label as NSString).size(withAttributes: [.font: labelFont]).width)
    let imageWidth: CGFloat = image(forSegment: index) == nil ? 0 : ModernSpacing.icon + (label.isEmpty ? 0 : ModernSpacing.sm)
    let padding = presentation == .settings ? ModernSpacing.sm : ModernSpacing.md
    return max(ModernSpacing.compactControl, titleWidth + imageWidth + 2 * padding)
  }
  override var intrinsicContentSize: NSSize {
    if presentation == .settings {
      let segment = (0..<segmentCount).map(naturalWidth).max() ?? 0
      return NSSize(width: segment * CGFloat(segmentCount) + ModernSpacing.xs, height: controlHeight)
    }
    let width = (0..<segmentCount).reduce(CGFloat.zero) { $0 + naturalWidth($1) }
    return NSSize(width: width + CGFloat(max(0, segmentCount - 1)) * ModernSpacing.xs, height: controlHeight)
  }
  private func segmentFrames() -> [NSRect] {
    guard segmentCount > 0 else { return [] }
    if presentation == .settings {
      // One joined track and balanced segments, with the entire surface
      // represented by the native cell's real keyboard and AX hit regions.
      let width = bounds.width / CGFloat(segmentCount)
      return (0..<segmentCount).map { NSRect(x: bounds.minX + CGFloat($0) * width,
        y: bounds.minY, width: width, height: bounds.height) }
    }
    let natural = (0..<segmentCount).map(naturalWidth)
    let gap = ModernSpacing.xs
    let available = max(0, bounds.width - CGFloat(segmentCount - 1) * gap)
    let total = max(1, natural.reduce(0, +))
    let factor = min(1, available / total)
    let extra = max(0, available - total) / CGFloat(segmentCount)
    var x = bounds.minX
    return natural.map { width in
      let rect = NSRect(x: x, y: bounds.minY, width: width * factor + extra, height: bounds.height)
      x += rect.width + gap
      return rect
    }
  }
  private func index(at point: NSPoint) -> Int? { segmentFrames().firstIndex { $0.contains(point) } }
  fileprivate func accessibleSegmentFrame(_ index: Int) -> NSRect {
    let frames = segmentFrames()
    guard let window, frames.indices.contains(index) else { return .zero }
    return window.convertToScreen(convert(frames[index], to: nil))
  }
  override func isAccessibilityElement() -> Bool { true }
  override func accessibilityRole() -> NSAccessibility.Role? { .radioGroup }
  override func accessibilityChildren() -> [Any]? {
    if accessibilitySegments.count != segmentCount {
      accessibilitySegments = (0..<segmentCount).map { ModernSegmentAccessibility(owner: self, index: $0) }
    }
    return accessibilitySegments
  }
  override func accessibilitySelectedChildren() -> [Any]? {
    (accessibilityChildren() ?? []).compactMap { $0 as? ModernSegmentAccessibility }.filter { $0.isAccessibilitySelected() }
  }
  fileprivate func accessibilityActivate(_ index: Int) -> Bool {
    guard isEnabled, (0..<segmentCount).contains(index), isEnabled(forSegment: index) else { return false }
    activate(index)
    return true
  }
  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if !didSetup {
      didSetup = true; wantsLayer = true; layer?.addSublayer(indicator)
      indicator.cornerRadius = 1; indicator.isHidden = true
      indicator.actions = ["position": NSNull(), "bounds": NSNull(), "backgroundColor": NSNull(), "hidden": NSNull()]
      focusRingType = .default
    }
    NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil)
    NotificationCenter.default.removeObserver(self, name: NSWindow.didBecomeKeyNotification, object: nil)
    if let window {
      NotificationCenter.default.addObserver(self, selector: #selector(windowStateChanged), name: NSWindow.didResignKeyNotification, object: window)
      NotificationCenter.default.addObserver(self, selector: #selector(windowStateChanged), name: NSWindow.didBecomeKeyNotification, object: window)
    }
    updateIndicator(animated: false)
  }
  @objc private func windowStateChanged() { hoverSegment = nil; pressedSegment = nil; pressedOrigin = nil; needsDisplay = true; updateIndicator(animated: false) }
  override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true; updateIndicator(animated: false) }
  override func layout() { super.layout(); if lastBounds != bounds { lastBounds = bounds; updateIndicator(animated: false) } }
  private func updateIndicator(animated: Bool) {
    guard didSetup else { return }
    let frames = segmentFrames()
    guard presentation == .tabs, frames.indices.contains(selectedSegment) else { indicator.isHidden = true; return }
    let selected = frames[selectedSegment]
    let desired = NSRect(x: selected.minX + ModernSpacing.sm, y: bounds.maxY - 3,
      width: max(0, selected.width - 2 * ModernSpacing.sm), height: 2)
    let old = indicator.presentation()?.frame ?? indicator.frame
    let visibleBefore = !indicator.isHidden
    let selectionChanged = previousIndicatorSegment != selectedSegment
    if animated && !selectionChanged && desired == indicator.frame { return }
    previousIndicatorSegment = selectedSegment
    CATransaction.begin(); CATransaction.setDisableActions(true)
    indicator.isHidden = false; indicator.frame = desired
    indicator.backgroundColor = (active && isEnabled ? ModernControlColors(self).accent : ModernControlColors(self).muted).cgColor
    CATransaction.commit()
    indicator.removeAnimation(forKey: "modern.tabs.position")
    let reduceMotion = Self.reduceMotionOverride ?? NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    let reduceTransparency = Self.reduceTransparencyOverride ?? ModernPalette.reduceTransparency
    guard animated && visibleBefore && selectionChanged && !reduceMotion && !reduceTransparency && !old.isEmpty else { return }
    let position = CABasicAnimation(keyPath: "position")
    position.fromValue = CGPoint(x: old.midX, y: old.midY); position.toValue = indicator.position
    let width = CABasicAnimation(keyPath: "bounds.size.width")
    width.fromValue = old.width; width.toValue = desired.width
    let transition = CAAnimationGroup(); transition.animations = [position, width]
    transition.duration = 0.15; transition.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
    indicator.add(transition, forKey: "modern.tabs.position")
  }
  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let hoverTracking { removeTrackingArea(hoverTracking) }
    let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
    hoverTracking = area; addTrackingArea(area)
  }
  override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
  override func mouseMoved(with event: NSEvent) {
    hoverSegment = index(at: convert(event.locationInWindow, from: nil)); needsDisplay = true
  }
  override func mouseExited(with event: NSEvent) { hoverSegment = nil; needsDisplay = true }
  // Native accessibility still operates the individual segments. Explicit
  // hit-testing matches the custom content-sized geometry exactly.
  override func mouseDown(with event: NSEvent) {
    guard isEnabled, let index = index(at: convert(event.locationInWindow, from: nil)), isEnabled(forSegment: index) else { return }
    window?.makeFirstResponder(self)
    pressedOrigin = index; pressedSegment = index; needsDisplay = true
  }
  override func mouseDragged(with event: NSEvent) {
    let hit = index(at: convert(event.locationInWindow, from: nil))
    pressedSegment = hit == pressedOrigin ? hit : nil; needsDisplay = true
  }
  override func mouseUp(with event: NSEvent) {
    let origin = pressedOrigin
    pressedOrigin = nil; pressedSegment = nil; needsDisplay = true
    if let origin, index(at: convert(event.locationInWindow, from: nil)) == origin { activate(origin) }
  }
  private func activate(_ index: Int) {
    guard isEnabled, (0..<segmentCount).contains(index), isEnabled(forSegment: index) else { return }
    switch trackingMode {
    case .selectAny: setSelected(!isSelected(forSegment: index), forSegment: index)
    default: selectedSegment = index
    }
    if let action { _ = NSApp.sendAction(action, to: target, from: self) }
    if trackingMode == .momentary || trackingMode == .momentaryAccelerator { setSelected(false, forSegment: index) }
    updateIndicator(animated: true); needsDisplay = true
  }
  override func keyDown(with event: NSEvent) {
    guard isEnabled else { return }
    let step = [123, 126].contains(event.keyCode) ? -1 : [124, 125].contains(event.keyCode) ? 1 : 0
    if step != 0, segmentCount > 0, event.modifierFlags.intersection([.command, .option, .control]).isEmpty {
      var index = max(0, selectedSegment)
      for _ in 0..<segmentCount { index = (index + step + segmentCount) % segmentCount; if isEnabled(forSegment: index) { activate(index); break } }
    } else if [36, 49, 76].contains(event.keyCode), event.modifierFlags.intersection([.command, .option, .control]).isEmpty,
              selectedSegment >= 0 { activate(selectedSegment) }
    else { super.keyDown(with: event) }
  }
  override func draw(_ dirtyRect: NSRect) {
    // Native AX or cell-based selection can bypass the Swift property setter.
    if presentation == .tabs && previousIndicatorSegment != selectedSegment { updateIndicator(animated: true) }
    let look = ModernControlColors(self)
    let settings = presentation == .settings
    if settings {
      let track = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 7, yRadius: 7)
      ModernPalette.opaqueTint(look.hover.withAlphaComponent(0.055), over: look.surface).setFill(); track.fill()
      if ModernPalette.increasedContrast { look.line.setStroke(); track.lineWidth = 1; track.stroke() }
    }
    for (index, rect) in segmentFrames().enumerated() where rect.width > 0 {
      let selected = isSelected(forSegment: index), enabled = isEnabled && isEnabled(forSegment: index)
      let hovered = active && hoverSegment == index && enabled, pressed = active && pressedSegment == index && enabled
      let back: NSColor
      if settings && selected {
        back = enabled ? look.accent.withAlphaComponent(pressed ? 0.30 : hovered ? 0.26 : active ? 0.22 : 0.17) : look.modeSelected
      } else {
        back = pressed ? look.pressed : hovered ? look.hover : selected && presentation == .modes ? look.modeSelected : .clear
      }
      if back.alphaComponent > 0 {
        let resolved = (Self.reduceTransparencyOverride ?? ModernPalette.reduceTransparency) ? ModernPalette.opaqueTint(back, over: look.surface) : back
        let tile = NSBezierPath(roundedRect: rect.insetBy(dx: settings ? 2 : 1, dy: 2), xRadius: settings ? 5 : 7, yRadius: settings ? 5 : 7)
        resolved.setFill(); tile.fill()
        if settings && selected && ModernPalette.increasedContrast {
          look.accent.setStroke(); tile.lineWidth = 1; tile.stroke()
        }
      }
      let tint = !enabled ? look.disabled : selected || hovered ? look.text : look.muted
      let paragraph = NSMutableParagraphStyle(); paragraph.alignment = .center; paragraph.lineBreakMode = .byTruncatingTail
      let label = label(forSegment: index) ?? ""
      let attributes: [NSAttributedString.Key: Any] = [.font: labelFont, .foregroundColor: tint, .paragraphStyle: paragraph]
      let size = (label as NSString).size(withAttributes: attributes)
      let image = image(forSegment: index)
      let iconWidth = image == nil ? CGFloat.zero : ModernSpacing.icon
      let textWidth = min(ceil(size.width), max(0, rect.width - ModernSpacing.sm - iconWidth - (image != nil && !label.isEmpty ? ModernSpacing.sm : 0)))
      let gap = image != nil && !label.isEmpty ? ModernSpacing.sm : 0
      var x = rect.midX - (textWidth + iconWidth + gap) / 2
      if let image { ModernControlColors.draw(image, color: tint, in: NSRect(x: x, y: rect.midY - iconWidth / 2, width: iconWidth, height: iconWidth)); x += iconWidth + gap }
      (label as NSString).draw(in: NSRect(x: x, y: rect.midY - size.height / 2, width: textWidth, height: size.height), withAttributes: attributes)
    }
  }
}

/// Native radio semantics with exact custom hit regions rather than the
/// private NSSegmentedCell's differently-sized accessibility rectangles.
private final class ModernSegmentAccessibility: NSAccessibilityElement {
  weak var owner: ModernSegmentedControl?
  let index: Int
  init(owner: ModernSegmentedControl, index: Int) {
    self.owner = owner; self.index = index; super.init()
    setAccessibilityElement(true); setAccessibilityRole(.radioButton); setAccessibilityParent(owner)
  }
  override func accessibilityLabel() -> String? {
    guard let owner, (0..<owner.segmentCount).contains(index) else { return nil }
    return owner.label(forSegment: index) ?? owner.image(forSegment: index)?.accessibilityDescription
  }
  override func accessibilityFrame() -> NSRect { owner?.accessibleSegmentFrame(index) ?? .zero }
  override func isAccessibilitySelected() -> Bool { owner?.isSelected(forSegment: index) == true }
  override func accessibilityValue() -> Any? { NSNumber(value: isAccessibilitySelected()) }
  override func isAccessibilityEnabled() -> Bool { owner?.isEnabled == true && owner?.isEnabled(forSegment: index) == true }
  override func accessibilityPerformPress() -> Bool { owner?.accessibilityActivate(index) == true }
}

/// Resolve chrome against the control's effective appearance. Canvas tools can
/// intentionally be light inside dark chrome; no global accent is overwritten.
struct ModernControlColors {
  let surface, text, muted, line, accent, hover, pressed, modeSelected, disabled: NSColor
  init(_ view: NSView) {
    let dark = view.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    let match = dark == ModernPalette.dark
    surface = match ? ModernPalette.surface : ModernPalette.color(dark ? "#262629" : "#FAFAFB")
    let enhanced = ModernPalette.increasedContrast
    text = ModernPalette.primaryText(dark: dark, enhanced: enhanced)
    muted = ModernPalette.secondaryText(dark: dark, enhanced: enhanced)
    line = match ? ModernPalette.line : ModernPalette.borderColor(dark: dark, enhanced: enhanced)
    accent = ModernPalette.accent(inDark: dark)
    hover = dark ? .white.withAlphaComponent(0.07) : .black.withAlphaComponent(0.05)
    pressed = dark ? .white.withAlphaComponent(0.13) : .black.withAlphaComponent(0.11)
    modeSelected = dark ? .white.withAlphaComponent(0.14) : .black.withAlphaComponent(0.10)
    disabled = muted.blended(withFraction: enhanced ? 0.16 : 0.24, of: surface) ?? muted
  }
  static func draw(_ image: NSImage, color: NSColor, in available: NSRect) {
    let factor = min(available.width / max(1, image.size.width), available.height / max(1, image.size.height))
    let size = NSSize(width: image.size.width * factor, height: image.size.height * factor)
    let rect = NSRect(x: available.midX - size.width / 2, y: available.midY - size.height / 2, width: size.width, height: size.height)
    if !image.isTemplate { image.draw(in: rect); return }
    let tinted = NSImage(size: size, flipped: false) { drawing in
      image.draw(in: drawing); color.setFill(); drawing.fill(using: .sourceAtop); return true
    }
    tinted.draw(in: rect)
  }
}

/// Match AppKit's quiet action hierarchy in the existing SwiftUI day planner.
/// Button still owns its keyboard shortcut and accessibility action.
struct ModernSwiftButtonStyle: ButtonStyle {
  enum Role { case plain, secondary, primary, icon, row }
  var role: Role = .plain
  var accent: Color = Color(nsColor: ModernPalette.accent)
  func makeBody(configuration: Configuration) -> some View { ButtonContent(configuration: configuration, role: role, accent: accent) }
  private struct ButtonContent: View {
    let configuration: Configuration
    let role: Role
    let accent: Color
    @Environment(\.isEnabled) private var enabled
    @Environment(\.isFocused) private var focused
    @Environment(\.controlActiveState) private var windowState
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var hovering = false
    var body: some View {
      let dark = scheme == .dark
      let neutral = dark ? Color.white : Color.black
      let fill: Color = !enabled ? (role == .primary ? neutral.opacity(0.07) : .clear)
        : role == .primary ? accent : configuration.isPressed ? neutral.opacity(0.13)
        : (hovering && windowState != .inactive) ? neutral.opacity(0.07) : role == .secondary ? neutral.opacity(0.045) : .clear
      let foreground: Color = !enabled ? .secondary : role == .primary ? Color(nsColor: ModernPalette.foreground(on: NSColor(accent))) : .primary
      let background = reduceTransparency && fill != .clear
        ? Color(nsColor: ModernPalette.opaqueTint(NSColor(fill), over: ModernPalette.surface)) : fill
      configuration.label
        .foregroundStyle(foreground)
        .padding(.horizontal, role == .icon || role == .row ? 0 : ModernSpacing.md)
        .frame(minHeight: role == .row ? 0 : ModernSpacing.compactControl)
        .background(background, in: RoundedRectangle(cornerRadius: 7))
        .overlay {
          RoundedRectangle(cornerRadius: 7).strokeBorder(
            focused && enabled ? accent : ModernPalette.increasedContrast && enabled && (role == .secondary || role == .primary)
              ? Color(nsColor: ModernPalette.borderColor(dark: dark, enhanced: true)) : .clear,
            lineWidth: ModernPalette.increasedContrast ? 1.8 : 1.25)
            .allowsHitTesting(false)
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onChange(of: windowState) { if $0 == .inactive { hovering=false } }
    }
  }
}

/// Position a SwiftUI form using the same native transient panel as AppKit.
struct ModernSwiftPopupAnchor<Content: View>: NSViewRepresentable {
  @Binding var presented: Bool
  let content: Content
  final class Coordinator {
    let popup=ModernContentPopup()
    var host: NSHostingController<Content>?
  }
  func makeCoordinator() -> Coordinator { Coordinator() }
  func makeNSView(context:Context)->NSView {
    let anchor=NSView(); anchor.setAccessibilityElement(false); return anchor
  }
  func updateNSView(_ anchor:NSView,context:Context) {
    let c=context.coordinator
    guard presented else { c.popup.onClose=nil; c.popup.close(); c.host=nil; return }
    if let host=c.host { host.rootView=content; return }
    guard anchor.window != nil else { return }
    let host=NSHostingController(rootView:content); c.host=host
    c.popup.contentViewController=host; c.popup.contentSize=host.view.fittingSize
    c.popup.onClose={ [weak c] in
      c?.host=nil
      if self.presented { self.presented=false }
    }
    c.popup.show(relativeTo:anchor.bounds,of:anchor,preferredEdge:anchor.isFlipped ? .maxY : .minY)
  }
  static func dismantleNSView(_ view:NSView,coordinator:Coordinator) {
    coordinator.popup.onClose=nil; coordinator.popup.close()
  }
}

/// Shared D-family selector for SwiftUI editing forms. Same native pop-up and
/// action/keyboard/VoiceOver semantics as settings or calendar editors.
final class ModernPickerCoordinator: NSObject {
  var change: ((Int) -> Void)?
  @objc func selected(_ sender: NSPopUpButton) { change?(sender.indexOfSelectedItem) }
}
struct ModernSwiftPicker<Value: Hashable>: NSViewRepresentable {
  let label: String
  let choices: [(String, Value)]
  @Binding var selection: Value
  func makeCoordinator() -> ModernPickerCoordinator { ModernPickerCoordinator() }
  func makeNSView(context: Context) -> ModernPopUpButton {
    let pop = ModernPopUpButton(frame: .zero, pullsDown: false)
    pop.controlSize = .small; pop.font = .systemFont(ofSize: 12, weight: .medium)
    pop.setAccessibilityLabel(label); pop.target = context.coordinator
    pop.action = #selector(ModernPickerCoordinator.selected(_:))
    return pop
  }
  func updateNSView(_ pop: ModernPopUpButton, context: Context) {
    let titles = choices.map(\.0)
    if pop.itemArray.map(\.title) != titles { pop.removeAllItems(); pop.addItems(withTitles: titles); pop.invalidateIntrinsicContentSize() }
    if let index = choices.firstIndex(where: { $0.1 == selection }), pop.indexOfSelectedItem != index { pop.selectItem(at: index) }
    pop.isEnabled = context.environment.isEnabled
    context.coordinator.change = { index in if choices.indices.contains(index) { selection = choices[index].1 } }
    pop.needsDisplay = true
  }
}

final class ModernRowView: NSTableRowView {
  var isLibrarySelection = false
  override func drawSelection(in dirtyRect: NSRect) {
    guard selectionHighlightStyle != .none else { return }
    let activeWindow = window?.isKeyWindow == true && NSApp.isActive
    let fill = activeWindow ? ModernPalette.selection : ModernPalette.inactiveSelection
    var selectionRect = bounds.insetBy(dx: isLibrarySelection ? ModernSpacing.rowInset : ModernSpacing.xs, dy: ModernSpacing.micro)
    if isLibrarySelection, visibleRect.width > 16 {
      // A scrolled row can be wider than its viewport. Keep a real inset
      // from both *visible* edges; never clip the rounded selection at the seam.
      let minX = max(selectionRect.minX, visibleRect.minX + ModernSpacing.rowInset)
      let maxX = min(selectionRect.maxX, visibleRect.maxX - ModernSpacing.rowInset)
      selectionRect.origin.x = minX
      selectionRect.size.width = max(0, maxX - minX)
    }
    guard selectionRect.width > 0 else { return }
    let shape = NSBezierPath(roundedRect: selectionRect, xRadius: 7, yRadius: 7)
    let actualBackdrop = (enclosingScrollView?.documentView as? NSTableView)?.backgroundColor ?? ModernPalette.sidebar
    (ModernPalette.reduceTransparency ? ModernPalette.opaqueTint(fill, over: actualBackdrop) : fill).setFill()
    shape.fill()
    // Selection belongs to the note; the contour denotes keyboard emphasis
    // in the actual table, rather than a permanently saturated leading stripe.
    if activeWindow && isEmphasized {
      ModernPalette.accent.setStroke()
      shape.lineWidth = ModernPalette.increasedContrast ? 2 : 1
      shape.stroke()
    }
  }
}

extension NotesApp {
  /// The attached library meets the editor header on the same semantic plane.
  /// Detached/floating panels keep their former sidebar palette.
  func applyLibrarySurface(standard: Bool) {
    let color = standard ? ModernPalette.surface : ModernPalette.sidebar
    sidebarView?.wantsLayer = true
    sidebarView?.layer?.backgroundColor = color.cgColor
    sidebarView?.layer?.borderWidth = 0
    outline.backgroundColor = color
    outline.needsDisplay = true
  }
  func applyModernChrome() {
    guard let window = window else { return }
    window.backgroundColor = ModernPalette.surface
    window.titlebarAppearsTransparent = true
    window.titleVisibility = .hidden
    let outer = window.contentView
    outer?.wantsLayer = true
    outer?.layer?.backgroundColor = ModernPalette.surface.cgColor
    let main = editorScroll?.superview
    main?.wantsLayer = true
    main?.layer?.backgroundColor = ModernPalette.canvas.cgColor
    applyLibrarySurface(standard: floatingWorkspace?.standardLayout ?? (defaults.object(forKey: "standardWorkspaceLayout") as? Bool ?? true))
    outline.intercellSpacing = NSSize(width: 0, height: ModernSpacing.rowGap)
    outline.rowHeight = 36
    titleField.isBordered = false
    titleField.drawsBackground = false
    titleField.focusRingType = .default
    titleField.layer?.borderWidth = 0
    titleField.textColor = ModernPalette.text
    editorScroll?.borderType = .noBorder
    if editorStyle == nil {
      editor.backgroundColor = ModernPalette.canvas
      editor.textColor = ModernPalette.text
      editor.insertionPointColor = ModernPalette.accent
    }
    previewContainer.wantsLayer = true
    previewContainer.layer?.backgroundColor = editor.backgroundColor.cgColor
    preview?.underPageBackgroundColor = editor.backgroundColor
    searchField.focusRingType = .default
    searchField.bezelStyle = .roundedBezel
    searchField.backgroundColor = ModernPalette.surface
    searchField.textColor = ModernPalette.text
    status.textColor = ModernPalette.muted
    quickStatus.textColor = ModernPalette.muted
    searchStatus.textColor = ModernPalette.muted
    groupingStatus.textColor = ModernPalette.muted
    mode.selectedSegmentBezelColor = ModernPalette.selection
    newNoteButton.image = NSImage(systemSymbolName: "square.and.pencil", accessibilityDescription: "Новая заметка")
    newNoteButton.imagePosition = .imageOnly
    newNoteButton.setAccessibilityLabel("Новая заметка")
    newNoteButton.role = .primary
    menuToggle.image = NSImage(systemSymbolName: "sidebar.right", accessibilityDescription: "Боковое меню")
    menuToggle.imagePosition = .imageOnly
    (saveNoteButton as? ModernButton)?.role = .plain
  }
}
