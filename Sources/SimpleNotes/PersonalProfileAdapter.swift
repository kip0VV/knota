import Cocoa

/// Bridges the private profile to the existing index, document and planning
/// stores. No copied notes, reconstructed timestamps or secondary task models.
@MainActor
private final class PersonalProfileAdapter {
  struct Catalog {
    let tasks: [DayPlanTask]
    let cards: [DateBoardCard]
    let maps: [ConnectionsMapRecord]
    let activity: [ProfileOverviewPeriod: ProfileActivitySnapshot]
  }
  struct Candidate {
    let url: URL
    let resourceID: NSObject?
    let kind: ProfileMaterialKind
  }
  weak var app: NotesApp?
  weak var page: ProfilePageView?
  let root: URL
  let scope: ProfileLibraryScope
  let store: LocalProfileStore
  private var catalog: Result<Catalog, Error>?
  private var loading = false
  private var scopeAvailable = true
  private var activityIncomplete = false
  private weak var indexedFirst: NoteNode?
  private var indexedCount = -1
  private var indexedNotes: [NoteNode] = []
  private var indexedIDs: [UUID: [NoteNode]] = [:]
  private var conflictingIDs = Set<UUID>()
  private var candidateTokens: [URL: String] = [:]
  private var candidates: [String: Candidate] = [:]
  private var recentURLs: [String: (URL, UUID?, NSObject?)] = [:]
  private var lastIndexGeneration: Int?
  private var observers: [NSObjectProtocol] = []
  private var refreshTimer: Timer?

  init(app: NotesApp, root: URL, store: LocalProfileStore, scope: ProfileLibraryScope) {
    self.app = app; self.root = root; self.store = store; self.scope = scope
  }

  deinit {
    refreshTimer?.invalidate()
    observers.forEach(NotificationCenter.default.removeObserver)
  }

  private func checkedApp(validateScope: Bool = false) throws -> NotesApp {
    guard let app, !app.profileAccessBlocked, app.root == root,
      app.localProfile?.id == scope.profileID else { throw LocalProfileError.inaccessible }
    if validateScope, try store.pageLibraryScope(library: root, profileID: scope.profileID) != scope {
      throw LocalProfileError.conflict
    }
    return app
  }

  func load() {
    guard (try? checkedApp()) != nil, let app, !loading else { return }
    do { _ = try checkedApp(validateScope: true); scopeAvailable = true }
    catch {
      scopeAvailable = false
      catalog = .failure(error)
      page?.refreshData()
      return
    }
    loading = true
    let library = root, id = scope.profileID
    let generation = app.indexGeneration
    DispatchQueue.global(qos: .utility).async { [weak self] in
      let result: Result<Catalog, Error> = Result {
        // NotesApp uses the standard, isolated bundle defaults domain.
        let defaults = UserDefaults.standard
        let tasks = try DateDayPlanStore(defaults: defaults).previewTasks(library)
        let cards = try DateBoardStore(defaults: defaults).load(library)
        let maps = try ConnectionsMapStore(root: library).load().catalog.maps
        let journal = ProfileActivityStore(library: library, profileID: id)
        try journal.start()
        try journal.ingestWidgetCompletions(WidgetBoardBridge.dayPlanCompletions(library: library))
        let completed = Set(tasks.filter(\.completed).map(\.id))
        let completedCards = Set(cards.filter(\.completed).compactMap { UUID(uuidString: $0.id) })
        let periods = try Dictionary(uniqueKeysWithValues: ProfileOverviewPeriod.allCases.map { period in
          (period, try journal.snapshot(period: period, completedTaskIDs: completed,
                                        completedDateCardIDs: completedCards))
        })
        return Catalog(tasks: tasks, cards: cards, maps: maps, activity: periods)
      }
      DispatchQueue.main.async { [weak self] in
        guard let self else { return }
        self.loading = false
        guard (try? self.checkedApp(validateScope: true)) != nil else { return }
        let indexChanged = self.lastIndexGeneration != generation
        self.lastIndexGeneration = generation
        let changed: Bool
        if let old = try? self.catalog?.get(), let new = try? result.get() {
          changed = old.tasks != new.tasks || old.cards != new.cards || old.maps != new.maps ||
            ProfileOverviewPeriod.allCases.contains { period in
              guard let a = old.activity[period], let b = new.activity[period] else { return true }
              return a.startedAt != b.startedAt || a.created != b.created || a.completed != b.completed ||
                a.activities != b.activities || a.activeDays != b.activeDays || a.calendar != b.calendar
            }
        } else { changed = true }
        self.catalog = result
        if let newest = try? self.store.load(), let app = self.app, newest.id == self.scope.profileID,
          newest.revision != app.localProfile?.revision {
          app.localProfile = newest
          app.floatingWorkspace?.refreshLocalProfileFooter()
          app.settingsController?.refresh()
          self.page?.refresh(profile: newest, photoData: try? self.store.photoData(for: newest), scope: self.scope)
        } else if changed || indexChanged { self.page?.refreshData() }
      }
    }
  }

  func observeChanges() {
    // When the page is mounted, refresh small planning/journal snapshots.
    // Note rows continue to use the already-built index, not a rescan of files.
    let center = NotificationCenter.default
    observers.append(center.addObserver(forName: .knotaLocalProfileDidChange, object: nil, queue: .main) { [weak self] _ in
      MainActor.assumeIsolated {
        guard let self, let app = try? self.checkedApp(), let profile = try? self.store.load(),
          profile.id == self.scope.profileID else { return }
        app.localProfile = profile
        self.page?.refresh(profile: profile, photoData: try? self.store.photoData(for: profile), scope: self.scope)
      }
    })
    observers.append(center.addObserver(forName: .knotaProfileActivityDidChange, object: nil, queue: .main) { [weak self] _ in
      MainActor.assumeIsolated { self?.load() }
    })
    observers.append(center.addObserver(forName: ProfileActivityStore.failed, object: nil, queue: .main) { [weak self] _ in
      MainActor.assumeIsolated {
        guard let self, (try? self.checkedApp()) != nil else { return }
        self.activityIncomplete = true
        self.page?.refreshData()
      }
    })
    // Widget intents and a second process do not share NotificationCenter.
    let timer = Timer(timeInterval: 8, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated {
        guard let self, let page = self.page, page.window != nil,
          !page.isHiddenOrHasHiddenAncestor else { return }
        self.load()
      }
    }
    RunLoop.main.add(timer, forMode: .common)
    refreshTimer = timer
    load()
  }

  private func currentCatalog() throws -> Catalog {
    _ = try checkedApp()
    guard let catalog else { throw ProfilePageLoading() }
    return try catalog.get()
  }

  private func noteNodes() -> [NoteNode] {
    guard scopeAvailable, let app = try? checkedApp() else { return [] }
    // A replacement index publishes fresh node instances. Cache its shallow
    // flattening for the visible profile instead of walking it for every row.
    if indexedFirst !== app.allNotes.first || indexedCount != app.allNotes.count {
      func flat(_ nodes: [NoteNode]) -> [NoteNode] {
        nodes.flatMap { $0.isFolder ? flat($0.children) : [$0] }
      }
      indexedFirst = app.allNotes.first
      indexedCount = app.allNotes.count
      indexedNotes = flat(app.allNotes)
      indexedIDs = indexedNotes.reduce(into: [:]) { result, node in
        if let id = node.noteID { result[id, default: []].append(node) }
      }
      conflictingIDs = indexedNotes.reduce(into: Set<UUID>()) { $0.formUnion($1.conflictingNoteIDs) }
    }
    return indexedNotes
  }

  private func noteDisplay(_ node: NoteNode) -> ProfilePageItemDisplay {
    let board = node.documentKind == .board
    return .init(title: node.url.deletingPathExtension().lastPathComponent,
                 subtitle: board ? "Доска" : "Заметка",
                 systemImage: board ? "rectangle.on.rectangle" : "doc.text")
  }

  private func noteDisplay(id: UUID, kind: ProfileMaterialKind? = nil) -> ProfilePageItemDisplay {
    _ = noteNodes()
    guard scopeAvailable, let app = try? checkedApp(), app.noteLinkGraph?.ambiguousIDs.contains(id) != true,
      !conflictingIDs.contains(id) else { return unavailable("Материал недоступен") }
    guard let matches = indexedIDs[id], matches.count == 1, let node = matches.first,
      kind == nil || kind == (node.documentKind == .board ? .board : .note) else {
      return unavailable("Материал недоступен")
    }
    return noteDisplay(node)
  }

  private func unavailable(_ title: String) -> ProfilePageItemDisplay {
    .init(title: title, subtitle: "Удалён или недоступен", systemImage: "questionmark.circle", isAvailable: false)
  }

  func display(_ reference: ProfileMaterialReference) -> ProfilePageItemDisplay {
    guard reference.libraryScope == scope else { return unavailable("Материал другой библиотеки") }
    if reference.kind == .map {
      guard let map = (try? currentCatalog().maps)?.first(where: { $0.id == reference.id }) else {
        return unavailable("Карта недоступна")
      }
      return .init(title: map.name, subtitle: "Карта", systemImage: "point.3.connected.trianglepath.dotted")
    }
    return noteDisplay(id: reference.id, kind: reference.kind)
  }

  func display(_ entry: ProfileActivityEntry) -> ProfilePageItemDisplay {
    switch entry.targetKind {
    case .note: return noteDisplay(id: entry.id)
    case .dayTask:
      guard let task = (try? currentCatalog().tasks)?.first(where: { $0.id == entry.id }) else {
        return unavailable("Дело недоступно")
      }
      return .init(title: task.text, subtitle: "План на день", systemImage: "checkmark.circle")
    case .dateCard:
      guard let card = (try? currentCatalog().cards)?.first(where: { UUID(uuidString: $0.id) == entry.id }) else {
        return unavailable("Дата недоступна")
      }
      return .init(title: card.text, subtitle: "Полотно дат", systemImage: "calendar")
    }
  }

  func materialChoices() throws -> [ProfilePageMaterialChoice] {
    let app = try checkedApp()
    let catalog = try currentCatalog()
    var result: [ProfilePageMaterialChoice] = []
    for node in noteNodes() {
      let kind: ProfileMaterialKind = node.documentKind == .board ? .board : .note
      if let id = node.noteID {
        guard app.noteLinkGraph?.ambiguousIDs.contains(id) != true, node.conflictingNoteIDs.isEmpty else { continue }
        let ref = ProfileMaterialReference(libraryScope: scope, kind: kind, id: id)
        result.append(.init(token: kind.rawValue + ":" + id.uuidString, reference: ref, display: noteDisplay(node)))
      } else {
        guard node.conflictingNoteIDs.isEmpty else { continue }
        let url = node.url.standardizedFileURL
        let token = candidateTokens[url] ?? UUID().uuidString
        candidateTokens[url] = token
        // Capture the exact file identity once, not the current occupant of a
        // path every time a picker is redrawn.
        if candidates[token] == nil {
          let resourceID = (try? url.resourceValues(forKeys: [.fileResourceIdentifierKey]))?.fileResourceIdentifier as? NSObject
          candidates[token] = Candidate(url: url, resourceID: resourceID, kind: kind)
        }
        result.append(.init(token: token, reference: nil, display: noteDisplay(node)))
      }
    }
    result += catalog.maps.map {
      let ref = ProfileMaterialReference(libraryScope: scope, kind: .map, id: $0.id)
      return .init(token: "map:" + $0.id.uuidString, reference: ref, display: display(ref))
    }
    return result.sorted { $0.display.title.localizedStandardCompare($1.display.title) == .orderedAscending }
  }

  func recent() throws -> [ProfilePageRecentItem] {
    _ = try checkedApp()
    let recent = noteNodes().filter { $0.modifiedAt != nil }.sorted { ($0.modifiedAt ?? .distantPast) > ($1.modifiedAt ?? .distantPast) }
    return recent.prefix(6).map { node in
      let url = node.url.standardizedFileURL
      let token = candidateTokens[url] ?? UUID().uuidString
      candidateTokens[url] = token
      let fileID = (try? url.resourceValues(forKeys: [.fileResourceIdentifierKey]))?.fileResourceIdentifier as? NSObject
      recentURLs[token] = (url, node.noteID, fileID)
      return .init(token: token, display: noteDisplay(node))
    }
  }

  func open(_ reference: ProfileMaterialReference) {
    guard let app = try? checkedApp(validateScope: true), reference.libraryScope == scope else { return }
    if reference.kind == .map {
      guard (try? ConnectionsMapStore(root: root).load().catalog.maps.contains(where: { $0.id == reference.id })) == true else {
        app.showError("Карта больше недоступна."); return
      }
      let controller = app.ensureConnectionsMapController()
      guard app.floatingWorkspace?.showFullGraph(controller) == true else { return }
      _ = controller.selectMap(reference.id)
    } else {
      _ = app.openMaterialNote(reference.id, library: root)
    }
  }

  func open(_ entry: ProfileActivityEntry) {
    guard let app = try? checkedApp(validateScope: true) else { return }
    switch entry.targetKind {
    case .note: _ = app.openMaterialNote(entry.id, library: root)
    case .dayTask: _ = app.openProfileDayTask(entry.id)
    case .dateCard:
      guard (try? DateBoardStore(defaults: app.defaults).load(root).contains(where: { UUID(uuidString: $0.id) == entry.id })) == true else {
        app.showError("Карточка больше недоступна."); return
      }
      guard app.floatingWorkspace?.returnFromPersonalProfile(restoreFocus: false) != false else { return }
      app.showWorkArea(); app.showDateBoard(); app.dateBoardController?.revealMaterialCard(id: entry.id)
    }
  }

  func openRecent(_ token: String) {
    guard let app = try? checkedApp(validateScope: true), let record = recentURLs[token] else { return }
    if let id = record.1 { _ = app.openMaterialNote(id, library: root); return }
    // Unidentified recent notes remain ephemeral; do not jump to a new
    // occupant of their old path after an external rename or replacement.
    guard let expected = record.2, let actual = (try? record.0.resourceValues(forKeys: [.fileResourceIdentifierKey]))?.fileResourceIdentifier as? NSObject,
      actual == expected, NoteLinkIdentity.containedRegularNote(record.0, root: root) else {
      app.showError("Материал изменился или больше недоступен."); return
    }
    app.openNote(record.0)
  }

  func save(_ draft: ProfilePageDraft, selections: [ProfilePageMaterialSelection]) throws -> LocalProfile {
    let app = try checkedApp()
    guard let current = try store.load(), current.id == draft.id, current.revision == draft.baseRevision,
      try store.pageLibraryScope(library: root, profileID: current.id) == scope else {
      throw LocalProfileError.conflict
    }
    var prepared = draft
    // Preflight draft constraints before allocating metadata for newly selected
    // notes. Keep other libraries' independently chosen entries.
    let otherRefs = current.page.materials.filter { $0.libraryScope != scope }
    try store.validatePageDraft(draft, materialCount: otherRefs.count + selections.count)
    // All candidate identities are checked before changing any document.
    for selection in selections {
      switch selection {
      case .reference(let existing):
        guard existing.libraryScope == scope else { throw LocalProfileError.conflict }
      case .candidate(let token):
        guard let candidate = candidates[token], let expected = candidate.resourceID,
          let actual = (try? candidate.url.resourceValues(forKeys: [.fileResourceIdentifierKey]))?.fileResourceIdentifier as? NSObject,
          actual == expected, NoteLinkIdentity.containedRegularNote(candidate.url, root: root) else {
          throw LocalProfileError.conflict
        }
      }
    }
    var refs: [ProfileMaterialReference] = []
    for selection in selections {
      let ref: ProfileMaterialReference
      switch selection {
      case .reference(let existing):
        guard existing.libraryScope == scope else { throw LocalProfileError.conflict }
        ref = existing
      case .candidate(let token):
        guard let candidate = candidates[token], let expected = candidate.resourceID,
          let actual = (try? candidate.url.resourceValues(forKeys: [.fileResourceIdentifierKey]))?.fileResourceIdentifier as? NSObject,
          actual == expected,
          NoteLinkIdentity.containedRegularNote(candidate.url, root: root) else { throw LocalProfileError.conflict }
        let id = try app.ensureMaterialNoteID(candidate.url, library: root)
        ref = .init(libraryScope: scope, kind: candidate.kind, id: id)
      }
      if !refs.contains(ref) { refs.append(ref) }
    }
    prepared.preferences.materials = otherRefs + refs
    let updated = try store.savePage(prepared)
    app.localProfile = updated
    app.floatingWorkspace?.refreshLocalProfileFooter()
    app.settingsController?.refresh()
    return updated
  }

  func makePage(profile: LocalProfile, photoData: Data?) -> ProfilePageView {
    // The actions strongly retain this adapter, but it does not retain its
    // owning page or app. Closing the page releases observers and the timer.
    let actions = ProfilePageActions(
      activity: { period in
        if self.activityIncomplete {
          throw NSError(domain: "knota.PrivateProfile", code: 1, userInfo: [
            NSLocalizedDescriptionKey: "Некоторые действия не удалось записать. Показатели в этом сеансе могут быть неполными."])
        }
        guard let result = try self.currentCatalog().activity[period] else { throw ProfilePageLoading() }
        return result
      },
      resolveActivity: { self.display($0) },
      resolveMaterial: { self.display($0) },
      materials: { try self.materialChoices() },
      recent: { try self.recent() },
      openActivity: { self.open($0) },
      openMaterial: { self.open($0) },
      openRecent: { self.openRecent($0) },
      save: { try self.save($0, selections: $1) },
      photoData: { _ = try self.checkedApp(validateScope: true); return try self.store.photoData(for: $0) },
      reload: { self.load() },
      back: { [weak app] in app?.floatingWorkspace?.returnFromPersonalProfile() },
      account: { [weak app] in app?.openPersonalProfileAccount() }
    )
    let view = ProfilePageView(profile: profile, photoData: photoData, scope: scope, actions: actions)
    page = view
    observeChanges()
    return view
  }
}

extension NotesApp {
  @MainActor func makePersonalProfilePage() -> ProfilePageView? {
    guard allowProfileContent(), let profile = localProfile, let store = profileStore else { return nil }
    do {
      let scope = try store.pageLibraryScope(library: root, profileID: profile.id)
      let adapter = PersonalProfileAdapter(app: self, root: root, store: store, scope: scope)
      return adapter.makePage(profile: profile, photoData: try? store.photoData(for: profile))
    } catch { showError(error.localizedDescription); return nil }
  }
}
