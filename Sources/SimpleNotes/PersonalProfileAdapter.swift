import Cocoa

/// Bridges the private profile to the existing index, document and planning
/// stores. No copied notes, reconstructed timestamps or secondary task models.
@MainActor
private final class PersonalProfileAdapter {
  struct Catalog {
    let tasks: [DayPlanTask]
    let cards: [DateBoardCard]
    let activity: ProfileActivitySnapshot
  }
  weak var app: NotesApp?
  weak var page: ProfilePageView?
  let root: URL
  let scope: ProfileLibraryScope
  let store: LocalProfileStore
  private var catalog: Result<Catalog, Error>?
  private var loading = false
  private var pendingReload = false
  private var scopeAvailable = true
  private var activityIncomplete = false
  private weak var indexedFirst: NoteNode?
  private var indexedCount = -1
  private var indexedNotes: [NoteNode] = []
  private var indexedIDs: [UUID: [NoteNode]] = [:]
  private var conflictingIDs = Set<UUID>()
  private var lastIndexGeneration: Int?
  private var lastRecentPaths: [String]?
  private weak var lastRecentIndexFirst: NoteNode?
  private var lastRecentIndexCount = -1
  private var lastRecentIndexLoading: Bool?
  // A row carries an opaque, page-local token; stale URLs are never accepted
  // as a new document just because a path was reused.
  private struct RecentRoute {
    let url: URL
    let noteID: UUID?
    let fileIdentity: NSObject
  }
  private var recentRoutes: [String: RecentRoute] = [:]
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
    guard (try? checkedApp()) != nil, let app else { return }
    if loading { pendingReload = true; return }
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
        let journal = ProfileActivityStore(library: library, profileID: id)
        let completions = WidgetBoardBridge.dayPlanCompletions(library: library)
        // Every period in one refresh shares the same local day/zone.
        // Midnight or a time-zone change cannot split the three snapshots.
        let now = Date(), timeZone = TimeZone.current
        try journal.start(at: now, timeZone: timeZone)
        try journal.ingestWidgetCompletions(completions, at: now)
        let completed = Set(tasks.filter(\.completed).map(\.id))
        let completedCards = Set(cards.filter(\.completed).compactMap { UUID(uuidString: $0.id) })
        let annual = try journal.snapshot(completedTaskIDs: completed,
          completedDateCardIDs: completedCards, now: now, timeZone: timeZone)
        return Catalog(tasks: tasks, cards: cards, activity: annual)
      }
      DispatchQueue.main.async { [weak self] in
        guard let self else { return }
        self.loading = false
        defer {
          if self.pendingReload {
            self.pendingReload = false
            self.load()
          }
        }
        guard (try? self.checkedApp(validateScope: true)) != nil else { return }
        let indexChanged = self.lastIndexGeneration != generation
        self.lastIndexGeneration = generation
        let currentRecentPaths = self.app?.defaults.stringArray(forKey: "recentNotes") ?? []
        let currentIndexFirst = self.app?.allNotes.first
        let currentIndexCount = self.app?.allNotes.count ?? 0
        let currentIndexLoading = (self.app?.indexQueue.operationCount ?? 0) > 0
        // indexGeneration advances at request time, not publication time.
        // Observe actual new nodes too, so completed background indexing
        // refreshes initially missing/stale recent entries on the next poll.
        let recentChanged = currentRecentPaths != self.lastRecentPaths ||
          currentIndexFirst !== self.lastRecentIndexFirst || currentIndexCount != self.lastRecentIndexCount ||
          currentIndexLoading != self.lastRecentIndexLoading
        self.lastRecentPaths = currentRecentPaths
        self.lastRecentIndexFirst = currentIndexFirst
        self.lastRecentIndexCount = currentIndexCount
        self.lastRecentIndexLoading = currentIndexLoading
        let changed: Bool
        if let old = try? self.catalog?.get(), let new = try? result.get() {
          let a = old.activity, b = new.activity
          changed = old.tasks != new.tasks || old.cards != new.cards ||
            a.startedAt != b.startedAt || a.trackingStartDay != b.trackingStartDay ||
            a.todayDay != b.todayDay || a.periodStartDay != b.periodStartDay || a.timeZoneID != b.timeZoneID ||
            a.created != b.created || a.edited != b.edited || a.completed != b.completed ||
            a.activities != b.activities || a.activeDays != b.activeDays || a.calendar != b.calendar
        } else { changed = true }
        self.catalog = result
        if let newest = try? self.store.load(), let app = self.app, newest.id == self.scope.profileID,
          newest.revision != app.localProfile?.revision {
          app.localProfile = newest
          app.floatingWorkspace?.refreshLocalProfileFooter()
          app.settingsController?.refresh()
          self.page?.refresh(profile: newest, photoData: try? self.store.photoData(for: newest), scope: self.scope)
        } else if changed || indexChanged || recentChanged { self.page?.refreshData() }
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

  private func noteDisplay(id: UUID) -> ProfilePageItemDisplay {
    _ = noteNodes()
    guard scopeAvailable, let app = try? checkedApp(), app.noteLinkGraph?.ambiguousIDs.contains(id) != true,
      !conflictingIDs.contains(id) else { return unavailable("Материал недоступен") }
    guard let matches = indexedIDs[id], matches.count == 1, let node = matches.first else {
      return unavailable("Материал недоступен")
    }
    return noteDisplay(node)
  }

  private func unavailable(_ title: String) -> ProfilePageItemDisplay {
    .init(title: title, subtitle: "Удалён или недоступен", systemImage: "questionmark.circle", isAvailable: false)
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

  /// Use the same capped visit order as the library's existing “Недавние”
  /// filter. The indexed/current content modification date is the date shown,
  /// not an invented visit, creation or activity event. The profile does not
  /// assign an ID, seed recents, modify a note, or read its body to list it.
  func recent() throws -> [ProfilePageRecentItem] {
    recentRoutes.removeAll(keepingCapacity: true)
    let app = try checkedApp(validateScope: true)
    guard scopeAvailable, app.indexedRoot == root,
      app.indexQueue.operationCount == 0 || !app.allNotes.isEmpty else { throw ProfilePageLoading() }
    let notes = noteNodes()
    let byPath = Dictionary(notes.map { (app.relativePath($0.url), $0) },
      uniquingKeysWith: { first, _ in first })
    let recentPaths = app.defaults.stringArray(forKey: "recentNotes") ?? []
    var seen = Set<String>()
    var result: [ProfilePageRecentItem] = []
    for path in recentPaths.prefix(10) {
      guard seen.insert(path).inserted, let node = byPath[path],
        node.documentKind == .note, !node.isFolder,
        let cached = app.noteBodyCache[node.url], cached.identityIssue == nil,
        cached.documentKind == .note, cached.noteID == node.noteID,
        let indexedIdentity = cached.identity,
        NoteLinkIdentity.containedRegularNote(node.url, root: root),
        FileManager.default.isReadableFile(atPath: node.url.path),
        let values = try? node.url.resourceValues(forKeys: [.fileResourceIdentifierKey, .contentModificationDateKey]),
        let actualIdentity = values.fileResourceIdentifier as? NSObject,
        actualIdentity == indexedIdentity else { continue }
      if let id = node.noteID {
        guard indexedIDs[id]?.count == 1, !conflictingIDs.contains(id),
          app.noteLinkGraph?.ambiguousIDs.contains(id) != true else { continue }
      }
      let token = UUID().uuidString
      recentRoutes[token] = RecentRoute(url: node.url, noteID: node.noteID, fileIdentity: indexedIdentity)
      result.append(ProfilePageRecentItem(token: token, display: noteDisplay(node),
        modifiedAt: values.contentModificationDate ?? node.modifiedAt))
    }
    return result
  }

  /// Validate again at the actual user action. A stable document ID can
  /// follow a rename/move, but ambiguous or changed-kind IDs must not open.
  /// Legacy files without a marker keep the exact indexed URL and inode-like
  /// resource identity; never “find” a replacement by name.
  func openRecent(_ token: String) {
    guard let app = try? checkedApp(validateScope: true) else { return }
    guard let route = recentRoutes[token] else {
      app.showError("Список недавних изменился. Обновите его и повторите.")
      load()
      return
    }
    do {
      let target: URL
      if let id = route.noteID {
        guard let resolved = try app.freshMaterialIdentities(library: root)[id] else {
          throw LocalProfileError.conflict
        }
        target = resolved
      } else {
        target = route.url
        guard let values = try? target.resourceValues(forKeys: [.fileResourceIdentifierKey]),
          let currentIdentity = values.fileResourceIdentifier as? NSObject,
          currentIdentity == route.fileIdentity else { throw LocalProfileError.conflict }
      }
      guard NoteLinkIdentity.containedRegularNote(target, root: root) else {
        throw LocalProfileError.inaccessible
      }
      let raw = try String(contentsOf: target, encoding: .utf8)
      guard NoteLinkIdentity.documentKind(from: raw) == .note,
        try NoteLinkIdentity.read(from: raw) == route.noteID else { throw LocalProfileError.conflict }
      // The usual document navigation handles the dirty editor, returns from
      // the profile, synchronizes the library and records the visit itself.
      if app.quickMode { app.expandQuickNoteImmediately() }
      app.showWindow()
      app.openNote(target)
    } catch {
      app.showError("Заметка больше недоступна или изменилась. " + error.localizedDescription)
      app.refreshTree()
      load()
    }
  }

  /// The removed curation UI never changes existing material references.
  /// Preserve all older scopes and their order alongside the shared draft CAS.
  func save(_ draft: ProfilePageDraft) throws -> LocalProfile {
    let app = try checkedApp(validateScope: true)
    guard let current = try store.load(), current.id == draft.id,
      current.revision == draft.baseRevision else { throw LocalProfileError.conflict }
    var prepared = draft
    prepared.preferences.materials = current.page.materials
    try store.validatePageDraft(prepared, materialCount: current.page.materials.count)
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
      activity: {
        if self.activityIncomplete {
          throw NSError(domain: "knota.PrivateProfile", code: 1, userInfo: [
            NSLocalizedDescriptionKey: "Некоторые действия не удалось записать. Показатели в этом сеансе могут быть неполными."])
        }
        return try self.currentCatalog().activity
      },
      resolveActivity: { self.display($0) },
      openActivity: { self.open($0) },
      recent: { try self.recent() },
      openRecent: { self.openRecent($0) },
      save: { try self.save($0) },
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
