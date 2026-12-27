import Cocoa
import UniformTypeIdentifiers

/// Presentation data only. Stable route resolution and actual storage belong
/// to the application's adapter; the page never invents historical material.
struct ProfilePageItemDisplay {
  let title: String
  let subtitle: String?
  let systemImage: String
  let isAvailable: Bool

  init(title: String, subtitle: String? = nil, systemImage: String = "doc.text",
       isAvailable: Bool = true) {
    self.title = title; self.subtitle = subtitle; self.systemImage = systemImage
    self.isAvailable = isAvailable
  }
}
struct ProfilePageLoading: Error {}

struct ProfilePageRecentItem {
  let token:String
  let display:ProfilePageItemDisplay
  /// Real content modification date, not a counted activity event.
  let modifiedAt:Date?
}

@MainActor
struct ProfilePageActions {
  let activity: () throws -> ProfileActivitySnapshot
  let resolveActivity: (ProfileActivityEntry) -> ProfilePageItemDisplay
  let openActivity: (ProfileActivityEntry) -> Void
  let recent: () throws -> [ProfilePageRecentItem]
  let openRecent: (String) -> Void
  let save: (ProfilePageDraft) throws -> LocalProfile
  let photoData: (LocalProfile) throws -> Data?
  let reload: () -> Void
  let back: () -> Void
  let account: () -> Void
}

@MainActor private final class ProfileSemanticLabel:NSTextField {
  var isMutedRole=false
  func refreshPalette(){textColor=isMutedRole ? ModernPalette.muted:ModernPalette.text}
  override func viewDidChangeEffectiveAppearance(){super.viewDidChangeEffectiveAppearance();refreshPalette()}
}

@MainActor private func profileLabel(_ string: String, size: CGFloat = 13,
                                      weight: NSFont.Weight = .regular,
                                      muted: Bool = false) -> NSTextField {
  let label = ProfileSemanticLabel(wrappingLabelWithString: string)
  label.font = .systemFont(ofSize: size, weight: weight)
  label.isMutedRole=muted;label.refreshPalette()
  label.maximumNumberOfLines = 0
  label.lineBreakMode = .byWordWrapping
  label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
  return label
}

@MainActor private final class ProfileDocumentView: NSView {
  override var isFlipped: Bool { true }
}

/// Width-limited, independently scrolling main profile/editor columns.
@MainActor private final class ProfileScrollSurface: OverlayThumbScrollView {
  let stack = NSStackView()
  private let body = ProfileDocumentView()
  init(maxWidth: CGFloat, inset: CGFloat) {
    super.init(frame: .zero)
    borderType = .noBorder; drawsBackground = false
    body.translatesAutoresizingMaskIntoConstraints = false
    documentView = body;installOverlayThumb()
    stack.orientation = .vertical; stack.alignment = .leading
    stack.spacing = ModernSpacing.xxl; stack.translatesAutoresizingMaskIntoConstraints = false
    body.addSubview(stack)
    let ideal = stack.widthAnchor.constraint(equalTo: body.widthAnchor, constant: -2 * inset)
    ideal.priority = .defaultHigh
    NSLayoutConstraint.activate([
      body.widthAnchor.constraint(equalTo: contentView.widthAnchor),
      stack.centerXAnchor.constraint(equalTo: body.centerXAnchor), ideal,
      stack.widthAnchor.constraint(lessThanOrEqualToConstant: maxWidth),
      stack.topAnchor.constraint(equalTo: body.topAnchor, constant: inset),
      stack.bottomAnchor.constraint(equalTo: body.bottomAnchor, constant: -ModernSpacing.xxxl)
    ])
  }
  required init?(coder: NSCoder) { nil }
  func append(_ view: NSView, fill: Bool = true) {
    stack.addArrangedSubview(view)
    if fill { view.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true }
  }
  func reset() {
    stack.arrangedSubviews.forEach { stack.removeArrangedSubview($0); $0.removeFromSuperview() }
  }
  func scroll(to point: NSPoint) {
    layoutSubtreeIfNeeded()
    let maxY = max(0, body.bounds.height-contentView.bounds.height)
    contentView.scroll(to: NSPoint(x:0,y:min(maxY,max(0,point.y))))
    reflectScrolledClipView(contentView)
  }
  func reveal(_ view: NSView) {
    guard view.isDescendant(of: body) else { return }
    layoutSubtreeIfNeeded()
    let rect = view.convert(view.bounds, to: body)
    scroll(to: NSPoint(x: 0, y: rect.minY - ModernSpacing.sm))
  }
}

@MainActor private final class ProfileActionsRow: NSStackView {
  private let items: [NSView]
  private let spacer = NSView()
  init(_ controls: [NSView], trailingFrom index: Int? = nil) {
    items = controls
    super.init(frame: .zero)
    orientation = .horizontal; distribution = .fill
    alignment = .centerY; spacing = ModernSpacing.sm
    spacer.setContentHuggingPriority(.init(1),for:.horizontal)
    spacer.setContentCompressionResistancePriority(.init(1),for:.horizontal)
    for (position,control) in controls.enumerated() {
      if position==index { addArrangedSubview(spacer);setCustomSpacing(0,after:spacer) }
      control.setContentHuggingPriority(.defaultHigh, for: .horizontal)
      addArrangedSubview(control)
    }
    if spacer.superview == nil {
      addArrangedSubview(spacer)
      if let last=controls.last { setCustomSpacing(0,after:last) }
    }
  }
  required init?(coder: NSCoder) { nil }
  override func layout() {
    if bounds.width > 0 {
      let visible = items.filter { !$0.isHidden }
      let required = visible.map {
        let intrinsic = $0.intrinsicContentSize.width
        return intrinsic > 0 ? intrinsic : $0.fittingSize.width
      }.reduce(0,+) + CGFloat(max(0,visible.count-1))*spacing
      let vertical = required > bounds.width
      let desired: NSUserInterfaceLayoutOrientation = vertical ? .vertical : .horizontal
      if orientation != desired {
        orientation = desired; alignment = vertical ? .leading : .centerY
        spacer.isHidden=vertical
      }
    }
    super.layout()
  }
}

/// Static annual totals. They are readable by accessibility without
/// advertising an action or opening an unbounded activity history.
@MainActor final class ProfileFigureView:NSView {
  let caption:String
  let number:String
  var stackedText=false {
    didSet {if stackedText != oldValue {invalidateIntrinsicContentSize();needsDisplay=true}}
  }
  init(number:String,caption:String,identifier id:String) {
    self.number=number;self.caption=caption
    super.init(frame:.zero)
    identifier=NSUserInterfaceItemIdentifier(id);setAccessibilityIdentifier(id)
    setAccessibilityElement(true);setAccessibilityRole(.staticText)
    setAccessibilityLabel(caption);setAccessibilityValue(number)
    setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
  }
  required init?(coder:NSCoder){nil}
  override var isFlipped:Bool {true}
  var inlineWidth:CGFloat {
    ceil((number as NSString).size(withAttributes:[.font:NSFont.monospacedDigitSystemFont(ofSize:23,weight:.medium)]).width)
      + ModernSpacing.sm + ceil((caption as NSString).size(withAttributes:[.font:NSFont.systemFont(ofSize:11.5)]).width)
      + 2*ModernSpacing.xs
  }
  override var intrinsicContentSize:NSSize {NSSize(width:inlineWidth,height:stackedText ? 53:34)}
  override func draw(_ dirtyRect:NSRect) {
    let value:[NSAttributedString.Key:Any]=[.font:NSFont.monospacedDigitSystemFont(ofSize:23,weight:.medium),.foregroundColor:number=="—" ? ModernPalette.muted:ModernPalette.text]
    let numberSize=(number as NSString).size(withAttributes:value)
    let paragraph=NSMutableParagraphStyle();paragraph.lineBreakMode = stackedText ? .byWordWrapping:.byTruncatingTail
    let label:[NSAttributedString.Key:Any]=[.font:NSFont.systemFont(ofSize:11.5),.foregroundColor:ModernPalette.muted,.paragraphStyle:paragraph]
    if stackedText {
      (number as NSString).draw(at:NSPoint(x:ModernSpacing.xs,y:0),withAttributes:value)
      (caption as NSString).draw(in:NSRect(x:ModernSpacing.xs,y:29,width:max(0,bounds.width-2*ModernSpacing.xs),height:24),withAttributes:label)
    } else {
      (number as NSString).draw(at:NSPoint(x:ModernSpacing.xs,y:(bounds.height-numberSize.height)/2),withAttributes:value)
      let x=ModernSpacing.xs+ceil(numberSize.width)+ModernSpacing.sm
      let textHeight=(caption as NSString).size(withAttributes:label).height
      (caption as NSString).draw(in:NSRect(x:x,y:(bounds.height-textHeight)/2,width:max(0,bounds.width-x-ModernSpacing.xs),height:textHeight),withAttributes:label)
    }
  }
}

@MainActor private final class ProfileFiguresRow:NSStackView {
  private let figures:NSStackView
  private let buttons:[ProfileFigureView]
  private let spacer=NSView()
  private var preferredFigures:NSLayoutConstraint?
  init(figures buttons:[ProfileFigureView]) {
    figures=NSStackView(views:buttons);self.buttons=buttons
    super.init(frame:.zero)
    orientation = .horizontal;distribution = .fill;alignment = .centerY;spacing=0
    figures.distribution = .fill;figures.spacing=ModernSpacing.lg
    spacer.setContentHuggingPriority(.init(1),for:.horizontal)
    spacer.setContentCompressionResistancePriority(.init(1),for:.horizontal)
    addArrangedSubview(figures);addArrangedSubview(spacer)
    preferredFigures=figures.widthAnchor.constraint(equalToConstant:naturalWidth)
    preferredFigures?.priority = .defaultHigh;preferredFigures?.isActive=true
  }
  required init?(coder:NSCoder){nil}
  private var naturalWidth:CGFloat {
    buttons.reduce(0){$0+$1.inlineWidth}+CGFloat(max(0,buttons.count-1))*ModernSpacing.lg
  }
  override func layout() {
    if bounds.width>0 {
      let inset:CGFloat=bounds.width>=naturalWidth+76 ? 76:0
      if abs(edgeInsets.left-inset)>0.1 {edgeInsets=NSEdgeInsets(top:0,left:inset,bottom:0,right:0)}
      let stacked=bounds.width-inset+1<naturalWidth
      if preferredFigures?.constant != naturalWidth {preferredFigures?.constant=naturalWidth}
      if preferredFigures?.isActive == stacked {preferredFigures?.isActive = !stacked}
      spacer.isHidden=stacked
      figures.distribution=stacked ? .fillEqually:.fill
      figures.spacing=stacked ? ModernSpacing.sm:ModernSpacing.lg
      buttons.forEach{$0.stackedText=stacked}
    }
    super.layout()
  }
}

@MainActor private final class ProfileHeatmapDayButton: NSButton {
  let day: String
  let summary:ProfileActivityDay
  let inspectionText:String
  var isTabStop=false
  var selected=false {didSet {
    guard selected != oldValue else{return}
    state=selected ? .on:.off;setAccessibilityValue(selected ? "Выбранный день":"");needsDisplay=true
  }}
  var didFocus:((String)->Void)?
  var didBlur:(()->Void)?
  var moveFocus:((String,Int)->Void)?
  private var hovering=false
  func setHovered(_ value:Bool) {
    if hovering != value {hovering=value;needsDisplay=true}
  }
  init(summary:ProfileActivityDay,description:String,inspectionText:String,target:AnyObject?,action:Selector?) {
    self.summary=summary;day=summary.day;self.inspectionText=inspectionText
    super.init(frame:.zero)
    title="";self.target=target;self.action=action
    identifier=NSUserInterfaceItemIdentifier("profile.page.day."+day)
    setAccessibilityIdentifier("profile.page.day."+day);setAccessibilityLabel(description)
    setAccessibilityHelp(description);isBordered=false;setButtonType(.momentaryChange);focusRingType = .default
  }
  required init?(coder:NSCoder){nil}
  override var acceptsFirstResponder:Bool { true }
  override var canBecomeKeyView:Bool { isTabStop && isEnabled && !isHiddenOrHasHiddenAncestor }
  override var focusRingMaskBounds:NSRect { bounds.insetBy(dx:0.5,dy:0.5) }
  override func drawFocusRingMask(){NSColor.black.setFill();NSBezierPath(roundedRect:focusRingMaskBounds,xRadius:2,yRadius:2).fill()}
  override func becomeFirstResponder()->Bool {
    let accepted=super.becomeFirstResponder()
    if accepted {didFocus?(day);needsDisplay=true}
    return accepted
  }
  override func resignFirstResponder()->Bool {
    let result=super.resignFirstResponder();if result {needsDisplay=true;didBlur?()};return result
  }
  override func highlight(_ flag:Bool){super.highlight(flag);needsDisplay=true}
  override func keyDown(with event:NSEvent) {
    switch event.keyCode {
    case 123:moveFocus?(day,-7)
    case 124:moveFocus?(day,7)
    case 126:moveFocus?(day,-1)
    case 125:moveFocus?(day,1)
    case 36,49,76:performClick(nil)
    default:super.keyDown(with:event)
    }
  }
  static func fill(for total:Int)->NSColor {
    switch total {
    case 0:return ModernPalette.line
    case 1...2:return ModernPalette.accent.withAlphaComponent(ModernPalette.increasedContrast ? 0.53:0.36)
    default:return ModernPalette.accent.withAlphaComponent(ModernPalette.increasedContrast ? 0.88:0.72)
    }
  }
  override func draw(_ dirtyRect:NSRect) {
    let rect=bounds.insetBy(dx:0.5,dy:0.5)
    let path=NSBezierPath(roundedRect:rect,xRadius:3,yRadius:3)
    if summary.state == .known {
      Self.fill(for:summary.total).setFill();path.fill()
    } else {
      // Unobserved history is quiet and visibly fainter than a known zero;
      // the tooltip and accessible date still say "Before tracking".
      let neutral=ModernPalette.line.withAlphaComponent(ModernPalette.increasedContrast ? 0.54:0.32)
      neutral.setFill();path.fill()
      if ModernPalette.increasedContrast {
        ModernPalette.muted.withAlphaComponent(0.52).setStroke();path.lineWidth=0.65;path.stroke()
      }
    }
    let active=window?.isKeyWindow==true && NSApp.isActive
    let focused=active && window?.firstResponder === self
    if selected || focused || (active && (hovering || isHighlighted)) {
      let fill=summary.state == .known ? Self.fill(for:summary.total):ModernPalette.canvas
      let effective=ModernPalette.opaqueTint(fill,over:ModernPalette.canvas)
      let ink=selected || focused ? ModernPalette.foreground(on:effective):ModernPalette.muted
      ink.setStroke()
      path.lineWidth=(selected || focused) ? (ModernPalette.increasedContrast ? 2:1.55):1;path.stroke()
    }
  }
}

/// Hitless, short-lived inspection bubble inspired by the approved concept.
/// It never adds height to the graph or steals selection/focus.
@MainActor private final class ProfileHeatmapTooltip:NSView {
  private let caption=profileLabel("",size:11,weight:.medium)
  override init(frame:NSRect) {
    super.init(frame:frame)
    identifier=NSUserInterfaceItemIdentifier("profile.page.day.tooltip")
    caption.identifier=NSUserInterfaceItemIdentifier("profile.page.day.inspection")
    caption.maximumNumberOfLines=1;caption.lineBreakMode = .byTruncatingTail
    caption.setAccessibilityElement(false)
    setAccessibilityElement(false)
    wantsLayer=true;layer?.cornerRadius=5;layer?.borderWidth=1
    addSubview(caption);isHidden=true
  }
  required init?(coder:NSCoder){nil}
  override var isFlipped:Bool { true }
  override func hitTest(_ point:NSPoint)->NSView? { nil }
  func show(_ text:String,near anchor:NSRect,in available:NSRect) {
    guard available.width>40 else{isHidden=true;return}
    caption.stringValue=text
    let font=caption.font ?? .systemFont(ofSize:11)
    let ideal=ceil((text as NSString).size(withAttributes:[.font:font]).width)+24
    let width=max(40,min(ideal,available.width-2))
    let height:CGFloat=24
    let x=max(available.minX+1,min(anchor.midX-width/2,available.maxX-width-1))
    let proposed=anchor.minY-height-3
    let y=proposed>=available.minY ? proposed:min(available.maxY-height,anchor.maxY+3)
    frame=NSRect(x:x,y:max(available.minY,y),width:width,height:height)
    caption.frame=bounds.insetBy(dx:8,dy:5)
    layer?.backgroundColor=ModernPalette.surface.cgColor
    layer?.borderColor=ModernPalette.line.cgColor
    isHidden=false
  }
}

/// Natural recent/task row: a small semantic icon, the real name, optional
/// actual date, one native button hit area and a full accessibility label.
@MainActor private final class ProfileSummaryButton:NSButton {
  private let trailingText:String?
  private let symbol:String
  private let completed:Bool
  private var hovering=false
  init(title:String,date:String?,symbol:String,completed:Bool,id:String,
       target:AnyObject?,action:Selector?,available:Bool=true) {
    trailingText=date;self.symbol=symbol;self.completed=completed
    super.init(frame:.zero);self.title=title;self.target=target;self.action=action
    identifier=NSUserInterfaceItemIdentifier(id);setAccessibilityIdentifier(id)
    setAccessibilityLabel((available ? "Открыть ":"Недоступно: ")+title+(date.map{" · "+$0} ?? ""))
    toolTip=title+(date.map{" · "+$0} ?? "")
    isBordered=false;isEnabled=available;setButtonType(.momentaryChange);focusRingType = .default
  }
  required init?(coder:NSCoder){nil}
  override var intrinsicContentSize:NSSize { NSSize(width:NSView.noIntrinsicMetric,height:ModernSpacing.control) }
  override var acceptsFirstResponder:Bool { isEnabled }
  override var canBecomeKeyView:Bool { isEnabled && !isHiddenOrHasHiddenAncestor }
  override func becomeFirstResponder()->Bool {
    let accepted=super.becomeFirstResponder()
    if accepted { (enclosingScrollView as? ProfileSummaryList)?.reveal(self) }
    return accepted
  }
  override func keyDown(with event:NSEvent) {
    let modifiers=event.modifierFlags.intersection([.command,.control,.option,.shift])
    if modifiers.isEmpty,let list=enclosingScrollView as? ProfileSummaryList {
      switch event.keyCode {
      case 126:list.moveFocus(from:self,step:-1);return
      case 125:list.moveFocus(from:self,step:1);return
      case 36,49,76:if isEnabled && !event.isARepeat { performClick(nil) };return
      default:break
      }
    }
    super.keyDown(with:event)
  }
  override var focusRingMaskBounds:NSRect { bounds.insetBy(dx:1,dy:1) }
  override func drawFocusRingMask(){NSColor.black.setFill();NSBezierPath(roundedRect:focusRingMaskBounds,xRadius:4,yRadius:4).fill()}
  override func updateTrackingAreas() {
    super.updateTrackingAreas();trackingAreas.forEach(removeTrackingArea)
    addTrackingArea(NSTrackingArea(rect:.zero,options:[.activeInKeyWindow,.mouseEnteredAndExited,.inVisibleRect],owner:self))
  }
  override func mouseEntered(with event:NSEvent){hovering=true;needsDisplay=true}
  override func mouseExited(with event:NSEvent){hovering=false;needsDisplay=true}
  override func highlight(_ flag:Bool){super.highlight(flag);needsDisplay=true}
  override func draw(_ dirtyRect:NSRect) {
    let look=ModernControlColors(self)
    if isEnabled && window?.isKeyWindow==true && NSApp.isActive && (hovering || isHighlighted) {
      (isHighlighted ? look.pressed:look.hover).setFill()
      NSBezierPath(roundedRect:bounds.insetBy(dx:1,dy:1),xRadius:4,yRadius:4).fill()
    }
    if let image=NSImage(systemSymbolName:symbol,accessibilityDescription:nil) {
      ModernControlColors.draw(image,color:completed && isEnabled ? look.accent:look.muted,
        in:NSRect(x:2,y:(bounds.height-14)/2,width:14,height:14))
    }
    let textStyle=NSMutableParagraphStyle();textStyle.lineBreakMode = .byTruncatingTail
    let textAttrs:[NSAttributedString.Key:Any]=[.font:NSFont.systemFont(ofSize:13),
      .foregroundColor:isEnabled ? look.text:look.disabled,.paragraphStyle:textStyle]
    let dateAttrs:[NSAttributedString.Key:Any]=[.font:NSFont.systemFont(ofSize:11),.foregroundColor:look.muted]
    let dateWidth=trailingText.map{ceil(($0 as NSString).size(withAttributes:dateAttrs).width)} ?? 0
    let x:CGFloat=22
    let textHeight=(title as NSString).size(withAttributes:textAttrs).height
    let width=max(0,bounds.width-x-(dateWidth>0 ? dateWidth+10:2))
    (title as NSString).draw(in:NSRect(x:x,y:(bounds.height-textHeight)/2,width:width,height:textHeight),withAttributes:textAttrs)
    if let trailingText {
      let height=(trailingText as NSString).size(withAttributes:dateAttrs).height
      (trailingText as NSString).draw(at:NSPoint(x:bounds.width-dateWidth-2,y:(bounds.height-height)/2),withAttributes:dateAttrs)
    }
  }
}

/// Only the real summary rows scroll, not their heading. Use the same
/// draggable accent-only thumb as the library, with room for right-hand dates.
@MainActor private final class ProfileSummaryList:OverlayThumbScrollView {
  private let body=ProfileDocumentView()
  private let rows:[ProfileSummaryButton]
  private var viewportHeight:NSLayoutConstraint?
  private var layingOutRows=false
  private static let rowHeight=ModernSpacing.control
  private static let rowGap=ModernSpacing.xs
  private static let pitch=rowHeight+rowGap

  init(rows:[ProfileSummaryButton],identifier id:String,label:String) {
    self.rows=rows
    super.init(frame:.zero)
    identifier=NSUserInterfaceItemIdentifier(id+".scroll")
    setAccessibilityIdentifier(id+".scroll");setAccessibilityLabel(label)
    borderType = .noBorder;drawsBackground=false;hasHorizontalScroller=false
    scrollerStyle = .overlay;verticalScrollElasticity = .none;horizontalScrollElasticity = .none
    body.identifier=NSUserInterfaceItemIdentifier(id+".document")
    documentView=body
    rows.forEach(body.addSubview)
    viewportHeight=heightAnchor.constraint(equalToConstant:Self.height(for:min(3,rows.count)))
    viewportHeight?.isActive=true
    installOverlayThumb()
    overlayThumb.identifier=NSUserInterfaceItemIdentifier(id+".thumb")
  }
  required init?(coder:NSCoder){nil}
  private static func height(for count:Int)->CGFloat {
    guard count>0 else{return 0}
    return CGFloat(count)*pitch-rowGap
  }
  /// Fit whole rows when space allows. The outer profile still scrolls to the
  /// minimum natural list on short windows, so the list never collapses.
  @discardableResult func fit(availableHeight:CGFloat)->Bool {
    let minimum=min(3,rows.count)
    let fitting=min(rows.count,max(minimum,Int(floor((max(0,availableHeight)+Self.rowGap)/Self.pitch))))
    let height=Self.height(for:fitting)
    guard viewportHeight?.constant != height else{return false}
    viewportHeight?.constant=height;invalidateIntrinsicContentSize()
    return true
  }
  override var intrinsicContentSize:NSSize {
    NSSize(width:NSView.noIntrinsicMetric,height:viewportHeight?.constant ?? Self.height(for:min(3,rows.count)))
  }
  override func layout(){super.layout();layoutRows()}
  override func tile(){super.tile();layoutRows()}
  private func layoutRows() {
    guard !layingOutRows,documentView===body else{return}
    layingOutRows=true;defer{layingOutRows=false}
    let target=NSSize(width:contentView.bounds.width,height:Self.height(for:rows.count))
    if body.frame.size != target {body.setFrameSize(target)}
    // Reserve the shared thumb's thin hit area even when hidden, so dates do
    // not move or collide with the thumb when the window changes height.
    let width=max(0,target.width-thumbHitWidth)
    for (index,row) in rows.enumerated() {
      row.frame=NSRect(x:0,y:CGFloat(index)*Self.pitch,width:width,height:Self.rowHeight)
    }
    restoreOffset(offset)
  }
  var offset:CGFloat {max(0,contentView.bounds.minY)}
  func restoreOffset(_ value:CGFloat) {
    let limit=max(0,body.bounds.height-contentView.bounds.height)
    let clamped=min(limit,max(0,value))
    if abs(contentView.bounds.minY-clamped)>0.01 {contentView.scroll(to:NSPoint(x:0,y:clamped))}
    reflectScrolledClipView(contentView)
  }
  func reveal(_ row:ProfileSummaryButton) {
    guard rows.contains(where:{$0===row}) else{return}
    layoutSubtreeIfNeeded()
    var target=offset
    if row.frame.minY<target {target=row.frame.minY}
    if row.frame.maxY>target+contentView.bounds.height {target=row.frame.maxY-contentView.bounds.height}
    restoreOffset(target)
    // Also reveal the focused row in the outer profile's own scroll surface.
    _=scrollToVisible(convert(row.bounds,from:row))
  }
  func moveFocus(from row:ProfileSummaryButton,step:Int) {
    guard let index=rows.firstIndex(where:{$0===row}) else{return}
    var next=index+step
    while rows.indices.contains(next) {
      if rows[next].isEnabled { _=window?.makeFirstResponder(rows[next]);return }
      next+=step
    }
  }
  override func scrollWheel(with event:NSEvent) {
    let limit=max(0,body.bounds.height-contentView.bounds.height)
    let dy=event.scrollingDeltaY
    // At a list's edge, continue scrolling the page instead of trapping the
    // pointer in a short inner scroll area. Otherwise AppKit handles gestures.
    if limit<=0.5 || (dy>0 && offset<=0.5) || (dy<0 && offset>=limit-0.5) {
      nextResponder?.scrollWheel(with:event)
    } else {super.scrollWheel(with:event)}
  }
}

@MainActor private final class ProfileSummaryColumns:NSStackView {
  private let columns:[NSView]
  private var fullWidths:[NSLayoutConstraint]=[]
  init(_ columns:[NSView]) {
    self.columns=columns
    super.init(frame:.zero)
    identifier=NSUserInterfaceItemIdentifier("profile.page.summary")
    orientation = .horizontal;distribution = .fillEqually;alignment = .top;spacing=ModernSpacing.xxxl
    for column in columns { addArrangedSubview(column) }
    fullWidths=columns.map{$0.widthAnchor.constraint(equalTo:widthAnchor)}
  }
  required init?(coder:NSCoder){nil}
  override func layout() {
    if bounds.width>0 {
      let vertical=columns.count<2 || bounds.width<500
      let direction:NSUserInterfaceLayoutOrientation=vertical ? .vertical:.horizontal
      if orientation != direction {
        fullWidths.forEach{$0.isActive=false}
        orientation=direction;alignment=vertical ? .leading:.top
        distribution=vertical ? .fill:.fillEqually
        spacing=vertical ? ModernSpacing.lg:ModernSpacing.xxxl
        if vertical { fullWidths.forEach{$0.isActive=true} }
      }
    }
    super.layout()
  }
}


/// An annual calendar with fixed-size daily controls. A smaller window clips
/// the same document rather than shrinking cells or dropping older weeks.
@MainActor final class ProfileHeatmapView:OverlayThumbScrollView {
  static let cell:CGFloat=14
  static let gap:CGFloat=3
  private static let monthHeight:CGFloat=14
  private static let monthGap:CGFloat=ModernSpacing.xs
  private static let inset:CGFloat=2
  private static let scrollingRoom:CGFloat=ModernSpacing.md
  private static var cellAreaHeight:CGFloat { 7*cell+6*gap }
  private static var chartHeight:CGFloat { inset+cellAreaHeight+monthGap+monthHeight+scrollingRoom }
  let snapshot:ProfileActivitySnapshot
  private var calendar:Calendar
  private let today:Date
  private let first:Date
  private let body=ProfileDocumentView()
  private var days:[String:ProfileHeatmapDayButton]=[:]
  private var slots:[Int:ProfileHeatmapDayButton]=[:]
  private var monthLabels:[NSTextField]=[]
  private var pointerArea:NSTrackingArea?
  private weak var hoveredButton:ProfileHeatmapDayButton?
  var hoveredDayKey:String? {hoveredButton?.day}
  private(set) var hoverSuppressed=false
  private var hoverTimer:Timer?
  private var hoverObservers:[NSObjectProtocol]=[]
  private var focusScrolling=false
  private enum GestureAxis {case horizontal,vertical}
  private var gestureAxis:GestureAxis?
  private var tabDay:String?
  private var pointerFocusedDay:String?
  private let tooltip=ProfileHeatmapTooltip(frame:.zero)
  private let initialOffset:CGFloat?
  private var didPosition=false
  private var positioning=false
  private var lastRange:CGFloat=0
  private var reflectedViewport:NSRect = .zero
  var selectedDay:String? {didSet {
    guard selectedDay != oldValue else{return}
    if let oldValue {days[oldValue]?.selected=false}
    if let selectedDay {days[selectedDay]?.selected=true}
  }}
  var onSelect:((String?)->Void)?

  init(snapshot:ProfileActivitySnapshot,selectedDay:String?,initialOffset:CGFloat?) {
    self.snapshot=snapshot;self.selectedDay=selectedDay;self.initialOffset=initialOffset
    var cal=Calendar(identifier:.gregorian);cal.locale=Locale(identifier:"ru_RU")
    cal.timeZone=TimeZone(identifier:snapshot.timeZoneID) ?? .current
    cal.firstWeekday=2;cal.minimumDaysInFirstWeek=4;calendar=cal
    let actualToday=Self.parse(snapshot.todayDay,calendar:cal) ?? cal.startOfDay(for:Date())
    today=actualToday
    first=Self.parse(snapshot.periodStartDay,calendar:cal) ?? cal.date(byAdding:.day,value:-364,to:actualToday) ?? actualToday
    super.init(frame:.zero)
    identifier=NSUserInterfaceItemIdentifier("profile.page.heatmap")
    setAccessibilityIdentifier("profile.page.heatmap");setAccessibilityLabel("Активность за последние 365 дней")
    setAccessibilityHelp("Каждая клетка — один день. Более насыщенный цвет означает больше действий. Бледный цвет без данных означает, что учёт ещё не начался. Используйте стрелки для перемещения.")
    borderType = .noBorder;drawsBackground=false
    horizontalScrollElasticity = .none;verticalScrollElasticity = .none
    body.identifier=NSUserInterfaceItemIdentifier("profile.page.heatmap.document")
    buildDays();documentView=body
    installOverlayThumb(vertical:false,horizontal:true)
    horizontalOverlayThumb.identifier=NSUserInterfaceItemIdentifier("profile.page.heatmap.thumb")
    horizontalOverlayThumb.setAccessibilityIdentifier("profile.page.heatmap.thumb")
  }
  required init?(coder:NSCoder){nil}
  deinit{hoverTimer?.invalidate();hoverObservers.forEach(NotificationCenter.default.removeObserver)}
  override var intrinsicContentSize:NSSize {
    NSSize(width:NSView.noIntrinsicMetric,height:Self.chartHeight)
  }
  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    // One stable viewport tracker. The 365 cells are not individually
    // tracked and never recreate mouse areas as the clip moves.
    if pointerArea == nil {
      let area=NSTrackingArea(rect:.zero,options:[.activeInKeyWindow,.mouseMoved,.mouseEnteredAndExited,.inVisibleRect],owner:self)
      pointerArea=area;addTrackingArea(area)
    }
    if hoveredButton != nil,!hoverSuppressed {refreshActualPointer()}
  }
  override func mouseEntered(with event:NSEvent){updatePointer(event.locationInWindow)}
  override func mouseMoved(with event:NSEvent){updatePointer(event.locationInWindow)}
  override func mouseExited(with event:NSEvent){clearHover(restoreFocus:true)}
  override func viewWillMove(toWindow newWindow:NSWindow?) {
    super.viewWillMove(toWindow:newWindow)
    if newWindow !== window {resetPointer();hoverObservers.forEach(NotificationCenter.default.removeObserver);hoverObservers=[]}
  }
  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    guard let window,hoverObservers.isEmpty else{return}
    let center=NotificationCenter.default
    hoverObservers=[center.addObserver(forName:NSWindow.didResignKeyNotification,object:window,queue:.main){[weak self] _ in
      MainActor.assumeIsolated{self?.resetPointer()}
    },center.addObserver(forName:NSApplication.didResignActiveNotification,object:nil,queue:.main){[weak self] _ in
      MainActor.assumeIsolated{self?.resetPointer()}
    }]
  }
  private func resetPointer() {
    hoverTimer?.invalidate();hoverTimer=nil;hoverSuppressed=false;gestureAxis=nil
    clearHover(restoreFocus:false)
  }
  private func buttonAtPointer(_ location:NSPoint)->ProfileHeatmapDayButton? {
    guard window != nil,!isHiddenOrHasHiddenAncestor,
      visibleRect.contains(convert(location,from:nil)),
      contentView.visibleRect.contains(contentView.convert(location,from:nil)) else{return nil}
    let point=body.convert(location,from:nil),pitch=Self.cell+Self.gap
    let x=point.x-Self.inset,y=point.y-Self.inset
    guard x>=0,y>=0,y<Self.cellAreaHeight else{return nil}
    let row=Int(floor(y/pitch)),col=Int(floor(x/pitch))
    guard row<7,let button=slots[col*7+row],button.frame.contains(point) else{return nil}
    return button
  }
  private func updatePointer(_ location:NSPoint) {
    guard !hoverSuppressed else{return}
    let next=buttonAtPointer(location)
    if next===hoveredButton {return}
    hoveredButton?.setHovered(false);hoveredButton=next;next?.setHovered(true)
    if let next {showInspection(next)} else {restoreFocusInspection()}
  }
  private func clearHover(restoreFocus:Bool) {
    hoveredButton?.setHovered(false);hoveredButton=nil
    if restoreFocus && !hoverSuppressed {restoreFocusInspection()} else if !tooltip.isHidden {tooltip.isHidden=true}
  }
  private func refreshActualPointer() {
    guard let window,window.isKeyWindow,NSApp.isActive else{clearHover(restoreFocus:false);return}
    updatePointer(window.mouseLocationOutsideOfEventStream)
  }
  private func suppressHoverForScroll() {
    if !hoverSuppressed {hoverSuppressed=true;clearHover(restoreFocus:false)}
    // One reusable trailing timer, not 365 state changes or a queued job
    // per cell: inspection resumes under the actual pointer after momentum.
    guard window != nil else{return}
    if let hoverTimer {hoverTimer.fireDate=Date().addingTimeInterval(0.1);return}
    let timer=Timer(timeInterval:0.1,repeats:false){[weak self] _ in
      MainActor.assumeIsolated {
        guard let self else{return}
        self.hoverTimer=nil;self.hoverSuppressed=false;self.refreshActualPointer()
      }
    }
    hoverTimer=timer;RunLoop.main.add(timer,forMode:.common)
  }
  static func parse(_ day:String,calendar:Calendar)->Date? {
    let df=DateFormatter();df.locale=Locale(identifier:"en_US_POSIX");df.calendar=calendar
    df.timeZone=calendar.timeZone;df.dateFormat="yyyy-MM-dd";return df.date(from:day)
  }
  static func key(_ date:Date,calendar:Calendar)->String {
    let parts=calendar.dateComponents([.year,.month,.day],from:date)
    return String(format:"%04d-%02d-%02d",parts.year ?? 0,parts.month ?? 0,parts.day ?? 0)
  }
  private func description(_ summary:ProfileActivityDay,date:String)->String {
    switch summary.state {
    case .beforeTracking:return date+" · До начала учёта"
    case .outsidePeriod:return date+" · Вне последних 365 дней"
    case .future:return date+" · Будущий день"
    case .known:return "\(date) · Создано заметок: \(summary.created.count) · Изменено заметок: \(summary.edited.count) · Выполнено задач: \(summary.completed.count)"
    }
  }
  private func buildDays() {
    let pitch=Self.cell+Self.gap
    let start=calendar.dateInterval(of:.weekOfYear,for:first)?.start ?? first
    let last=max(0,calendar.dateComponents([.day],from:start,to:today).day ?? 0)
    let columns=last/7+1
    let width=2*Self.inset+CGFloat(columns)*pitch-Self.gap
    body.frame=NSRect(x:0,y:0,width:width,height:Self.chartHeight)
    let short=DateFormatter();short.locale=Locale(identifier:"ru_RU");short.calendar=calendar;short.timeZone=calendar.timeZone;short.dateFormat="LLL"
    let fullDate=DateFormatter();fullDate.locale=Locale(identifier:"ru_RU");fullDate.calendar=calendar
    fullDate.timeZone=calendar.timeZone;fullDate.dateStyle = .long;fullDate.timeStyle = .none
    let hoverDate=DateFormatter();hoverDate.locale=Locale(identifier:"ru_RU");hoverDate.calendar=calendar
    hoverDate.timeZone=calendar.timeZone;hoverDate.dateFormat="d MMM"
    var months:[(key:String,title:String,x:CGFloat)]=[]
    for index in 0...last {
      guard let date=calendar.date(byAdding:.day,value:index,to:start),date>=first,date<=today else{continue}
      let col=index/7,row=index%7
      let x=Self.inset+CGFloat(col)*pitch
      let key=Self.key(date,calendar:calendar)
      let month=String(key.prefix(7))
      if months.last?.key != month {months.append((month,short.string(from:date),x))}
      let summary=snapshot.daySummary(for:key)
      let count=summary.state == .known ? Self.actionCount(summary.total):"Нет данных"
      let button=ProfileHeatmapDayButton(summary:summary,description:description(summary,date:fullDate.string(from:date)),
        inspectionText:hoverDate.string(from:date)+" · "+count,target:self,action:#selector(clicked(_:)))
      button.frame=NSRect(x:x,y:Self.inset+CGFloat(row)*pitch,width:Self.cell,height:Self.cell)
      button.didFocus={[weak self] key in self?.keyboardFocused(key)}
      button.didBlur={[weak self] in self?.pointerFocusedDay=nil;self?.restoreHoverInspection()}
      button.moveFocus={[weak self] key,step in self?.move(from:key,step:step)}
      button.selected=key==selectedDay;days[key]=button;slots[index]=button;body.addSubview(button)
    }
    var right:CGFloat=0
    for (index,month) in months.enumerated() {
      let label=profileLabel(month.title,size:10.5,muted:true)
      label.maximumNumberOfLines=1;label.lineBreakMode = .byClipping
      let labelWidth=ceil((month.title as NSString).size(withAttributes:[.font:label.font ?? .systemFont(ofSize:10.5)]).width)+4
      let x=min(month.x,width-Self.inset-labelWidth)
      let nextX=index+1<months.count ? months[index+1].x:width
      // A tiny partial month at the edge need not force two labels to overlap.
      guard x>=right,x+labelWidth<=nextX || index==months.count-1 else{continue}
      label.identifier=NSUserInterfaceItemIdentifier("profile.page.month."+month.key)
      label.frame=NSRect(x:x,y:Self.inset+Self.cellAreaHeight+Self.monthGap,width:labelWidth,height:Self.monthHeight)
      label.setAccessibilityElement(false);body.addSubview(label);monthLabels.append(label)
      right=x+labelWidth+Self.gap
    }
    body.addSubview(tooltip,positioned:.above,relativeTo:nil)
    setTabDay(selectedDay.flatMap{days[$0] != nil ? $0:nil} ?? Self.key(today,calendar:calendar))
  }
  private var horizontalRange:CGFloat {max(0,body.bounds.width-contentView.bounds.width)}
  private var horizontalOffset:CGFloat {max(0,contentView.bounds.minX)}
  var offsetForRebuild:CGFloat? {
    guard didPosition,horizontalRange-horizontalOffset>1 else{return nil}
    return horizontalOffset
  }
  /// An initial/newest viewport stays pinned to today on resize. A manually
  /// scrolled viewport keeps its location until explicitly moved again.
  private func positionForViewport() {
    guard !positioning,documentView===body,body.bounds.width>0,contentView.bounds.width>0 else{return}
    positioning=true;defer{positioning=false}
    let range=horizontalRange
    guard !didPosition || abs(range-lastRange)>0.1 else{return}
    let target:CGFloat
    if !didPosition {target=initialOffset.map{min(range,max(0,$0))} ?? range}
    else {target=abs(horizontalOffset-lastRange)<1 ? range:min(range,horizontalOffset)}
    didPosition=true;lastRange=range
    if abs(horizontalOffset-target)>0.1 {scrollHorizontally(to:target)}
  }
  override func layout(){super.layout();positionForViewport()}
  override func tile(){super.tile();positionForViewport()}
  private func scrollHorizontally(to x:CGFloat) {
    let target=min(horizontalRange,max(0,x))
    guard abs(target-contentView.bounds.minX)>0.001 else{return}
    contentView.scroll(to:NSPoint(x:target,y:contentView.bounds.minY))
    // AppKit may already reflect a moved clip. Don't perform the same
    // thumb/visibility update twice for one precise trackpad delta.
    if reflectedViewport != contentView.bounds {reflectScrolledClipView(contentView)}
  }
  func pinToNewest(){scrollHorizontally(to:horizontalRange)}
  override func reflectScrolledClipView(_ clip:NSClipView) {
    super.reflectScrolledClipView(clip)
    if clip===contentView,clip.bounds != reflectedViewport {
      let wasPositioned=reflectedViewport.width>0
      reflectedViewport=clip.bounds
      if focusScrolling {clearHover(restoreFocus:false)}
      else if wasPositioned,window != nil {suppressHoverForScroll()}
      // Only a label crossing an actual clip edge changes visibility.
      for label in monthLabels {
        let hidden=label.frame.minX<clip.bounds.minX-0.1 || label.frame.maxX>clip.bounds.maxX+0.1
        if label.isHidden != hidden {label.isHidden=hidden}
      }
    }
  }
  override func scrollWheel(with event:NSEvent) {
    let dx=event.scrollingDeltaX,dy=event.scrollingDeltaY
    let phased = !event.phase.isEmpty || !event.momentumPhase.isEmpty
    if event.phase.contains(.began) || !phased {gestureAxis=nil}
    let shifted=event.modifierFlags.contains(.shift)
    let candidate:GestureAxis=horizontalRange>0.5 && (shifted || abs(dx)>abs(dy)) ? .horizontal:.vertical
    let axis=gestureAxis ?? candidate
    if phased,gestureAxis==nil,abs(dx)+abs(dy)>0.01 {gestureAxis=axis}
    if axis == .horizontal,horizontalRange>0.5 {
      // The visible thumb is custom and NSScrollView's native horizontal
      // scroller is intentionally absent. Apply actual AppKit pixel deltas
      // to the native clip, including the OS-provided momentum events.
      // Nonprecise wheel events are in lines; one line is one calendar cell.
      let delta=shifted && abs(dx)<0.01 ? dy:dx
      let step=event.hasPreciseScrollingDeltas ? 1:Self.cell+Self.gap
      scrollHorizontally(to:horizontalOffset-delta*step)
    } else {nextResponder?.scrollWheel(with:event)}
    if event.momentumPhase.contains(.ended) || event.momentumPhase.contains(.cancelled) || event.phase.contains(.cancelled) {gestureAxis=nil}
  }
  private func setTabDay(_ key:String) {
    if tabDay==key,days[key]?.isTabStop==true{return}
    if let previous=tabDay {days[previous]?.isTabStop=false}
    tabDay=key;days[key]?.isTabStop=true;window?.recalculateKeyViewLoop()
  }
  private func reveal(_ button:ProfileHeatmapDayButton) {
    let visible=contentView.bounds
    focusScrolling=true;defer{focusScrolling=false}
    if button.frame.minX<visible.minX {scrollHorizontally(to:button.frame.minX-Self.inset)}
    else if button.frame.maxX>visible.maxX {scrollHorizontally(to:button.frame.maxX-visible.width+Self.inset)}
  }
  func focus(day:String, keyboard:Bool=true) {
    guard let button=days[day] else{return}
    pointerFocusedDay=keyboard ? nil:day
    reveal(button);setTabDay(day);window?.makeFirstResponder(button)
    _=scrollToVisible(convert(button.bounds,from:button))
    if !hoverSuppressed { if keyboard {showInspection(button)} else {restoreHoverInspection()} }
  }
  private static func actionCount(_ count:Int)->String {
    let tens=count%100,ones=count%10
    let word=(11...14).contains(tens) ? "действий":ones==1 ? "действие":(2...4).contains(ones) ? "действия":"действий"
    return "\(count) \(word)"
  }
  private func keyboardFocused(_ day:String) {
    guard let button=days[day] else{return}
    setTabDay(day);reveal(button)
    if !hoverSuppressed { if pointerFocusedDay != day {showInspection(button)} else {restoreHoverInspection()} }
  }
  private func showInspection(_ button:ProfileHeatmapDayButton) {
    guard !hoverSuppressed,contentView.bounds.intersects(button.frame) else{if !tooltip.isHidden{tooltip.isHidden=true};return}
    tooltip.show(button.inspectionText,near:button.frame,in:contentView.bounds)
  }
  private func restoreHoverInspection() {
    if let hoveredButton,!hoverSuppressed {showInspection(hoveredButton)}
    else if !tooltip.isHidden {tooltip.isHidden=true}
  }
  private func restoreFocusInspection() {
    if let focused=window?.firstResponder as? ProfileHeatmapDayButton,days[focused.day] === focused,focused.day != pointerFocusedDay,!hoverSuppressed {showInspection(focused)}
    else if !tooltip.isHidden {tooltip.isHidden=true}
  }
  /// A pointer click and a keyboard inspection have different lifetimes.
  /// The selected detail is dismissed by the same outside-click policy as
  /// other transient controls; focus never resurrects a stale hover tooltip.
  func preparePointerDown(_ event:NSEvent)->Bool {
    guard let button=buttonAtPointer(event.locationInWindow) else{return false}
    pointerFocusedDay=button.day
    updatePointer(event.locationInWindow)
    return true
  }
  func dismissInspection() {
    pointerFocusedDay=nil
    resetPointer()
    if let focused=window?.firstResponder as? ProfileHeatmapDayButton,days[focused.day] === focused {
      _=window?.makeFirstResponder(nil)
    }
    if selectedDay != nil {selectedDay=nil;onSelect?(nil)}
  }
  private func move(from day:String,step:Int) {
    guard let date=Self.parse(day,calendar:calendar),let next=calendar.date(byAdding:.day,value:step,to:date) else{return}
    focus(day:Self.key(next,calendar:calendar))
  }
  @objc private func clicked(_ sender:ProfileHeatmapDayButton) {
    focus(day:sender.day,keyboard:pointerFocusedDay != sender.day);selectedDay=selectedDay==sender.day ? nil:sender.day;onSelect?(selectedDay)
  }
}

/// One local, private profile page. The underlying document and editor are
/// owned by the workspace host, and no preference is written until Save.
@MainActor final class ProfilePageView: NSView, NSTextFieldDelegate, PointerDismissibleSurface {
  private let actions: ProfilePageActions
  private var profile: LocalProfile
  private var photoData: Data?
  private var scope: ProfileLibraryScope
  private let main = ProfileScrollSurface(maxWidth: 800, inset: ModernSpacing.xl)
  private let edit = ProfileScrollSurface(maxWidth: 620, inset: ModernSpacing.lg)
  private let editBackdrop = NSView()
  private let editFooter = NSStackView()
  private var snapshot: ProfileActivitySnapshot?
  private var activityFailure: String?
  private var activityLoading = false
  private var recent:[ProfilePageRecentItem]=[]
  private var recentLoading=false
  private var recentFailure:String?
  private var recentList:ProfileSummaryList?
  private var completedList:ProfileSummaryList?
  private var recentRoutes:[String:String]=[:]
  private var selectedDay:String?
  private var heatmap:ProfileHeatmapView?
  private var detail: NSStackView?
  private var activityRoutes:[String:ProfileActivityEntry]=[:]
  private var draft: ProfilePageDraft?
  private var draftBaseline: ProfilePageDraft?
  private var draftInitialPhoto: Data?
  private var editSession: UUID?
  // A known local starting folder avoids reopening a remembered remote or
  // unavailable folder; keep the same chooser and completion handler. Tests
  // can supply their own synthetic folder without exposing personal photos.
  var photoPickerDirectoryURL: URL? = FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask).first
  private var preparedPhoto: Data?
  private var cropGeneration = 0
  private var pendingCrop: DispatchWorkItem?
  private let photoQueue = DispatchQueue(label: "knota.profile-photo", qos: .userInitiated)
  private var photoProcessing = false
  private var editorError: String?
  private var pageError: String?
  private var editName: NSTextField?
  private var editBio: NSTextField?
  private var editSaveButton: NSButton?
  private var editFeedback: NSTextField?
  private var editAvatar: NSImageView?
  private var mainAvatar: NSImageView?
  private var mainName: NSTextField?
  private var mainBio: NSTextField?
  private var zoomSlider: NSSlider?
  private var xSlider: NSSlider?
  private var ySlider: NSSlider?

  init(profile: LocalProfile, photoData: Data? = nil, scope: ProfileLibraryScope,
       actions: ProfilePageActions) {
    self.profile = profile; self.photoData = photoData; self.scope = scope
    self.actions = actions
    super.init(frame: .zero)
    identifier = NSUserInterfaceItemIdentifier("personalProfilePage")
    setAccessibilityIdentifier("profile.page")
    wantsLayer = true; editBackdrop.wantsLayer = true
    layer?.cornerRadius=ModernPalette.panelRadius; layer?.masksToBounds=true
    editBackdrop.layer?.cornerRadius=ModernPalette.panelRadius; editBackdrop.layer?.masksToBounds=true
    editBackdrop.identifier=NSUserInterfaceItemIdentifier("profile.edit.backdrop")
    editFooter.identifier=NSUserInterfaceItemIdentifier("profile.edit.footer")
    edit.stack.identifier=NSUserInterfaceItemIdentifier("profile.edit.formColumn")
    addSubview(main); addSubview(editBackdrop); editBackdrop.addSubview(edit)
    main.stack.spacing=ModernSpacing.md
    editFooter.orientation = .vertical;editFooter.alignment = .leading;editFooter.spacing=ModernSpacing.xs
    editFooter.edgeInsets=NSEdgeInsets(top:ModernSpacing.sm,left:0,bottom:ModernSpacing.sm,right:0)
    editBackdrop.addSubview(editFooter)
    editBackdrop.isHidden = true
    edit.identifier = NSUserInterfaceItemIdentifier("profile.edit")
    refreshAppearance()
    refreshData()
  }
  required init?(coder: NSCoder) { nil }
  override var isFlipped: Bool { true }
  var isEditing: Bool { draft != nil }

  override func layout() {
    super.layout()
    let editing = isEditing
    let sideBySide = editing && bounds.width >= 780
    let panelWidth = sideBySide ? min(360, bounds.width * 0.43) : bounds.width
    let mainWidth = sideBySide ? bounds.width-panelWidth-ModernSpacing.md : bounds.width
    main.frame = NSRect(x:0,y:0,width:max(0,mainWidth),height:bounds.height)
    main.isHidden = editing && !sideBySide
    if !main.isHidden { fitSummaryLists() }
    editBackdrop.isHidden = !editing
    editBackdrop.frame = NSRect(x:sideBySide ? mainWidth+ModernSpacing.md : 0,y:0,
                                width:max(0,panelWidth),height:bounds.height)
    let footerHeight:CGFloat = editFeedback?.isHidden==false ? 88 : 48
    let footerWidth=max(0,min(620,editBackdrop.bounds.width-2*ModernSpacing.lg))
    editFooter.frame=NSRect(x:(editBackdrop.bounds.width-footerWidth)/2,y:0,width:footerWidth,height:min(footerHeight,editBackdrop.bounds.height))
    edit.frame=NSRect(x:0,y:footerHeight,width:editBackdrop.bounds.width,height:max(0,editBackdrop.bounds.height-footerHeight))
  }

  /// All app-facing avatar renderers can use this same compact representation.
  static func avatarImage(profile: LocalProfile, photoData: Data?, size: CGFloat = 80) -> NSImage {
    avatarImage(name:profile.displayName,accentChoice:profile.accent,
                preferences:profile.page,photoData:photoData,size:size)
  }
  static func profileInitial(_ name:String)->String {
    name.trimmingCharacters(in:.whitespacesAndNewlines).first
      .flatMap{String($0).uppercased().first}.map(String.init) ?? "?"
  }
  private static func avatarImage(name:String,accentChoice:String,
                                  preferences:ProfilePagePreferences,
                                  photoData:Data?,size:CGFloat)->NSImage {
    let color=ModernPalette.resolvedAccent(accentChoice,dark:ModernPalette.dark,
      contrastEnhanced:ModernPalette.increasedContrast)
    let photo=photoData.flatMap(NSImage.init(data:))
    let mode=preferences.avatarMode
    let initial=profileInitial(name)
    let ink=ModernPalette.foreground(on:color)
    return NSImage(size:NSSize(width:size,height:size),flipped:false) { rect in
      let path=NSBezierPath(ovalIn:rect)
      NSGraphicsContext.saveGraphicsState(); path.addClip()
      color.setFill(); rect.fill()
      if mode == .photo, let photo {
        let ratio = max(rect.width/max(1,photo.size.width),rect.height/max(1,photo.size.height))
        let rendered = NSSize(width:photo.size.width*ratio,height:photo.size.height*ratio)
        let destination = NSRect(x:rect.midX-rendered.width/2,y:rect.midY-rendered.height/2,
                                 width:rendered.width,height:rendered.height)
        photo.draw(in:destination,from:.zero,operation:.sourceOver,fraction:1)
      } else {
        let attributes:[NSAttributedString.Key:Any]=[.font:NSFont.systemFont(ofSize:size*0.44,weight:.semibold),.foregroundColor:ink]
        let measure=(initial as NSString).size(withAttributes:attributes)
        (initial as NSString).draw(at:NSPoint(x:rect.midX-measure.width/2,y:rect.midY-measure.height/2),
                                  withAttributes:attributes)
      }
      NSGraphicsContext.restoreGraphicsState(); return true
    }
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if window != nil {PointerDismissal.register(self)}
  }
  func pointerDownOutsideSelection(_ event:NSEvent,hit:NSView?) {
    guard !isEditing,let heatmap else{return}
    if PointerDismissal.contains(hit,in:heatmap),heatmap.preparePointerDown(event) {return}
    // The day detail contains real navigation actions; never collapse the
    // layout before a click intended to open one of those entries.
    if let detail,PointerDismissal.contains(hit,in:detail) {
      var target=hit
      while let view=target,view !== detail {
        if view is NSButton {return}
        target=view.superview
      }
    }
    // Scrolling the calendar itself is not an outside click.
    if PointerDismissal.contains(hit,in:heatmap.horizontalOverlayThumb) {return}
    heatmap.dismissInspection()
  }

  func refresh(profile: LocalProfile, photoData: Data?, scope: ProfileLibraryScope) {
    if self.scope != scope || self.profile.id != profile.id {
      discardEditing()
      selectedDay = nil
      heatmap?.pinToNewest();recentList?.restoreOffset(0);completedList?.restoreOffset(0)
    }
    self.profile = profile; self.photoData = photoData; self.scope = scope
    refreshData()
  }
  func refreshAppearance() {
    layer?.backgroundColor = ModernPalette.canvas.cgColor
    editBackdrop.layer?.backgroundColor = ModernPalette.surface.cgColor
    func refreshLabels(in view:NSView) {
      if let label=view as? ProfileSemanticLabel,label !== editFeedback { label.refreshPalette() }
      view.subviews.forEach{refreshLabels(in:$0)}
    }
    refreshLabels(in:editBackdrop)
    if isEditing { updateEditFeedback() }
    updateHero()
    rebuildMain()
  }
  func refreshData() {
    snapshot = nil; activityFailure = nil; activityLoading = false
    do { snapshot = try actions.activity() }
    catch is ProfilePageLoading { activityLoading = true }
    catch { activityFailure = error.localizedDescription }
    recent=[];recentLoading=false;recentFailure=nil
    do { recent=try actions.recent() }
    catch is ProfilePageLoading { recentLoading=true }
    catch { recentFailure=error.localizedDescription }
    rebuildMain()
  }

  private var preferences: ProfilePagePreferences { draft?.preferences ?? profile.page }
  private var previewName: String { draft?.displayName ?? profile.displayName }
  private var previewPhoto: Data? {
    guard let draft else { return photoData }
    switch draft.photoChange {
    case .keep: return draftInitialPhoto
    case .remove: return nil
    case .replace(let bytes): return bytes
    }
  }
  private var avatarAccessibilityLabel:String {
    if preferences.avatarMode == .photo,let previewPhoto,NSImage(data:previewPhoto) != nil {return "Фото профиля"}
    return "Аватар: "+Self.profileInitial(previewName)
  }
  private func avatarView(size: CGFloat,id:String) -> NSImageView {
    let result=NSImageView()
    result.identifier=NSUserInterfaceItemIdentifier(id);result.setAccessibilityIdentifier(id)
    result.imageScaling = .scaleProportionallyUpOrDown
    result.image=Self.avatarImage(name:previewName,accentChoice:profile.accent,
                                  preferences:preferences,photoData:previewPhoto,size:size)
    result.widthAnchor.constraint(equalToConstant:size).isActive=true
    result.heightAnchor.constraint(equalToConstant:size).isActive=true
    result.setAccessibilityLabel(avatarAccessibilityLabel)
    return result
  }
  private func updateHero() {
    mainAvatar?.image=Self.avatarImage(name:previewName,accentChoice:profile.accent,preferences:preferences,
                                      photoData:previewPhoto,size:64)
    editAvatar?.image=Self.avatarImage(name:previewName,accentChoice:profile.accent,preferences:preferences,
                                      photoData:previewPhoto,size:64)
    mainAvatar?.setAccessibilityLabel(avatarAccessibilityLabel)
    editAvatar?.setAccessibilityLabel(avatarAccessibilityLabel)
    mainName?.stringValue=previewName.isEmpty ? "Имя профиля" : previewName
    mainBio?.stringValue=preferences.bio
    mainBio?.isHidden=preferences.bio.isEmpty
  }

  private func command(_ title: String, _ id: String, _ action: Selector,
                       role: ModernButton.Role = .secondary, symbol: String? = nil,
                       tag: Int = 0) -> ModernButton {
    let button=SettingsFormComponents.action(title,id:id,target:self,action:action,role:role)
    button.tag=tag
    if let symbol { button.image=NSImage(systemSymbolName:symbol,accessibilityDescription:nil);button.imagePosition = .imageLeading }
    return button
  }
  private func label(_ text:String, muted:Bool=false)->NSTextField { profileLabel(text,muted:muted) }
  private func append(_ view: NSView, to stack: NSStackView, full: Bool = true) {
    stack.addArrangedSubview(view)
    if full { view.widthAnchor.constraint(equalTo:stack.widthAnchor).isActive=true }
  }
  private func group(_ title: String, subtitle: String? = nil) -> SettingsFormGroup {
    let group=SettingsFormGroup(title:title,subtitle:subtitle)
    main.append(group); return group
  }
  private func rebuildMain() {
    let offset=main.contentView.bounds.origin
    let recentOffset=recentList?.offset ?? 0,completedOffset=completedList?.offset ?? 0
    let focusedDay=(window?.firstResponder as? ProfileHeatmapDayButton)?.day
    let heatmapOffset=heatmap?.offsetForRebuild
    main.reset();activityRoutes=[:];recentRoutes=[:];heatmap=nil;detail=nil
    recentList=nil;completedList=nil
    let backButton=command("Личное пространство","profile.page.back",#selector(back),role:.plain,symbol:"chevron.left")
    backButton.configureCompactCommand();backButton.setAccessibilityLabel("Назад к заметкам")
    let accountButton=command("","profile.page.account",#selector(account),role:.plain,symbol:"gearshape")
    accountButton.configureCompactCommand();accountButton.imagePosition = .imageOnly
    accountButton.setAccessibilityLabel("Настройки учётной записи");accountButton.toolTip="Учётная запись"
    let editButton=command("Изменить","profile.page.edit",#selector(editPage),role:.plain,symbol:"pencil")
    editButton.configureCompactCommand();editButton.iconTintOverride=ModernPalette.accent
    main.append(ProfileActionsRow([backButton,accountButton,editButton],trailingFrom:1))

    let avatar=avatarView(size:64,id:"profile.page.avatar");mainAvatar=avatar
    let name=profileLabel(previewName.isEmpty ? "Имя профиля":previewName,size:24,weight:.medium)
    name.identifier=NSUserInterfaceItemIdentifier("profile.page.name");mainName=name
    let bio=profileLabel(preferences.bio,size:13,muted:true)
    bio.identifier=NSUserInterfaceItemIdentifier("profile.page.bio");bio.isHidden=preferences.bio.isEmpty;mainBio=bio
    let titles=NSStackView(views:[name,bio]);titles.orientation = .vertical;titles.alignment = .leading;titles.spacing=ModernSpacing.xs
    titles.setContentHuggingPriority(.init(1),for:.horizontal)
    for node in [name,bio] {
      node.setContentHuggingPriority(.init(1),for:.horizontal)
      node.widthAnchor.constraint(equalTo:titles.widthAnchor).isActive=true
    }
    let hero=NSStackView(views:[avatar,titles]);hero.distribution = .fill
    hero.alignment = .centerY;hero.spacing=ModernSpacing.md
    main.append(hero)
    titles.widthAnchor.constraint(equalTo:hero.widthAnchor,constant:-(64+ModernSpacing.md)).isActive=true
    main.stack.setCustomSpacing(ModernSpacing.sm,after:hero)
    if let pageError { let field=label(pageError);field.textColor = .systemRed;main.append(field) }
    if preferences.visibleBlocks.contains(.overview) { buildFigures() }
    buildActivityGrid(initialOffset:heatmapOffset)
    buildSummaryColumns()
    fitSummaryLists()
    main.scroll(to:offset)
    recentList?.restoreOffset(recentOffset);completedList?.restoreOffset(completedOffset)
    if let focusedDay { heatmap?.focus(day:focusedDay) }
  }
  private func buildFigures() {
    let counts=snapshot.map{[$0.created.count,$0.edited.count,$0.completed.count]}
    let captions=["Создано заметок","Изменено заметок","Выполнено задач"]
    let ids=["created","edited","tasks"]
    let figures=(0..<3).map { i in
      ProfileFigureView(number:counts.map{String($0[i])} ?? "—",caption:captions[i],identifier:"profile.page.metric."+ids[i])
    }
    main.append(ProfileFiguresRow(figures:figures))
  }

  private func buildActivityGrid(initialOffset:CGFloat?) {
    if activityLoading {
      let loading=profileLabel("Загрузка деятельности…",size:12,muted:true)
      main.append(loading);return
    }
    guard let snapshot else {
      main.append(ProfileActionsRow([
        profileLabel("Статистика недоступна",size:13,muted:true),
        command("Повторить","profile.page.activity.retry",#selector(retry),role:.plain)
      ]))
      if let activityFailure { main.append(label(activityFailure,muted:true)) }
      return
    }

    let section=NSStackView();section.orientation = .vertical;section.alignment = .leading
    section.spacing=ModernSpacing.sm
    let title=profileLabel("Активность",size:15,weight:.medium)
    append(title,to:section)
    let grid=ProfileHeatmapView(snapshot:snapshot,selectedDay:selectedDay,initialOffset:initialOffset);heatmap=grid
    grid.onSelect={[weak self] key in self?.selectDay(key)}
    append(grid,to:section)
    main.append(section)

    let detailStack=NSStackView();detailStack.orientation = .vertical
    detailStack.alignment = .leading;detailStack.spacing=ModernSpacing.xs
    detailStack.identifier=NSUserInterfaceItemIdentifier("profile.page.day.detail");detail=detailStack
    main.append(detailStack)
    main.stack.setCustomSpacing(ModernSpacing.lg,after:section)
    renderDetail()
  }

  private func buildSummaryColumns() {
    var columns:[NSView]=[]
    if !recent.isEmpty || recentLoading || recentFailure != nil {
      let stack=NSStackView();stack.orientation = .vertical;stack.alignment = .leading;stack.spacing=ModernSpacing.xs
      stack.identifier=NSUserInterfaceItemIdentifier("profile.page.recent")
      let heading=profileLabel("Последние записи",size:15,weight:.medium)
      append(heading,to:stack);stack.setCustomSpacing(ModernSpacing.sm,after:heading)
      if recentLoading { append(profileLabel("Загрузка…",size:12,muted:true),to:stack) }
      if recentFailure != nil {
        append(ProfileActionsRow([profileLabel("Недоступны",size:12,muted:true),
          command("Повторить","profile.page.recent.retry",#selector(retry),role:.plain)]),to:stack)
      }
      var buttons:[ProfileSummaryButton]=[]
      for item in recent.prefix(10) {
        let id="profile.page.recent."+item.token;recentRoutes[id]=item.token
        let date=item.modifiedAt.map(Self.shortDateLabel)
        let button=ProfileSummaryButton(title:item.display.title,date:date,symbol:"doc.text",completed:false,
            id:id,target:self,action:#selector(openRecent(_:)),available:item.display.isAvailable)
        let fullDate=item.modifiedAt.map{"Изменено "+Self.dateLabel($0)}
        let tooltip=([item.display.title]+(fullDate.map{[$0]} ?? [])).joined(separator:" · ")
        button.toolTip=tooltip;button.setAccessibilityLabel("Открыть "+tooltip)
        buttons.append(button)
      }
      if !buttons.isEmpty {
        let list=ProfileSummaryList(rows:buttons,identifier:"profile.page.recent",label:"Последние записи")
        recentList=list;append(list,to:stack)
      }
      columns.append(stack)
    }
    if preferences.visibleBlocks.contains(.completed),let snapshot,!snapshot.completed.isEmpty {
      let stack=NSStackView();stack.orientation = .vertical;stack.alignment = .leading;stack.spacing=ModernSpacing.xs
      stack.identifier=NSUserInterfaceItemIdentifier("profile.page.completed")
      let title="Завершено"
      let heading=profileLabel(title,size:15,weight:.medium)
      append(heading,to:stack);stack.setCustomSpacing(ModernSpacing.sm,after:heading)
      var buttons:[ProfileSummaryButton]=[]
      for entry in snapshot.completed.prefix(10) {
        let item=actions.resolveActivity(entry)
        let id="profile.page.activity."+entry.eventID.uuidString;activityRoutes[id]=entry
        let button=ProfileSummaryButton(title:item.title,date:nil,symbol:item.isAvailable ? "checkmark":"exclamationmark.circle",
          completed:item.isAvailable,id:id,target:self,action:#selector(openActivity(_:)),available:item.isAvailable)
        button.toolTip=item.title+" · "+Self.dateLabel(entry.date)
        buttons.append(button)
      }
      let list=ProfileSummaryList(rows:buttons,identifier:"profile.page.completed",label:title)
      completedList=list;append(list,to:stack)
      columns.append(stack)
    }
    if !columns.isEmpty { main.append(ProfileSummaryColumns(columns)) }
  }
  private func fitSummaryLists() {
    guard main.bounds.height>0,let document=main.documentView else{return}
    main.layoutSubtreeIfNeeded()
    // Use each list's top in document coordinates, not the current scroll
    // offset. Resizing the clip changes the budget; scrolling never does.
    for list in [recentList,completedList].compactMap({$0}) {
      let top=list.convert(list.bounds,to:document).minY
      let available=main.contentView.bounds.height-top-ModernSpacing.sm
      if list.fit(availableHeight:available) { main.layoutSubtreeIfNeeded() }
    }
  }
  private static func shortDateLabel(_ date:Date)->String {
    let formatter=DateFormatter();formatter.locale=Locale(identifier:"ru_RU")
    formatter.dateFormat="d MMM";return formatter.string(from:date)
  }

  private func addActivityRows(_ entries:[ProfileActivityEntry],to stack:NSStackView,prefix:String) {
    for entry in entries {
      let item=actions.resolveActivity(entry)
      let id=prefix+entry.eventID.uuidString;activityRoutes[id]=entry
      let title=profileLabel(item.title,size:13,weight:.medium)
      let description=prefix.hasPrefix("profile.page.day.") ? (item.subtitle ?? "") :
        [item.subtitle,Self.dateLabel(entry.date)].compactMap{$0}.joined(separator:" · ")
      let subtitle=profileLabel(description,size:11,muted:true)
      subtitle.isHidden=description.isEmpty
      let labels=NSStackView(views:[title,subtitle]);labels.orientation = .vertical
      labels.alignment = .leading;labels.spacing=ModernSpacing.micro
      labels.setContentHuggingPriority(.init(1),for:.horizontal)
      for field in [title,subtitle] {
        field.setContentHuggingPriority(.init(1),for:.horizontal)
        field.widthAnchor.constraint(equalTo:labels.widthAnchor).isActive=true
      }
      let open=command("",id,#selector(openActivity(_:)),role:.plain,symbol:item.isAvailable ? "arrow.up.right":"exclamationmark.circle")
      open.configureCompactCommand();open.imagePosition = .imageOnly
      open.setAccessibilityLabel((item.isAvailable ? "Открыть ":"Недоступно: ")+item.title)
      open.toolTip=item.isAvailable ? "Открыть материал":"Материал недоступен";open.isEnabled=item.isAvailable
      let row=NSStackView(views:[labels,open]);row.alignment = .centerY;row.distribution = .fill
      row.spacing=ModernSpacing.sm;row.edgeInsets=NSEdgeInsets(top:ModernSpacing.xs,left:0,bottom:ModernSpacing.xs,right:0)
      append(row,to:stack)
      open.trailingAnchor.constraint(equalTo:row.trailingAnchor).isActive=true
    }
  }

  private func selectDay(_ key:String?) {
    selectedDay=key
    renderDetail();fitSummaryLists()
  }
  private func renderDetail() {
    guard let detail,let snapshot else{return}
    detail.arrangedSubviews.forEach{detail.removeArrangedSubview($0);$0.removeFromSuperview()}
    detail.isHidden = selectedDay == nil
    activityRoutes=activityRoutes.filter{!$0.key.hasPrefix("profile.page.day.event.")}
    if let key=selectedDay {
      let day=snapshot.daySummary(for:key)
      append(profileLabel(Self.formatDay(key),size:13,weight:.semibold),to:detail)
      if day.state == .beforeTracking { append(label("До начала учёта",muted:true),to:detail);return }
      if day.state == .outsidePeriod { append(label("Вне последних 365 дней",muted:true),to:detail);return }
      if day.state == .future { append(label("Будущий день",muted:true),to:detail);return }
      if day.total==0 {append(label("В этот день нет действий.",muted:true),to:detail);return}
      for (title,entries) in [("Создано",day.created),("Изменено",day.edited),("Выполнено",day.completed)] where !entries.isEmpty {
        append(profileLabel("\(title) · \(entries.count)",size:12,weight:.medium,muted:true),to:detail)
        addActivityRows(entries,to:detail,prefix:"profile.page.day.event.")
      }
    }
  }
  private static func formatDay(_ day:String)->String {
    var cal=Calendar(identifier:.gregorian);cal.locale=Locale(identifier:"ru_RU");cal.timeZone = .current
    return ProfileHeatmapView.parse(day,calendar:cal).map(dateLabel) ?? day
  }
  private static func dateLabel(_ date:Date)->String {
    let formatter=DateFormatter();formatter.locale=Locale(identifier:"ru_RU")
    formatter.dateStyle = .medium;formatter.timeStyle = .none;return formatter.string(from:date)
  }

  @objc private func back() { actions.back() }
  @objc private func account() { actions.account() }
  @objc private func editPage() { beginEditing() }
  @objc private func retry() { actions.reload();refreshData() }
  @objc private func openRecent(_ sender:NSButton) {
    guard let id=sender.identifier?.rawValue,let token=recentRoutes[id],
          recent.contains(where:{$0.token==token && $0.display.isAvailable}) else{return}
    actions.openRecent(token)
  }
  @objc private func openActivity(_ sender:NSButton) {
    guard let id=sender.identifier?.rawValue,let entry=activityRoutes[id],actions.resolveActivity(entry).isAvailable else{return}
    actions.openActivity(entry)
  }


  // MARK: - Draft editing

  func beginEditing() {
    guard draft == nil else { return }
    // Opening the form is navigation, not an instruction to select or edit a
    // text field. The next explicit Tab or click acquires normal field focus.
    _=window?.makeFirstResponder(nil)
    let value=ProfilePageDraft(profile:profile)
    draft=value;draftBaseline=value;draftInitialPhoto=photoData;editSession=UUID()
    // Already managed photos stay untouched; crop the local source only after
    // an explicit new photo selection.
    preparedPhoto=nil;editorError=nil;pageError=nil
    needsLayout=true;layoutSubtreeIfNeeded()
    rebuildEditor(preserveScroll:false);rebuildMain()
    _=window?.makeFirstResponder(nil)
  }
  private var isDraftDirty:Bool {
    guard let draft,let baseline=draftBaseline else { return false }
    if draft.displayName != baseline.displayName || draft.avatar != baseline.avatar ||
        draft.preferences != baseline.preferences { return true }
    switch draft.photoChange {case .keep:return false;case .remove,.replace:return true}
  }
  func prepareToLeave() -> Bool {
    guard isEditing else{return true}
    guard isDraftDirty || photoProcessing else{discardEditing();return true}
    let alert=makeKnotaAlert()
    alert.messageText="Изменения профиля не сохранены"
    alert.informativeText="Можно продолжить редактирование или отбросить черновик."
    alert.addButton(withTitle:"Продолжить редактирование")
    alert.addButton(withTitle:"Отбросить изменения")
    guard alert.runModal() == .alertSecondButtonReturn else{return false}
    discardEditing();return true
  }
  func discardEditing() {
    guard isEditing else{return}
    cropGeneration+=1;pendingCrop?.cancel();pendingCrop=nil;photoProcessing=false
    draft=nil;draftBaseline=nil;draftInitialPhoto=nil;editSession=nil
    preparedPhoto=nil;editorError=nil
    edit.reset();editFooter.arrangedSubviews.forEach{editFooter.removeArrangedSubview($0);$0.removeFromSuperview()}
    editName=nil;editBio=nil;editSaveButton=nil;editFeedback=nil
    editAvatar=nil;zoomSlider=nil;xSlider=nil;ySlider=nil
    needsLayout=true;layoutSubtreeIfNeeded();refreshData()
  }

  private func editGroup(_ title:String,subtitle:String?=nil)->SettingsFormGroup {
    let group=SettingsFormGroup(title:title,subtitle:subtitle);edit.append(group);return group
  }
  private func editField(_ value:String,id:String,label:String)->NSTextField {
    let field=NSTextField(string:value);field.identifier=NSUserInterfaceItemIdentifier(id)
    field.setAccessibilityIdentifier(id);field.setAccessibilityLabel(label)
    field.delegate=self;field.controlSize = .regular
    return field
  }
  private func rebuildEditor(preserveScroll: Bool = true) {
    guard let draft else{return}
    let offset=preserveScroll ? edit.contentView.bounds.origin:.zero
    let cropValues=(zoomSlider?.doubleValue ?? 1,xSlider?.doubleValue ?? 0,ySlider?.doubleValue ?? 0)
    edit.reset()
    editFooter.arrangedSubviews.forEach{editFooter.removeArrangedSubview($0);$0.removeFromSuperview()}
    edit.append(profileLabel("Изменить профиль",size:20,weight:.semibold))
    let avatar=avatarView(size:64,id:"profile.edit.avatar");editAvatar=avatar;edit.append(avatar,fill:false)
    let identity=editGroup("")
    let name=editField(draft.displayName,id:"profile.edit.name",label:"Имя")
    let bio=editField(draft.preferences.bio,id:"profile.edit.bio",label:"О себе")
    editName=name;editBio=bio
    let nameRow=identity.addRow("Имя",controls:[name],stacked:true)
    name.widthAnchor.constraint(equalTo:nameRow.widthAnchor).isActive=true
    let bioRow=identity.addRow("О себе",subtitle:"Короткая личная подпись, до \(ProfilePagePreferences.maximumBioLength) символов.",controls:[bio],stacked:true)
    bio.widthAnchor.constraint(equalTo:bioRow.widthAnchor).isActive=true
    let avatarGroup=editGroup("Аватар")
    let hasPhoto=draft.preferences.avatarMode == .photo && previewPhoto != nil
    let choose=command(hasPhoto ? "Заменить фото…":"Выбрать фото…","profile.edit.photo.choose",#selector(choosePhoto),symbol:"photo")
    let remove=command("Удалить фото","profile.edit.photo.remove",#selector(removePhoto),role:.plain)
    // A previous profile may carry a hidden or unreadable photo. Preserve it
    // unless the owner explicitly removes or replaces it.
    let hasStoredPhoto=previewPhoto != nil || draft.preferences.photoID != nil
    avatarGroup.addRow("Фото",controls:hasStoredPhoto ? [choose,remove]:[choose],stacked:true)
    if preparedPhoto != nil && draft.preferences.avatarMode == .photo {
      let crop=editGroup("Кадрирование")
      let zoom=slider("profile.edit.photo.zoom",label:"Масштаб",value:cropValues.0,min:1,max:4)
      let x=slider("profile.edit.photo.x",label:"По горизонтали",value:cropValues.1,min:-1,max:1)
      let y=slider("profile.edit.photo.y",label:"По вертикали",value:cropValues.2,min:-1,max:1)
      zoomSlider=zoom;xSlider=x;ySlider=y
      crop.addRow("Масштаб",controls:[zoom]);crop.addRow("По горизонтали",controls:[x]);crop.addRow("По вертикали",controls:[y])
    } else { zoomSlider=nil;xSlider=nil;ySlider=nil }

    let sections=editGroup("На странице")
    for block in [ProfilePageBlock.overview,.completed] {
      guard let index=ProfilePageBlock.allCases.firstIndex(of:block) else{continue}
      let title=block == .overview ? "Итоги деятельности":"Выполненные задачи"
      let toggle=SettingsFormComponents.toggle(title,id:"profile.edit.block."+block.rawValue,
        target:self,action:#selector(blockChanged(_:)),state:draft.preferences.visibleBlocks.contains(block))
      toggle.tag=index;sections.addRow(title,controls:[toggle])
    }
    let feedback=label("");feedback.identifier=NSUserInterfaceItemIdentifier("profile.edit.feedback")
    feedback.maximumNumberOfLines=2;editFeedback=feedback
    editFooter.addArrangedSubview(feedback)
    feedback.widthAnchor.constraint(equalTo:editFooter.widthAnchor).isActive=true
    let save=command("Сохранить","profile.edit.save",#selector(saveEdits),role:.primary)
    editSaveButton=save
    let cancel=command("Отмена","profile.edit.cancel",#selector(cancelEdits),role:.plain)
    let actionsRow=ProfileActionsRow([save,cancel]);editFooter.addArrangedSubview(actionsRow)
    actionsRow.widthAnchor.constraint(equalTo:editFooter.widthAnchor).isActive=true
    updateEditFeedback();layoutSubtreeIfNeeded();edit.scroll(to:offset)
  }
  private func slider(_ id:String,label:String,value:Double,min:Double,max:Double)->NSSlider {
    let slider=NSSlider(value:value,minValue:min,maxValue:max,target:self,action:#selector(cropChanged))
    slider.isContinuous=true;slider.controlSize = .small
    slider.identifier=NSUserInterfaceItemIdentifier(id);slider.setAccessibilityLabel(label)
    slider.widthAnchor.constraint(equalToConstant:136).isActive=true;return slider
  }
  func controlTextDidChange(_ obj:Notification) {
    guard var value=draft else{return}
    value.displayName=editName?.stringValue ?? value.displayName
    value.preferences.bio=editBio?.stringValue ?? value.preferences.bio
    draft=value;updateHero();updateEditFeedback()
  }
  private func updateEditFeedback() {
    guard let draft else{return}
    let trimmed=draft.displayName.trimmingCharacters(in:.whitespacesAndNewlines)
    let valid = !trimmed.isEmpty && trimmed.count<=64 &&
      !trimmed.unicodeScalars.contains(where:{CharacterSet.controlCharacters.contains($0)}) &&
      draft.preferences.bio.count<=ProfilePagePreferences.maximumBioLength &&
      !draft.preferences.bio.unicodeScalars.contains(where:{CharacterSet.controlCharacters.contains($0)})
    editSaveButton?.isEnabled=valid && !photoProcessing
    let message=editorError ?? (photoProcessing ? "Обработка фотографии…" : !valid ? "Проверьте имя и длину подписи.":"")
    let changed=editFeedback?.isHidden != message.isEmpty
    editFeedback?.stringValue=message;editFeedback?.isHidden=message.isEmpty;editFeedback?.toolTip=message
    editFeedback?.textColor=editorError != nil || !valid ? .systemRed:ModernPalette.muted
    if changed { needsLayout=true }
  }
  @objc private func blockChanged(_ sender:NSSwitch) {
    guard var value=draft,ProfilePageBlock.allCases.indices.contains(sender.tag) else{return}
    let block=ProfilePageBlock.allCases[sender.tag]
    guard block == .overview || block == .completed else{return}
    // Preserve all hidden/deprecated preferences, including their order. A
    // visual cleanup must not quietly migrate or delete stored selections.
    if sender.state == .on {
      if !value.preferences.visibleBlocks.contains(block){value.preferences.visibleBlocks.append(block)}
    } else { value.preferences.visibleBlocks.removeAll{$0==block} }
    draft=value;rebuildMain()
  }

  @objc private func choosePhoto() {
    guard let window,draft != nil,let session=editSession else{return}
    let panel=NSOpenPanel();panel.allowedContentTypes=[.image];panel.allowsMultipleSelection=false
    panel.canChooseDirectories=false;panel.canChooseFiles=true
    if let directory=photoPickerDirectoryURL {
      var isDirectory:ObjCBool=false
      if directory.isFileURL && FileManager.default.fileExists(atPath:directory.path,isDirectory:&isDirectory) && isDirectory.boolValue {
        panel.directoryURL=directory
      }
    }
    panel.beginSheetModal(for:window) { [weak self] response in
      guard let self,response == .OK,let url=panel.url,self.draft != nil,self.editSession==session else{return}
      self.photoPickerDirectoryURL=url.deletingLastPathComponent()
      self.beginPhotoImport(from:url)
    }
  }
  /// Called after the real file picker confirms a local image; the original
  /// remains untouched. Preparation/cropping stays in the in-memory draft.
  func beginPhotoImport(from url:URL) {
    guard draft != nil,let session=editSession else{return}
    cropGeneration+=1;let generation=cropGeneration
    pendingCrop?.cancel();photoProcessing=true;editorError=nil;updateEditFeedback()
    photoQueue.async { [weak self] in
      let result=Result{() throws -> (Data,Data) in
        let prepared=try ProfileAvatarPhoto.prepare(url:url)
        return (prepared,try ProfileAvatarPhoto.crop(prepared,zoom:1))
      }
      DispatchQueue.main.async { [weak self] in
        guard let self,self.cropGeneration==generation,self.editSession==session,var value=self.draft else{return}
        self.photoProcessing=false
        do {
          let (source,cropped)=try result.get()
          self.preparedPhoto=source;value.photoChange = .replace(cropped);value.preferences.avatarMode = .photo
          self.draft=value;self.editorError=nil
          self.zoomSlider=nil;self.xSlider=nil;self.ySlider=nil;self.rebuildEditor()
        } catch { self.editorError=error.localizedDescription;self.updateEditFeedback() }
        self.updateHero()
      }
    }
  }
  @objc private func removePhoto() {
    guard var value=draft else{return}
    pendingCrop?.cancel();pendingCrop=nil;cropGeneration+=1;photoProcessing=false
    preparedPhoto=nil;value.photoChange = .remove;value.preferences.photoID=nil
    value.preferences.avatarMode = .initials
    draft=value;editorError=nil;rebuildEditor();updateHero()
  }
  @objc private func cropChanged() {
    guard let source=preparedPhoto,draft != nil else{return}
    let zoom=zoomSlider?.doubleValue ?? 1,x=xSlider?.doubleValue ?? 0,y=ySlider?.doubleValue ?? 0
    cropGeneration+=1;let generation=cropGeneration
    pendingCrop?.cancel();photoProcessing=true;editorError=nil;updateEditFeedback()
    let item=DispatchWorkItem{[weak self] in
      let result=Result{try ProfileAvatarPhoto.crop(source,zoom:zoom,offsetX:x,offsetY:y)}
      DispatchQueue.main.async { [weak self] in
        guard let self,self.cropGeneration==generation,var value=self.draft else{return}
        self.photoProcessing=false
        do {
          value.photoChange = .replace(try result.get());self.draft=value;self.editorError=nil
        } catch { self.editorError=error.localizedDescription }
        self.updateHero();self.updateEditFeedback()
      }
    }
    pendingCrop=item;photoQueue.asyncAfter(deadline:.now()+0.055,execute:item)
  }

  @objc private func cancelEdits() { discardEditing() }
  @objc private func saveEdits() {
    guard draft != nil,!photoProcessing else{return}
    _ = window?.makeFirstResponder(nil)
    controlTextDidChange(Notification(name:NSControl.textDidChangeNotification))
    guard let draft else{return}
    do {
      let saved=try actions.save(draft)
      var savedPhoto:Data?
      do { savedPhoto=try actions.photoData(saved);pageError=nil }
      catch { pageError="Профиль сохранён, но фото не удалось прочитать: "+error.localizedDescription }
      profile=saved;photoData=savedPhoto
      discardEditing()
    } catch { editorError=error.localizedDescription;updateEditFeedback() }
  }
}
