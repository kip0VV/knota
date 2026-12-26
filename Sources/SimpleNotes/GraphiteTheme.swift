import Cocoa

// Two matte palettes: graphite/blue and warm charcoal/orange.
enum GraphitePalette {
  static var canvas: NSColor { EditorStyle.color(UserDefaults.standard.string(forKey: "appearance") == "matteOrange" ? "#211C18" : "#191917")! }
  static var surface: NSColor { EditorStyle.color(UserDefaults.standard.string(forKey: "appearance") == "matteOrange" ? "#29221D" : "#232321")! }
  static var sidebar: NSColor { EditorStyle.color(UserDefaults.standard.string(forKey: "appearance") == "matteOrange" ? "#302820" : "#262622")! }
  static var line: NSColor { if ModernPalette.increasedContrast { return ModernPalette.borderColor(dark: true, enhanced: true) }; return EditorStyle.color(UserDefaults.standard.string(forKey: "appearance") == "matteOrange" ? "#514032" : "#393934")! }
  static var text: NSColor { if ModernPalette.increasedContrast { return ModernPalette.primaryText(dark: true, enhanced: true) }; return EditorStyle.color(UserDefaults.standard.string(forKey: "appearance") == "matteOrange" ? "#EEE2D6" : "#EBE9E2")! }
  static var muted: NSColor { if ModernPalette.increasedContrast { return ModernPalette.secondaryText(dark: true, enhanced: true) }; return EditorStyle.color(UserDefaults.standard.string(forKey: "appearance") == "matteOrange" ? "#B5A18E" : "#A8A7A0")! }
  static var accent: NSColor { ModernPalette.accent(inDark: true) }
  static var selection: NSColor { ModernPalette.opaqueTint(accent.withAlphaComponent(0.19), over: surface) }
}

final class GraphiteRowView: NSTableRowView {
  override func drawSelection(in dirtyRect: NSRect) {
    guard ["graphite", "matteOrange"].contains(UserDefaults.standard.string(forKey: "appearance") ?? "") else {
      super.drawSelection(in: dirtyRect)
      return
    }
    guard selectionHighlightStyle != .none else { return }
    let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 4, dy: 2), xRadius: 6, yRadius: 6)
    GraphitePalette.selection.setFill()
    shape.fill()
    GraphitePalette.accent.withAlphaComponent(0.2).setStroke()
    shape.lineWidth = 1
    shape.stroke()
  }
}

extension NotesApp {
  var isGraphite: Bool { defaults.string(forKey: "appearance") == "graphite" }
  var isCustomTheme: Bool { isGraphite || defaults.string(forKey: "appearance") == "matteOrange" }
  var editorBackgroundHex: String { editorStyle?.background ?? ModernPalette.canvasHex }
  var editorForegroundHex: String { editorStyle?.foreground ?? ModernPalette.textHex }

  func applyGraphiteChrome() {
    guard let window = window else { return }
    let graphite = isCustomTheme
    window.backgroundColor = graphite ? GraphitePalette.surface : .windowBackgroundColor
    window.titlebarAppearsTransparent = graphite
    let outer = window.contentView
    outer?.wantsLayer = true
    outer?.layer?.backgroundColor = graphite ? GraphitePalette.surface.cgColor : nil
    let main = editorScroll?.superview
    main?.wantsLayer = true
    main?.layer?.backgroundColor = graphite ? GraphitePalette.surface.cgColor : nil
    sidebarView?.wantsLayer = true
    sidebarView?.layer?.backgroundColor = graphite ? GraphitePalette.sidebar.cgColor : nil
    sidebarView?.layer?.borderColor = graphite ? GraphitePalette.line.cgColor : nil
    sidebarView?.layer?.borderWidth = graphite ? 1 : 0
    outline.backgroundColor = graphite ? GraphitePalette.sidebar : .controlBackgroundColor
    outline.needsDisplay = true
    outline.enumerateAvailableRowViews { row, _ in row.needsDisplay = true }
    titleField.backgroundColor = graphite ? GraphitePalette.canvas : .textBackgroundColor
    titleField.textColor = graphite ? GraphitePalette.text : .labelColor
    titleField.wantsLayer = true
    titleField.layer?.cornerRadius = graphite ? 7 : 0
    titleField.layer?.borderWidth = graphite ? 1 : 0
    titleField.layer?.borderColor = graphite ? GraphitePalette.line.cgColor : nil
    searchField.backgroundColor = graphite ? GraphitePalette.surface : .textBackgroundColor
    searchField.textColor = graphite ? GraphitePalette.text : .labelColor
    headingLabel?.textColor = graphite ? GraphitePalette.text : .labelColor
    status.textColor = graphite ? GraphitePalette.muted : .secondaryLabelColor
    quickStatus.textColor = graphite ? GraphitePalette.muted : .secondaryLabelColor
    func tintControls(_ view: NSView) {
      if let button = view as? NSButton {
        button.contentTintColor = graphite ? GraphitePalette.accent : nil
      }
      view.subviews.forEach(tintControls)
    }
    if let outer = outer { tintControls(outer) }
    mode.selectedSegmentBezelColor = graphite ? GraphitePalette.selection : nil
    editor.selectedTextAttributes = [
      .backgroundColor: graphite ? GraphitePalette.selection : NSColor.selectedTextBackgroundColor,
      .foregroundColor: graphite ? GraphitePalette.text : NSColor.selectedTextColor,
    ]
  }

  func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? {
    let row = ModernRowView()
    row.isLibrarySelection = outlineView === outline
    return row
  }
}
