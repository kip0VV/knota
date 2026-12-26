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
struct ProfilePageMaterialChoice {
  let token: String
  let reference: ProfileMaterialReference?
  let display: ProfilePageItemDisplay
}
struct ProfilePageRecentItem {
  let token: String
  let display: ProfilePageItemDisplay
}
enum ProfilePageMaterialSelection: Equatable {
  case reference(ProfileMaterialReference)
  case candidate(String)
}
struct ProfilePageLoading: Error {}

@MainActor
struct ProfilePageActions {
  let activity: (ProfileOverviewPeriod) throws -> ProfileActivitySnapshot
  let resolveActivity: (ProfileActivityEntry) -> ProfilePageItemDisplay
  let resolveMaterial: (ProfileMaterialReference) -> ProfilePageItemDisplay
  let materials: () throws -> [ProfilePageMaterialChoice]
  let recent: () throws -> [ProfilePageRecentItem]
  let openActivity: (ProfileActivityEntry) -> Void
  let openMaterial: (ProfileMaterialReference) -> Void
  let openRecent: (String) -> Void
  let save: (ProfilePageDraft, [ProfilePageMaterialSelection]) throws -> LocalProfile
  let photoData: (LocalProfile) throws -> Data?
  let reload: () -> Void
  let back: () -> Void
  let account: () -> Void
}

@MainActor private func profileLabel(_ string: String, size: CGFloat = 13,
                                      weight: NSFont.Weight = .regular,
                                      muted: Bool = false) -> NSTextField {
  let label = NSTextField(wrappingLabelWithString: string)
  label.font = .systemFont(ofSize: size, weight: weight)
  label.textColor = muted ? .secondaryLabelColor : .labelColor
  label.maximumNumberOfLines = 0
  label.lineBreakMode = .byWordWrapping
  label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
  return label
}

@MainActor private final class ProfileDocumentView: NSView {
  override var isFlipped: Bool { true }
}

/// Width-limited, independently scrolling main profile/editor columns.
@MainActor private final class ProfileScrollSurface: NSScrollView {
  let stack = NSStackView()
  private let body = ProfileDocumentView()
  init(maxWidth: CGFloat, inset: CGFloat) {
    super.init(frame: .zero)
    borderType = .noBorder; hasVerticalScroller = true; autohidesScrollers = true
    hasHorizontalScroller = false; drawsBackground = false
    body.translatesAutoresizingMaskIntoConstraints = false
    documentView = body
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

/// One local, private profile page. The underlying document and editor are
/// owned by the workspace host, and no preference is written until Save.
@MainActor final class ProfilePageView: NSView, NSTextFieldDelegate {
  private let actions: ProfilePageActions
  private var profile: LocalProfile
  private var photoData: Data?
  private var scope: ProfileLibraryScope
  private let main = ProfileScrollSurface(maxWidth: 720, inset: ModernSpacing.xxl)
  private let edit = ProfileScrollSurface(maxWidth: 620, inset: ModernSpacing.lg)
  private let editBackdrop = NSView()
  private let editFooter = NSStackView()
  private var period: ProfileOverviewPeriod
  private var snapshot: ProfileActivitySnapshot?
  private var activityFailure: String?
  private var activityLoading = false
  private var recent: [ProfilePageRecentItem] = []
  private var recentFailure: String?
  private var recentLoading = false
  private enum Metric: Int { case notes, tasks, days }
  private var metric: Metric?
  private var completedAll = false
  private var materialsAll = false
  private var selectedDay: String?
  private var month = Calendar.current.dateInterval(of: .month, for: Date())?.start ?? Date()
  private var draft: ProfilePageDraft?
  private var draftBaseline: ProfilePageDraft?
  private var draftInitialPhoto: Data?
  private var editSession: UUID?
  private var orderedMaterials: [ProfilePageMaterialSelection] = []
  private var pendingChoices: [String: ProfilePageMaterialChoice] = [:]
  private var oldPeriod: ProfileOverviewPeriod?
  private var materialPicker: ConnectionsChoicePopup?
  private var displayedActivities: [ProfileActivityEntry] = []
  private var displayedMaterials: [ProfileMaterialReference] = []
  private var displayedDayKeys: [String] = []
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
  private var editAddButton: NSButton?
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
    self.actions = actions; period = profile.page.period
    super.init(frame: .zero)
    identifier = NSUserInterfaceItemIdentifier("personalProfilePage")
    setAccessibilityIdentifier("profile.page")
    wantsLayer = true; editBackdrop.wantsLayer = true
    addSubview(main); addSubview(editBackdrop); editBackdrop.addSubview(edit)
    editFooter.orientation = .vertical;editFooter.alignment = .leading;editFooter.spacing=ModernSpacing.xs
    editFooter.edgeInsets=NSEdgeInsets(top:ModernSpacing.sm,left:ModernSpacing.lg,bottom:ModernSpacing.sm,right:ModernSpacing.lg)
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
    let mainWidth = sideBySide ? bounds.width-panelWidth-1 : bounds.width
    main.frame = NSRect(x:0,y:0,width:max(0,mainWidth),height:bounds.height)
    main.isHidden = editing && !sideBySide
    editBackdrop.isHidden = !editing
    editBackdrop.frame = NSRect(x:sideBySide ? mainWidth+1 : 0,y:0,
                                width:max(0,panelWidth),height:bounds.height)
    let footerHeight:CGFloat = editFeedback?.isHidden==false ? 88 : 48
    editFooter.frame=NSRect(x:0,y:0,width:editBackdrop.bounds.width,height:min(footerHeight,editBackdrop.bounds.height))
    edit.frame=NSRect(x:0,y:footerHeight,width:editBackdrop.bounds.width,height:max(0,editBackdrop.bounds.height-footerHeight))
  }

  /// All app-facing avatar renderers can use this same compact representation.
  static func avatarImage(profile: LocalProfile, photoData: Data?, size: CGFloat = 80) -> NSImage {
    avatarImage(name: profile.displayName, symbol: profile.avatar,
                preferences: profile.page, photoData: photoData, size: size)
  }
  private static func avatarImage(name: String, symbol: String,
                                  preferences: ProfilePagePreferences,
                                  photoData: Data?, size: CGFloat) -> NSImage {
    let color = EditorStyle.color(preferences.avatarColor) ?? ModernPalette.accent
    let photo = photoData.flatMap(NSImage.init(data:))
    let mode = preferences.avatarMode
    let shape = preferences.avatarShape
    let initials = ProfilePagePreferences.initials(for: name)
    let ink = ModernPalette.foreground(on: color)
    return NSImage(size: NSSize(width:size,height:size), flipped:false) { rect in
      let path: NSBezierPath
      switch shape {
      case .circle: path = NSBezierPath(ovalIn:rect)
      case .roundedSquare: path = NSBezierPath(roundedRect:rect,xRadius:size*0.23,yRadius:size*0.23)
      case .square: path = NSBezierPath(rect:rect)
      }
      NSGraphicsContext.saveGraphicsState(); path.addClip()
      color.setFill(); rect.fill()
      if mode == .photo, let photo {
        let ratio = max(rect.width/max(1,photo.size.width),rect.height/max(1,photo.size.height))
        let rendered = NSSize(width:photo.size.width*ratio,height:photo.size.height*ratio)
        let destination = NSRect(x:rect.midX-rendered.width/2,y:rect.midY-rendered.height/2,
                                 width:rendered.width,height:rendered.height)
        photo.draw(in:destination,from:.zero,operation:.sourceOver,fraction:1)
      } else if mode == .symbol, let glyph=NSImage(systemSymbolName:symbol,accessibilityDescription:nil) {
        let imageSize=NSSize(width:size*0.53,height:size*0.53)
        let tinted=NSImage(size:imageSize,flipped:false) { target in
          glyph.draw(in:target);ink.setFill();target.fill(using:.sourceAtop);return true
        }
        tinted.draw(in:NSRect(x:rect.midX-imageSize.width/2,y:rect.midY-imageSize.height/2,
                              width:imageSize.width,height:imageSize.height))
      } else {
        let attributes: [NSAttributedString.Key:Any] = [.font:NSFont.systemFont(ofSize:size*0.36,weight:.semibold),.foregroundColor:ink]
        let measure=(initials as NSString).size(withAttributes:attributes)
        (initials as NSString).draw(at:NSPoint(x:rect.midX-measure.width/2,y:rect.midY-measure.height/2),
                                  withAttributes:attributes)
      }
      NSGraphicsContext.restoreGraphicsState(); return true
    }
  }

  func refresh(profile: LocalProfile, photoData: Data?, scope: ProfileLibraryScope) {
    if self.scope != scope || self.profile.id != profile.id {
      discardEditing()
      period = profile.page.period; metric = nil; selectedDay = nil
    }
    self.profile = profile; self.photoData = photoData; self.scope = scope
    refreshData()
  }
  func refreshAppearance() {
    layer?.backgroundColor = ModernPalette.canvas.cgColor
    editBackdrop.layer?.backgroundColor = ModernPalette.surface.cgColor
    updateHero()
    rebuildMain()
  }
  func refreshData() {
    snapshot = nil; activityFailure = nil; activityLoading = false
    do { snapshot = try actions.activity(period) }
    catch is ProfilePageLoading { activityLoading = true }
    catch { activityFailure = error.localizedDescription }
    recent = []; recentFailure = nil; recentLoading = false
    do { recent = try actions.recent() }
    catch is ProfilePageLoading { recentLoading = true }
    catch { recentFailure = error.localizedDescription }
    rebuildMain()
  }

  private var preferences: ProfilePagePreferences { draft?.preferences ?? profile.page }
  private var previewName: String { draft?.displayName ?? profile.displayName }
  private var previewSymbol: String { draft?.avatar ?? profile.avatar }
  private var previewPhoto: Data? {
    guard let draft else { return photoData }
    switch draft.photoChange {
    case .keep: return draftInitialPhoto
    case .remove: return nil
    case .replace(let bytes): return bytes
    }
  }
  private func avatarView(size: CGFloat) -> NSImageView {
    let result=NSImageView()
    result.imageScaling = .scaleProportionallyUpOrDown
    result.image=Self.avatarImage(name:previewName,symbol:previewSymbol,
                                  preferences:preferences,photoData:previewPhoto,size:size)
    result.widthAnchor.constraint(equalToConstant:size).isActive=true
    result.heightAnchor.constraint(equalToConstant:size).isActive=true
    result.setAccessibilityLabel("Аватар профиля")
    return result
  }
  private func updateHero() {
    mainAvatar?.image=Self.avatarImage(name:previewName,symbol:previewSymbol,preferences:preferences,
                                      photoData:previewPhoto,size:84)
    editAvatar?.image=Self.avatarImage(name:previewName,symbol:previewSymbol,preferences:preferences,
                                      photoData:previewPhoto,size:76)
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
  private var draftSelections: [ProfilePageMaterialSelection] {
    isEditing ? orderedMaterials : profile.page.materials(in:scope).map(ProfilePageMaterialSelection.reference)
  }

  private func rebuildMain() {
    let offset=main.contentView.bounds.origin
    main.reset(); displayedActivities=[]; displayedMaterials=[]; displayedDayKeys=[]
    let top=ProfileActionsRow([
      command("Назад","profile.page.back",#selector(back),role:.plain,symbol:"arrow.left"),
      command("Учётная запись","profile.page.account",#selector(account),role:.plain,symbol:"gearshape"),
      command("Изменить","profile.page.edit",#selector(editPage),symbol:"pencil")
    ],trailingFrom:1)
    top.arrangedSubviews.compactMap{$0 as? NSButton}.first(where:{$0.identifier?.rawValue=="profile.page.account"})?
      .setAccessibilityLabel("Настройки учётной записи")
    main.append(top)

    let avatar=avatarView(size:84); mainAvatar=avatar
    let name=profileLabel(previewName.isEmpty ? "Имя профиля":previewName,size:25,weight:.semibold)
    name.identifier=NSUserInterfaceItemIdentifier("profile.page.name");mainName=name
    let bio=profileLabel(preferences.bio,size:14,muted:true)
    bio.identifier=NSUserInterfaceItemIdentifier("profile.page.bio"); bio.isHidden=preferences.bio.isEmpty;mainBio=bio
    let missingPhoto=preferences.avatarMode == .photo && previewPhoto == nil
    let status=profileLabel(missingPhoto ? "Локальный профиль · фото недоступно":"Локальный профиль",size:12,muted:true)
    let titles=NSStackView(views:[name,bio,status]); titles.orientation = .vertical
    titles.alignment = .leading; titles.spacing=ModernSpacing.xs
    titles.setContentHuggingPriority(.init(1),for:.horizontal)
    for node in [name,bio,status] {
      node.setContentHuggingPriority(.init(1),for:.horizontal)
      node.widthAnchor.constraint(equalTo:titles.widthAnchor).isActive=true
    }
    let hero=NSStackView(views:[avatar,titles]);hero.distribution = .fill
    hero.alignment = .centerY;hero.spacing=ModernSpacing.lg
    main.append(hero)
    // The avatar has a fixed 84pt footprint; let the identity use the whole
    // remaining column so a short name does not wrap at a single word.
    titles.widthAnchor.constraint(equalTo:hero.widthAnchor,constant:-(84+ModernSpacing.lg)).isActive=true
    if let pageError { let field=label(pageError);field.textColor = .systemRed; main.append(field) }
    if preferences.visibleBlocks.isEmpty {
      main.append(label("Все блоки скрыты. Настройте страницу через «Изменить».",muted:true))
    }
    for block in preferences.visibleBlocks {
      switch block {
      case .overview: buildOverview()
      case .completed: buildCompleted()
      case .materials: buildMaterials()
      case .calendar: buildCalendar()
      case .continueWork: buildRecent()
      }
    }
    main.scroll(to:offset)
  }

  private static func periodName(_ period: ProfileOverviewPeriod)->String {
    switch period { case .week:return "Неделя";case .month:return "Месяц";case .allTime:return "Всё время" }
  }
  private func periodPicker(editing:Bool)->ModernPopUpButton {
    let picker=SettingsFormComponents.selector("Период",items:ProfileOverviewPeriod.allCases.map(Self.periodName),
      id:editing ? "profile.edit.period":"profile.page.period",target:self,
      action:editing ? #selector(defaultPeriodChanged(_:)):#selector(periodChanged(_:)))
    let choice=editing ? preferences.period : period
    picker.selectItem(at:ProfileOverviewPeriod.allCases.firstIndex(of:choice) ?? 0)
    return picker
  }
  private func historyMessage(_ group: SettingsFormGroup) -> Bool {
    if activityLoading {
      group.addRow("Загрузка деятельности…");return false
    }
    if let activityFailure {
      group.addRow("Не удалось прочитать деятельность",subtitle:activityFailure,
                   controls:[command("Повторить","profile.page.activity.retry",#selector(retry))])
      return false
    }
    if snapshot == nil {
      group.addRow("История пока недоступна");return false
    }
    return true
  }
  private func buildOverview() {
    let group=group("Обзор деятельности")
    group.addRow("Период",controls:[periodPicker(editing:false)])
    guard historyMessage(group),let snapshot else{return}
    let values=[snapshot.created.count,snapshot.completed.count,snapshot.activeDays.count]
    let captions=["Создано заметок","Завершено задач","Дней с деятельностью"]
    let ids=["notes","tasks","days"]
    let buttons=(0..<3).map { i -> ModernButton in
      let button=command("\(values[i])  ·  \(captions[i])","profile.page.metric."+ids[i],
                         #selector(metricChanged(_:)),tag:i)
      button.setAccessibilityLabel("\(captions[i]): \(values[i])")
      button.showsSelection=true;button.usesNeutralSelection=true;button.state=metric?.rawValue==i ? .on:.off
      return button
    }
    group.addContent(ProfileActionsRow(buttons),separated:false)
    if let start=snapshot.startedAt {
      group.addContent(label("Учёт с \(Self.dateLabel(start)) · Только зарегистрированные действия.",muted:true),separated:false)
    } else {
      group.addContent(label("История ещё не собрана. Учитываются новые сохранённые действия.",muted:true),separated:false)
    }
    switch metric {
    case .notes:
      addActivityList(snapshot.created,to:group,empty:"Нет созданных заметок за этот период.")
    case .tasks:
      if !preferences.visibleBlocks.contains(.completed) {
        addActivityList(snapshot.completed,to:group,empty:"Нет завершённых задач за этот период.")
      }
    case .days:
      let days=snapshot.activeDays.sorted(by:>)
      if days.isEmpty { group.addRow("Нет записанной деятельности за этот период.") }
      for day in days {
        addDayAction(day,to:group,prefix:"profile.page.activeDay.")
      }
      if !preferences.visibleBlocks.contains(.calendar),let selectedDay {
        buildDayDetail(selectedDay,to:group,snapshot:snapshot)
      }
    case nil: break
    }
  }
  private func buildCompleted() {
    let group=group("Сделано")
    guard historyMessage(group),let snapshot else{return}
    let all=completedAll || metric == .tasks
    let entries=all ? snapshot.completed:Array(snapshot.completed.prefix(5))
    addActivityList(entries,to:group,empty:"За выбранный период завершённых задач нет.")
    if snapshot.completed.count > 5 {
      group.addContent(ProfileActionsRow([command(all ? "Показать меньше":"Показать все (\(snapshot.completed.count))",
        "profile.page.completed.all",#selector(toggleCompleted),role:.plain)]),separated:false)
    }
  }
  private func addActivityList(_ entries:[ProfileActivityEntry],to group:SettingsFormGroup,empty:String) {
    if entries.isEmpty { group.addRow(empty);return }
    for entry in entries {
      let item=actions.resolveActivity(entry)
      let details=[item.subtitle,Self.dateLabel(entry.date)].compactMap{$0}.joined(separator:" · ")
      let index=displayedActivities.count;displayedActivities.append(entry)
      let open=command(item.isAvailable ? "Открыть":"Недоступно",
        "profile.page.activity."+entry.eventID.uuidString,#selector(openActivity(_:)),
        role:.plain,symbol:item.isAvailable ? "arrow.up.right":nil,tag:index)
      open.isEnabled=item.isAvailable
      group.addRow(item.title,subtitle:details,controls:[open])
    }
  }

  private func buildMaterials() {
    let group=group("Мои материалы",subtitle:"Личная подборка. Оригиналы остаются в библиотеке.")
    let all=draftSelections
    if all.isEmpty { group.addRow("Подборка пока пуста") }
    for selection in (materialsAll ? all:Array(all.prefix(8))) {
      switch selection {
      case .reference(let ref):
        let display=actions.resolveMaterial(ref)
        let index=displayedMaterials.count;displayedMaterials.append(ref)
        let open=command(display.isAvailable ? "Открыть":"Недоступно","profile.page.material."+ref.id.uuidString,
                         #selector(openMaterial(_:)),role:.plain,symbol:display.isAvailable ? "arrow.up.right":nil,tag:index)
        open.isEnabled=display.isAvailable
        group.addRow(display.title,subtitle:display.subtitle,controls:[open])
      case .candidate(let token):
        if let item=pendingChoices[token] {
          group.addRow(item.display.title,subtitle:"Будет добавлено после сохранения")
        }
      }
    }
    let add=command("Добавить материал","profile.page.materials.add",#selector(addFromPage(_:)),symbol:"plus")
    group.addContent(ProfileActionsRow([add]+(all.count>8 ? [
      command(materialsAll ? "Показать меньше":"Показать все (\(all.count))",
              "profile.page.materials.all",#selector(toggleMaterials),role:.plain)
    ]:[])),separated:false)
  }

  private static func localCalendar() -> Calendar {
    var cal=Calendar(identifier:.gregorian);cal.locale=Locale(identifier:"ru_RU");cal.timeZone = .current
    return cal
  }
  private static func dayKey(_ date:Date)->String {
    let formatter=DateFormatter();formatter.locale=Locale(identifier:"en_US_POSIX")
    formatter.calendar=localCalendar();formatter.timeZone = .current;formatter.dateFormat="yyyy-MM-dd"
    return formatter.string(from:date)
  }
  private static func formatDay(_ day:String)->String {
    let formatter=DateFormatter();formatter.locale=Locale(identifier:"en_US_POSIX")
    formatter.calendar=localCalendar();formatter.timeZone = .current;formatter.dateFormat="yyyy-MM-dd"
    return formatter.date(from:day).map(dateLabel) ?? day
  }
  private static func dateLabel(_ date:Date)->String {
    let formatter=DateFormatter();formatter.locale=Locale(identifier:"ru_RU")
    formatter.dateStyle = .medium;formatter.timeStyle = .none;return formatter.string(from:date)
  }
  private func buildCalendar() {
    let group=group("Календарь деятельности",subtitle:"Выберите день, чтобы увидеть записанные действия.")
    guard historyMessage(group),let snapshot else{return}
    let cal=Self.localCalendar()
    let start=cal.dateInterval(of:.month,for:month)?.start ?? month
    let formatter=DateFormatter();formatter.locale=Locale(identifier:"ru_RU");formatter.dateFormat="LLLL yyyy"
    let prev=command("","profile.page.calendar.previous",#selector(previousMonth),role:.plain,symbol:"chevron.left")
    prev.setAccessibilityLabel("Предыдущий месяц");prev.toolTip="Предыдущий месяц"
    let next=command("","profile.page.calendar.next",#selector(nextMonth),role:.plain,symbol:"chevron.right")
    next.setAccessibilityLabel("Следующий месяц");next.toolTip="Следующий месяц"
    next.isEnabled = !cal.isDate(start,equalTo:Date(),toGranularity:.month) && start < Date()
    group.addContent(ProfileActionsRow([prev,profileLabel(formatter.string(from:start),weight:.medium),next]),separated:false)
    let columns=NSStackView();columns.orientation = .vertical;columns.alignment = .leading
    columns.spacing=ModernSpacing.xs
    let weekdays=cal.shortStandaloneWeekdaySymbols
    let first=cal.firstWeekday-1
    let labels=(0..<7).map { i -> NSTextField in
      let label=profileLabel(weekdays[(first+i)%7],size:11,muted:true); label.alignment = .center
      label.widthAnchor.constraint(equalToConstant:32).isActive=true;return label
    }
    let weekday=NSStackView(views:labels); weekday.spacing=ModernSpacing.xs
    columns.addArrangedSubview(weekday)
    let offset=(cal.component(.weekday,from:start)-cal.firstWeekday+7)%7
    let count=cal.range(of:.day,in:.month,for:start)?.count ?? 0
    if count>0 {
      for week in 0..<((offset+count+6)/7) {
        var days:[NSView]=[]
        for col in 0..<7 {
          let n=week*7+col-offset+1
          guard n>=1,n<=count,let date=cal.date(byAdding:.day,value:n-1,to:start) else {
            let placeholder=NSView();placeholder.widthAnchor.constraint(equalToConstant:32).isActive=true
            placeholder.heightAnchor.constraint(equalToConstant:32).isActive=true;days.append(placeholder);continue
          }
          let key=Self.dayKey(date),entries=snapshot.calendar[key] ?? [],meaningful=entries.filter{$0.kind != .taskReopened}.count
          let i=displayedDayKeys.count;displayedDayKeys.append(key)
          let day=command(String(n),"profile.page.day."+key,#selector(pickDay(_:)),role:.plain,tag:i)
          day.font = .systemFont(ofSize:12,weight:.medium);day.controlSize = .small
          day.widthAnchor.constraint(equalToConstant:32).isActive=true
          day.heightAnchor.constraint(equalToConstant:32).isActive=true
          day.showsSelection=true;day.state=selectedDay==key ? .on:.off
          if meaningful>0 {
            day.wantsLayer=true;day.layer?.cornerRadius=6
            day.layer?.backgroundColor=ModernPalette.accent.withAlphaComponent(meaningful>=4 ? 0.29:meaningful>=2 ? 0.19:0.105).cgColor
          }
          day.setAccessibilityLabel("\(Self.formatDay(key)), действий: \(meaningful)"+(selectedDay==key ? ", выбран":""))
          day.toolTip="\(Self.formatDay(key)) · \(meaningful) действий"
          days.append(day)
        }
        let row=NSStackView(views:days);row.spacing=ModernSpacing.xs;columns.addArrangedSubview(row)
      }
    }
    let calendarWrap=NSStackView(views:[columns]);calendarWrap.orientation = .vertical;calendarWrap.alignment = .leading
    group.addContent(calendarWrap,separated:false)
    let legend=NSStackView();legend.orientation = .horizontal;legend.spacing=ModernSpacing.sm
    for (index,title) in ["0","1","2–3","4+"].enumerated() {
      let swatch=NSView();swatch.wantsLayer=true;swatch.layer?.cornerRadius=3
      swatch.layer?.backgroundColor=(index==0 ? ModernPalette.line:ModernPalette.accent.withAlphaComponent([0,0.105,0.19,0.29][index])).cgColor
      swatch.widthAnchor.constraint(equalToConstant:12).isActive=true
      swatch.heightAnchor.constraint(equalToConstant:12).isActive=true
      swatch.setAccessibilityElement(false)
      let item=profileLabel(title,size:11,muted:true);item.setAccessibilityLabel("Действий за день: "+title)
      let pair=NSStackView(views:[swatch,item]);pair.alignment = .centerY;pair.spacing=ModernSpacing.xs
      legend.addArrangedSubview(pair)
    }
    let legendWrap=NSStackView(views:[legend]);legendWrap.orientation = .vertical;legendWrap.alignment = .leading
    group.addContent(legendWrap,separated:false)
    if let selectedDay { buildDayDetail(selectedDay,to:group,snapshot:snapshot) }
  }
  private func addDayAction(_ day:String,to group:SettingsFormGroup,prefix:String) {
    let index=displayedDayKeys.count;displayedDayKeys.append(day)
    let count=snapshot?.calendar[day]?.filter{$0.kind != .taskReopened}.count ?? 0
    group.addRow(Self.formatDay(day),subtitle:"Действий: \(count)",controls:[
      command("Посмотреть",prefix+day,#selector(pickDay(_:)),role:.plain,tag:index)])
  }
  private func buildDayDetail(_ day:String,to group:SettingsFormGroup,snapshot:ProfileActivitySnapshot) {
    group.addRow(Self.formatDay(day))
    let entries=snapshot.calendar[day] ?? []
    if entries.isEmpty { group.addRow("В этот день записанных действий нет.");return }
    for entry in entries {
      let display=actions.resolveActivity(entry)
      let category:String
      switch entry.kind {
      case .noteCreated:category="Создана заметка"
      case .noteEdited:category="Изменён материал"
      case .taskCompleted:category="Задача завершена"
      case .taskReopened:category="Отметка задачи снята"
      }
      let index=displayedActivities.count;displayedActivities.append(entry)
      let button=command(display.isAvailable ? "Открыть":"Недоступно","profile.page.calendar.event."+entry.eventID.uuidString,
                         #selector(openActivity(_:)),role:.plain,tag:index)
      button.isEnabled=display.isAvailable
      group.addRow(display.title,subtitle:category,controls:[button])
    }
  }
  private func buildRecent() {
    let group=group("Продолжить работу",subtitle:"Недавно изменённые материалы в этой библиотеке.")
    if recentLoading { group.addRow("Загрузка материалов…");return }
    if let recentFailure {
      group.addRow("Не удалось прочитать недавние материалы",subtitle:recentFailure,
                   controls:[command("Повторить","profile.page.recent.retry",#selector(retry))]);return
    }
    if recent.isEmpty { group.addRow("Недавно изменённых материалов пока нет.");return }
    for (index,item) in recent.prefix(5).enumerated() {
      let button=command("Открыть","profile.page.recent."+item.token,#selector(openRecent(_:)),role:.plain,tag:index)
      button.isEnabled=item.display.isAvailable
      group.addRow(item.display.title,subtitle:item.display.subtitle,controls:[button])
    }
  }

  @objc private func back() { actions.back() }
  @objc private func account() { actions.account() }
  @objc private func editPage() { beginEditing() }
  @objc private func retry() { actions.reload();refreshData() }
  @objc private func periodChanged(_ sender:NSPopUpButton) {
    guard ProfileOverviewPeriod.allCases.indices.contains(sender.indexOfSelectedItem) else{return}
    period=ProfileOverviewPeriod.allCases[sender.indexOfSelectedItem];metric=nil;completedAll=false
    refreshData()
  }
  @objc private func metricChanged(_ sender:NSButton) {
    let chosen=Metric(rawValue:sender.tag);metric=metric==chosen ? nil:chosen;rebuildMain()
  }
  @objc private func toggleCompleted() {
    if metric == .tasks { metric=nil;completedAll=false } else { completedAll.toggle() }
    rebuildMain()
  }
  @objc private func toggleMaterials() { materialsAll.toggle();rebuildMain() }
  @objc private func previousMonth() {
    month=Self.localCalendar().date(byAdding:.month,value:-1,to:month) ?? month;rebuildMain()
  }
  @objc private func nextMonth() {
    month=Self.localCalendar().date(byAdding:.month,value:1,to:month) ?? month;rebuildMain()
  }
  @objc private func pickDay(_ sender:NSButton) {
    guard displayedDayKeys.indices.contains(sender.tag) else{return}
    selectedDay=displayedDayKeys[sender.tag];rebuildMain()
  }
  @objc private func openActivity(_ sender:NSButton) {
    guard displayedActivities.indices.contains(sender.tag) else{return}
    let entry=displayedActivities[sender.tag]
    guard actions.resolveActivity(entry).isAvailable else{return};actions.openActivity(entry)
  }
  @objc private func openMaterial(_ sender:NSButton) {
    guard displayedMaterials.indices.contains(sender.tag) else{return}
    let ref=displayedMaterials[sender.tag]
    guard actions.resolveMaterial(ref).isAvailable else{return};actions.openMaterial(ref)
  }
  @objc private func openRecent(_ sender:NSButton) {
    guard recent.indices.contains(sender.tag) else{return}
    let item=recent[sender.tag]
    guard item.display.isAvailable else{return};actions.openRecent(item.token)
  }

  // MARK: - Draft editing

  func beginEditing() {
    guard draft == nil else { return }
    let value=ProfilePageDraft(profile:profile)
    draft=value;draftBaseline=value;draftInitialPhoto=photoData;editSession=UUID();oldPeriod=period
    orderedMaterials=profile.page.materials(in:scope).map(ProfilePageMaterialSelection.reference)
    pendingChoices=[:];preparedPhoto=photoData;editorError=nil;pageError=nil
    needsLayout=true;layoutSubtreeIfNeeded()
    rebuildEditor(preserveScroll:false);rebuildMain()
    if let editName { window?.makeFirstResponder(editName) }
  }
  private var isDraftDirty:Bool {
    guard let draft,let baseline=draftBaseline else { return false }
    if draft.displayName != baseline.displayName || draft.avatar != baseline.avatar ||
        draft.preferences != baseline.preferences ||
        orderedMaterials != baseline.preferences.materials(in:scope).map(ProfilePageMaterialSelection.reference) { return true }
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
    preparedPhoto=nil;orderedMaterials=[];pendingChoices=[:];editorError=nil
    if let oldPeriod { period=oldPeriod };oldPeriod=nil
    edit.reset();editFooter.arrangedSubviews.forEach{editFooter.removeArrangedSubview($0);$0.removeFromSuperview()}
    editName=nil;editBio=nil;editSaveButton=nil;editFeedback=nil
    editAddButton=nil;editAvatar=nil;zoomSlider=nil;xSlider=nil;ySlider=nil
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
  private static func avatarModeName(_ mode:ProfileAvatarMode)->String {
    switch mode {case .symbol:return "Символ";case .initials:return "Инициалы";case .photo:return "Фото"}
  }
  private static func shapeName(_ shape:ProfileAvatarShape)->String {
    switch shape {case .circle:return "Круг";case .roundedSquare:return "Скруглённый квадрат";case .square:return "Квадрат"}
  }
  private static func blockName(_ block:ProfilePageBlock)->String {
    switch block {case .overview:return "Обзор деятельности";case .completed:return "Сделано";case .materials:return "Мои материалы";case .calendar:return "Календарь деятельности";case .continueWork:return "Продолжить работу"}
  }
  private func rebuildEditor(preserveScroll: Bool = true) {
    guard let draft else{return}
    let offset=preserveScroll ? edit.contentView.bounds.origin:.zero
    let cropValues=(zoomSlider?.doubleValue ?? 1,xSlider?.doubleValue ?? 0,ySlider?.doubleValue ?? 0)
    edit.reset()
    editFooter.arrangedSubviews.forEach{editFooter.removeArrangedSubview($0);$0.removeFromSuperview()}
    edit.append(profileLabel("Изменить профиль",size:20,weight:.semibold))
    let avatar=avatarView(size:76); editAvatar=avatar;edit.append(avatar,fill:false)
    let identity=editGroup("Личные данные")
    let name=editField(draft.displayName,id:"profile.edit.name",label:"Имя")
    let bio=editField(draft.preferences.bio,id:"profile.edit.bio",label:"О себе")
    editName=name;editBio=bio
    let nameRow=identity.addRow("Имя",controls:[name],stacked:true)
    name.widthAnchor.constraint(equalTo:nameRow.widthAnchor).isActive=true
    let bioRow=identity.addRow("О себе",subtitle:"Короткая личная подпись, до \(ProfilePagePreferences.maximumBioLength) символов.",controls:[bio],stacked:true)
    bio.widthAnchor.constraint(equalTo:bioRow.widthAnchor).isActive=true
    let avatarGroup=editGroup("Аватар")
    let modes=ProfileAvatarMode.allCases
    let mode=SettingsFormComponents.selector("Вариант аватара",items:modes.map(Self.avatarModeName),
      id:"profile.edit.avatar.mode",target:self,action:#selector(avatarModeChanged(_:)))
    mode.selectItem(at:modes.firstIndex(of:draft.preferences.avatarMode) ?? 0)
    if previewPhoto==nil { mode.item(at:modes.firstIndex(of:.photo) ?? 0)?.isEnabled=false;mode.menu?.autoenablesItems=false }
    avatarGroup.addRow("Тип",controls:[mode])
    if draft.preferences.avatarMode == .symbol {
      let avatars=LocalProfile.avatars
      let names=["Профиль","Книга","Лист","Луна","Искра","Горы","Лапа","Карандаш"]
      let select=SettingsFormComponents.selector("Символ",items:names,id:"profile.edit.avatar.symbol",target:self,action:#selector(avatarSymbolChanged(_:)))
      for (i,symbol) in avatars.enumerated() {
        select.item(at:i)?.image=NSImage(systemSymbolName:symbol,accessibilityDescription:nil)
      }
      select.selectItem(at:avatars.firstIndex(of:draft.avatar) ?? 0)
      avatarGroup.addRow("Символ",controls:[select])
    }
    let shapes=ProfileAvatarShape.allCases
    let shape=SettingsFormComponents.selector("Форма аватара",items:shapes.map(Self.shapeName),
      id:"profile.edit.avatar.shape",target:self,action:#selector(avatarShapeChanged(_:)))
    shape.selectItem(at:shapes.firstIndex(of:draft.preferences.avatarShape) ?? 0)
    avatarGroup.addRow("Форма",controls:[shape])
    if draft.preferences.avatarMode != .photo {
      let well=NSColorWell();well.color=EditorStyle.color(draft.preferences.avatarColor) ?? ModernPalette.accent
      well.identifier=NSUserInterfaceItemIdentifier("profile.edit.avatar.color");well.setAccessibilityLabel("Цвет аватара")
      well.target=self;well.action=#selector(avatarColorChanged(_:));well.isContinuous=false
      avatarGroup.addRow("Цвет",controls:[well])
    }
    let choose=command(previewPhoto == nil ? "Выбрать фото…":"Заменить фото…","profile.edit.photo.choose",#selector(choosePhoto),symbol:"photo")
    let remove=command("Удалить фото","profile.edit.photo.remove",#selector(removePhoto),role:.plain)
    remove.isEnabled=previewPhoto != nil
    avatarGroup.addRow("Фото хранится локально",controls:[choose,remove],stacked:true)
    if preparedPhoto != nil && draft.preferences.avatarMode == .photo {
      let crop=editGroup("Кадрирование")
      let zoom=slider("profile.edit.photo.zoom",label:"Масштаб",value:cropValues.0,min:1,max:4)
      let x=slider("profile.edit.photo.x",label:"По горизонтали",value:cropValues.1,min:-1,max:1)
      let y=slider("profile.edit.photo.y",label:"По вертикали",value:cropValues.2,min:-1,max:1)
      zoomSlider=zoom;xSlider=x;ySlider=y
      crop.addRow("Масштаб",controls:[zoom]);crop.addRow("По горизонтали",controls:[x]);crop.addRow("По вертикали",controls:[y])
    } else { zoomSlider=nil;xSlider=nil;ySlider=nil }

    let sections=editGroup("Содержимое страницы")
    sections.addRow("Период по умолчанию",controls:[periodPicker(editing:true)])
    for (index,block) in ProfilePageBlock.allCases.enumerated() {
      let toggle=SettingsFormComponents.toggle(Self.blockName(block),id:"profile.edit.block."+block.rawValue,
        target:self,action:#selector(blockChanged(_:)),state:draft.preferences.visibleBlocks.contains(block))
      toggle.tag=index;sections.addRow(Self.blockName(block),controls:[toggle])
    }
    let materials=editGroup("Мои материалы")
    let button=command("Добавить материал","profile.edit.materials.add",#selector(addFromEditor(_:)),symbol:"plus")
    editAddButton=button
    materials.addRow("Подборка",subtitle:"Удаление здесь не удаляет сам материал.",controls:[button],stacked:true)
    for (index,selection) in orderedMaterials.enumerated() {
      let display:ProfilePageItemDisplay
      let key:String
      switch selection {
      case .reference(let ref):display=actions.resolveMaterial(ref);key=ref.id.uuidString
      case .candidate(let token):display=pendingChoices[token]?.display ?? ProfilePageItemDisplay(title:"Недоступный материал",isAvailable:false);key=token
      }
      let up=command("","profile.edit.material."+key+".up",#selector(moveMaterialUp(_:)),role:.plain,symbol:"arrow.up",tag:index)
      up.setAccessibilityLabel("Выше: "+display.title);up.toolTip="Переместить выше";up.isEnabled=index>0
      let down=command("","profile.edit.material."+key+".down",#selector(moveMaterialDown(_:)),role:.plain,symbol:"arrow.down",tag:index)
      down.setAccessibilityLabel("Ниже: "+display.title);down.toolTip="Переместить ниже";down.isEnabled=index<orderedMaterials.count-1
      let remove=command("","profile.edit.material."+key+".remove",#selector(removeMaterial(_:)),role:.plain,symbol:"xmark",tag:index)
      remove.setAccessibilityLabel("Убрать из подборки: "+display.title);remove.toolTip="Убрать из подборки"
      materials.addRow(display.title,subtitle:display.subtitle,controls:[up,down,remove])
    }
    let feedback=label("");feedback.identifier=NSUserInterfaceItemIdentifier("profile.edit.feedback")
    feedback.maximumNumberOfLines=2;editFeedback=feedback
    editFooter.addArrangedSubview(feedback)
    feedback.widthAnchor.constraint(equalTo:editFooter.widthAnchor,constant:-2*ModernSpacing.lg).isActive=true
    let save=command("Сохранить","profile.edit.save",#selector(saveEdits),role:.primary)
    editSaveButton=save
    let cancel=command("Отмена","profile.edit.cancel",#selector(cancelEdits),role:.plain)
    let actionsRow=ProfileActionsRow([save,cancel]);editFooter.addArrangedSubview(actionsRow)
    actionsRow.widthAnchor.constraint(equalTo:editFooter.widthAnchor,constant:-2*ModernSpacing.lg).isActive=true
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
    editFeedback?.textColor=editorError != nil || !valid ? .systemRed:.secondaryLabelColor
    if changed { needsLayout=true }
  }
  @objc private func avatarModeChanged(_ sender:NSPopUpButton) {
    guard var value=draft,ProfileAvatarMode.allCases.indices.contains(sender.indexOfSelectedItem) else{return}
    value.preferences.avatarMode=ProfileAvatarMode.allCases[sender.indexOfSelectedItem];draft=value
    rebuildEditor();updateHero()
  }
  @objc private func avatarSymbolChanged(_ sender:NSPopUpButton) {
    guard var value=draft,LocalProfile.avatars.indices.contains(sender.indexOfSelectedItem) else{return}
    value.avatar=LocalProfile.avatars[sender.indexOfSelectedItem];draft=value;updateHero()
  }
  @objc private func avatarShapeChanged(_ sender:NSPopUpButton) {
    guard var value=draft,ProfileAvatarShape.allCases.indices.contains(sender.indexOfSelectedItem) else{return}
    value.preferences.avatarShape=ProfileAvatarShape.allCases[sender.indexOfSelectedItem];draft=value;updateHero()
  }
  @objc private func avatarColorChanged(_ sender:NSColorWell) {
    guard var value=draft,let hex=ModernPalette.rgbHex(sender.color) else{return}
    value.preferences.avatarColor=hex;draft=value;updateHero()
  }
  @objc private func defaultPeriodChanged(_ sender:NSPopUpButton) {
    guard var value=draft,ProfileOverviewPeriod.allCases.indices.contains(sender.indexOfSelectedItem) else{return}
    value.preferences.period=ProfileOverviewPeriod.allCases[sender.indexOfSelectedItem];draft=value
    period=value.preferences.period;metric=nil;refreshData()
  }
  @objc private func blockChanged(_ sender:NSSwitch) {
    guard var value=draft,ProfilePageBlock.allCases.indices.contains(sender.tag) else{return}
    let block=ProfilePageBlock.allCases[sender.tag]
    var visible=Set(value.preferences.visibleBlocks)
    if sender.state == .on { visible.insert(block) } else { visible.remove(block) }
    value.preferences.visibleBlocks=ProfilePageBlock.allCases.filter{visible.contains($0)}
    draft=value;rebuildMain()
  }

  @objc private func choosePhoto() {
    guard let window,draft != nil,let session=editSession else{return}
    let panel=NSOpenPanel();panel.allowedContentTypes=[.image];panel.allowsMultipleSelection=false
    panel.canChooseDirectories=false;panel.canChooseFiles=true
    panel.beginSheetModal(for:window) { [weak self] response in
      guard let self,response == .OK,let url=panel.url,self.draft != nil,self.editSession==session else{return}
      self.cropGeneration+=1;let generation=self.cropGeneration
      self.pendingCrop?.cancel();self.photoProcessing=true;self.editorError=nil;self.updateEditFeedback()
      self.photoQueue.async { [weak self] in
        let result=Result{() throws -> (Data,Data) in
          let prepared=try ProfileAvatarPhoto.prepare(url:url)
          return (prepared,try ProfileAvatarPhoto.crop(prepared,zoom:1))
        }
        DispatchQueue.main.async { [weak self] in
          guard let self,self.cropGeneration==generation,var value=self.draft else{return}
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
  }
  @objc private func removePhoto() {
    guard var value=draft else{return}
    pendingCrop?.cancel();pendingCrop=nil;cropGeneration+=1;photoProcessing=false
    preparedPhoto=nil;value.photoChange = .remove;value.preferences.photoID=nil
    if value.preferences.avatarMode == .photo { value.preferences.avatarMode = .initials }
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

  @objc private func addFromPage(_ sender:NSButton) {
    beginEditing()
    if let editAddButton {
      edit.reveal(editAddButton)
      showMaterialsPicker(editAddButton)
    }
  }
  @objc private func addFromEditor(_ sender:NSButton) { showMaterialsPicker(sender) }
  private func showMaterialsPicker(_ anchor:NSView) {
    do {
      let choices=try actions.materials()
      let available=choices.filter { choice in
        choice.display.isAvailable && !(choice.reference.map{orderedMaterials.contains(.reference($0))} ?? false) &&
          !orderedMaterials.contains(.candidate(choice.token))
      }
      let lookup=Dictionary(available.map{($0.token,$0)},uniquingKeysWith:{first,_ in first})
      let items=available.map{ConnectionsChoice(key:$0.token,title:$0.display.title,
                                                  detail:$0.display.subtitle ?? "")}
      let picker=ConnectionsChoicePopup(choices:items,prompt:"Найти материал",
        empty:"Нет подходящих материалов",onChoose:{[weak self] choice in
          guard let self,let item=lookup[choice.key],let draft=self.draft else{return}
          let otherCount=draft.preferences.materials.filter{$0.libraryScope != self.scope}.count
          guard self.orderedMaterials.count+otherCount<ProfilePagePreferences.maximumMaterials else {
            self.editorError="Достигнут предел подборки.";self.updateEditFeedback();return
          }
          if let ref=item.reference { self.orderedMaterials.append(.reference(ref)) }
          else { self.pendingChoices[item.token]=item;self.orderedMaterials.append(.candidate(item.token)) }
          self.editorError=nil;self.rebuildEditor();self.rebuildMain()
        })
      picker.onClose={[weak self] in self?.materialPicker=nil}
      materialPicker=picker;picker.present(anchor:anchor)
    } catch is ProfilePageLoading {
      editorError=nil
      editFeedback?.stringValue="Материалы загружаются. Попробуйте ещё раз."
      editFeedback?.isHidden=false;editFeedback?.textColor = .secondaryLabelColor;needsLayout=true
    } catch { editorError=error.localizedDescription;updateEditFeedback() }
  }
  @objc private func moveMaterialUp(_ sender:NSButton) { moveMaterial(sender.tag,direction:-1) }
  @objc private func moveMaterialDown(_ sender:NSButton) { moveMaterial(sender.tag,direction:1) }
  private func moveMaterial(_ i:Int,direction:Int) {
    guard orderedMaterials.indices.contains(i),orderedMaterials.indices.contains(i+direction) else{return}
    orderedMaterials.swapAt(i,i+direction);rebuildEditor();rebuildMain()
  }
  @objc private func removeMaterial(_ sender:NSButton) {
    guard orderedMaterials.indices.contains(sender.tag) else{return}
    let removed=orderedMaterials.remove(at:sender.tag)
    if case .candidate(let token)=removed { pendingChoices.removeValue(forKey:token) }
    rebuildEditor();rebuildMain()
  }
  @objc private func cancelEdits() { discardEditing() }
  @objc private func saveEdits() {
    guard draft != nil,!photoProcessing else{return}
    _ = window?.makeFirstResponder(nil)
    controlTextDidChange(Notification(name:NSControl.textDidChangeNotification))
    guard let draft else{return}
    do {
      let saved=try actions.save(draft,orderedMaterials)
      var savedPhoto:Data?
      do { savedPhoto=try actions.photoData(saved);pageError=nil }
      catch { pageError="Профиль сохранён, но фото не удалось прочитать: "+error.localizedDescription }
      profile=saved;photoData=savedPhoto;oldPeriod=saved.page.period
      discardEditing()
    } catch { editorError=error.localizedDescription;updateEditFeedback() }
  }
}
