import Cocoa

/// Windows remain intact under the local UI lock: no editor is replaced by an
/// empty document, no window snapshot is persisted over the saved layout.
struct ProfileHiddenWindow {
  let window: NSWindow
  let visible: Bool
  let miniaturized: Bool
  let wasKey: Bool
  let responder: NSResponder?
  let title: String
  let representedURL: URL?
  let sharing: NSWindow.SharingType
  let contentHidden: Bool
  let accessories: [(NSView, Bool)]
}

/// The profile editor is an application-owned form, not a system warning.
/// Its native panel avoids eagerly laying out an accessory stack through NSAlert
/// (which can enter IconServices before AppKit starts the modal run loop).
/// The separate migration confirmation remains a real native panel.
@MainActor private final class LocalProfileFormActions: NSObject {
  weak var panel: NSPanel?
  @objc func accept(_ sender: Any?) {
    guard panel?.makeFirstResponder(nil) == true else { return }
    NSApp.stopModal(withCode: .alertFirstButtonReturn)
  }
  @objc func cancel(_ sender: Any?) { NSApp.stopModal(withCode: .alertSecondButtonReturn) }
}

@MainActor extension NotesApp {
  var localProfileFooter: (name: String, avatar: NSImage?)? {
    guard !profileAccessBlocked, let profile = localProfile else {
      profileFooterAvatarCache = nil
      return nil
    }
    let accentKey=ModernPalette.rgbHex(ModernPalette.resolvedAccent(profile.accent,dark:ModernPalette.dark,contrastEnhanced:ModernPalette.increasedContrast)) ?? profile.accent
    if let cached = profileFooterAvatarCache, cached.id == profile.id, cached.revision == profile.revision, cached.accentKey == accentKey {
      return (profile.displayName, cached.image)
    }
    let photo = profile.page.avatarMode == .photo ? (try? profileStore?.photoData(for: profile)) : nil
    let image = ProfilePageView.avatarImage(profile: profile, photoData: photo, size: 96)
    profileFooterAvatarCache = (profile.id, profile.revision, accentKey, image)
    return (profile.displayName, image)
  }
  var canCreateLocalProfile: Bool { localProfile == nil && !profileAccessBlocked && !profileSetupBusy }
  var localProfileLockEnabled: Bool { profileSecurity?.isEnabled == true }
  var profileAccentChoice: String { localProfile?.accent ?? "default" }

  func beginProfileStartup() {
    guard !startupComplete else { return }
    do {
      profileStartupError = nil
      profileSecurity?.deactivate()
      let store = try profileStore ?? LocalProfileStore.applicationStore()
      profileStore = store
      localProfile = try store.load()
      ModernPalette.profileAccentChoice = profileAccentChoice
      switch defaults.string(forKey: "appearance") {
      case "light": NSApp.appearance = NSAppearance(named: .aqua)
      case "dark": NSApp.appearance = NSAppearance(named: .darkAqua)
      default: NSApp.appearance = nil
      }
      if let profile = localProfile {
        try configureProfileSecurity(profile)
        if profileSecurity?.isLocked == true {
          profileAccessBlocked = true
          if notificationsEnabled { noteNotifications.removeAllPendingNotificationRequests() }
          revealProfileLock()
          return
        }
      }
      profileAccessBlocked = false
      closeProfileLockWindow()
      completeStartupAfterProfileAccess()
    } catch {
      profileAccessBlocked = true
      profileStartupError = error.localizedDescription
      revealProfileLock()
    }
  }

  private func configureProfileSecurity(_ profile: LocalProfile) throws {
    profileSecurity?.deactivate()
    let controller = ProfileSecurityController(profileID: profile.id, enabled: profile.lockEnabled,
      autoLockMinutes: profile.autoLockMinutes, auth: profileAuthenticationOverride ?? ProfileSecuritySystemAuthentication())
    controller.prepareToLock = { [weak self] in
      guard let self else { throw ProfileSecurityFailure.inactive }
      try self.prepareWindowsForProfileLock()
    }
    controller.persistOptions = { [weak self] enabled, minutes in
      guard let self, let store = self.profileStore else { throw LocalProfileError.noProfile }
      self.localProfile = try store.update(id: profile.id) { $0.lockEnabled = enabled; $0.autoLockMinutes = minutes }
    }
    controller.setWidgetPrivacy = { [weak self] enabled in
      guard let self else { throw ProfileSecurityFailure.inactive }
      let library = self.startupComplete ? self.root : self.defaults.string(forKey: "notesDirectory").map { URL(fileURLWithPath: $0, isDirectory: true) } ?? self.root
      try WidgetBoardBridge.configurePrivacy(profileID: profile.id, library: library, enabled: enabled)
    }
    controller.stateChanged = { [weak self] in self?.profileSecurityChanged() }
    controller.onAutomaticLockFailure = { [weak self] error in
      self?.status.stringValue = "Автоблокировка отложена: " + error.localizedDescription
    }
    profileSecurity = controller
    try controller.activate()
    installProfileActivityMonitor()
  }

  private func installProfileActivityMonitor() {
    guard profileActivityMonitor == nil else { return }
    profileActivityMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel]) { [weak self] event in
      guard let self else { return event }
      let permitted = MainActor.assumeIsolated { () -> Bool in
        self.profileSecurity?.checkInactivity()
        if self.profileAccessBlocked, event.window !== self.profileLockWindow { return false }
        self.profileSecurity?.userDidInteract()
        return true
      }
      return permitted ? event : nil
    }
    profileWakeObservers.append(NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
      MainActor.assumeIsolated { self?.profileSecurity?.checkInactivity() }
    })
    profileWakeObservers.append(NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
      MainActor.assumeIsolated { self?.profileSecurity?.checkInactivity() }
    })
  }

  /// This check is used by external routes and menu/keyboard entry points, not
  /// merely by the lock screen. A hidden editor cannot receive new commands.
  @discardableResult nonisolated func allowProfileContent() -> Bool {
    // Native target/action callbacks execute on the main thread. Refuse an
    // accidental worker-thread UI route rather than crossing actors unsafely.
    guard Thread.isMainThread else { return false }
    return MainActor.assumeIsolated {
      guard !profileSetupBusy else { return false }
      guard !profileAccessBlocked else { revealProfileLock(); return false }
      return true
    }
  }

  private func prepareWindowsForProfileLock() throws {
    floatingWorkspace?.dismissQuickLibrarySearch()
    // Discard an uncommitted appearance draft before locking. This attached
    // sheet has no document data or writes until explicit Apply.
    let cancelledAppearanceSheet = settingsController?.cancelAppearancePicker()
    let attached = window?.attachedSheet
    // AppKit can retain the ended sheet during its closing animation. Allow
    // only this exact already-cancelled picker, never an unrelated dialog.
    let appearanceSheetIsEnding = attached != nil && attached === cancelledAppearanceSheet
    guard !profileSetupBusy, !saveInProgress, NSApp.modalWindow == nil,
      attached == nil || appearanceSheetIsEnding || floatingWorkspace?.containsQuickLibrarySearchSheet(attached) == true else {
      throw ProfileSecurityFailure.busy
    }
    ModernDropdown.dismissAll()
    floatingWorkspace?.canvasBoard?.finishEditing()
    guard floatingWorkspace?.flushPendingCanvases() != false else { throw CocoaError(.fileWriteUnknown) }
    // Preserve the actual unsaved Markdown buffer and its baseline. Never
    // call newNote/saveCurrent merely because lockdown happened.
    quickSaveTimer?.invalidate(); quickSaveTimer = nil
    if startupComplete { persistDraft(); suspendProfileContentUpdates() }
    noteNotifications.removeAllPendingNotificationRequests()
  }

  private func profileSecurityChanged() {
    guard let security = profileSecurity else { return }
    if security.isLocked {
      profileAccessBlocked = true
      profileFooterAvatarCache = nil
      if startupComplete { suppressProfileWindows() }
      revealProfileLock()
      return
    }
    let wasBlocked = profileAccessBlocked
    profileAccessBlocked = false
    profileStartupError = nil
    closeProfileLockWindow()
    if !startupComplete {
      profileSavedMenu = nil
      completeStartupAfterProfileAccess()
    } else if wasBlocked {
      if contrastRefreshPending { contrastRefreshPending=false; applyTheme() }
      restoreProfileWindows()
      resumeProfileContentUpdates()
      if notificationsEnabled { rescheduleReminders() }
      refreshDesktopWidgets()
      if let link = pendingCalendarNoteURL { pendingCalendarNoteURL = nil; openCalendarNoteURL(link) }
      else if pendingQuickNote { pendingQuickNote = false; openQuickNote() }
      else if pendingRegularWindow { pendingRegularWindow = false; showWindow() }
    }
    floatingWorkspace?.refreshLocalProfileFooter()
    settingsController?.refresh()
  }

  private func installLockedMenu() {
    if profileSavedMenu != nil { return }
    profileSavedMenu = NSApp.mainMenu
    let menu = NSMenu()
    let root = NSMenuItem(); menu.addItem(root)
    let actions = NSMenu(title: "knota")
    let unlock = actions.addItem(withTitle: "Разблокировать…", action: #selector(unlockLocalProfile), keyEquivalent: "")
    unlock.target = self
    actions.addItem(withTitle: "Завершить", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    root.submenu = actions; NSApp.mainMenu = menu
  }
  private func suppressProfileWindows() {
    guard profileHiddenWindows.isEmpty else { return }
    installLockedMenu()
    for w in NSApp.windows where w !== profileLockWindow && (w.isVisible || w.isMiniaturized) {
      let accessories = w.titlebarAccessoryViewControllers.map { ($0.view, $0.view.isHidden) }
      profileHiddenWindows.append(ProfileHiddenWindow(window: w, visible: w.isVisible, miniaturized: w.isMiniaturized,
        wasKey: w.isKeyWindow, responder: w.firstResponder,
        title: w.title, representedURL: w.representedURL, sharing: w.sharingType,
        contentHidden: w.contentView?.isHidden ?? false, accessories: accessories))
      w.makeFirstResponder(nil)
      w.contentView?.isHidden = true
      accessories.forEach { $0.0.isHidden = true }
      w.title = "knota"; w.representedURL = nil; w.sharingType = .none
      if w.isMiniaturized { w.deminiaturize(nil) }
      w.orderOut(nil)
    }
  }

  private func restoreProfileWindows() {
    if let menu = profileSavedMenu { NSApp.mainMenu = menu }; profileSavedMenu = nil
    let hidden = profileHiddenWindows; profileHiddenWindows.removeAll()
    for saved in hidden {
      let w = saved.window
      w.contentView?.isHidden = saved.contentHidden
      saved.accessories.forEach { $0.0.isHidden = $0.1 }
      w.title = saved.title; w.representedURL = saved.representedURL; w.sharingType = saved.sharing
      if saved.miniaturized { w.orderFront(nil); w.miniaturize(nil) }
      else if saved.visible { w.orderFront(nil) }
    }
    if let key = hidden.first(where: { $0.wasKey && !$0.miniaturized }) {
      key.window.makeKeyAndOrderFront(nil)
      if let responder = key.responder { key.window.makeFirstResponder(responder) }
    } else if window?.isVisible == true { window.makeKeyAndOrderFront(nil) }
    else if hidden.isEmpty { window?.makeKeyAndOrderFront(nil) }
  }

  func revealProfileLock() {
    guard profileAccessBlocked, !profileSetupBusy else { return }
    if !startupComplete && profileLockWindow == nil { installLockedMenu() }
    if let lockWindow = profileLockWindow {
      lockWindow.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true); return
    }
    let lockWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 440, height: 300),
      styleMask: [.titled, .miniaturizable], backing: .buffered, defer: false)
    lockWindow.title = "knota"; lockWindow.isReleasedWhenClosed = false
    lockWindow.sharingType = .none
    let body = NSView(); lockWindow.contentView = body
    body.wantsLayer = true; body.layer?.backgroundColor = ModernPalette.surface.cgColor
    let image = NSImageView(image: NSImage(systemSymbolName: "lock.shield", accessibilityDescription: "Блокировка профиля") ?? NSImage())
    image.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 28, weight: .regular)
    image.contentTintColor = ModernPalette.accent
    let title = NSTextField(labelWithString: profileStartupError == nil ? "Профиль заблокирован" : "Профиль недоступен")
    title.font = .systemFont(ofSize: 21, weight: .semibold); title.alignment = .center
    let message = NSTextField(wrappingLabelWithString: profileStartupError ?? "Разблокируй через системную проверку macOS. Файлы Markdown не шифруются.")
    message.alignment = .center; message.textColor = ModernPalette.muted
    let button = ModernButton(title: profileStartupError == nil ? "Разблокировать" : "Повторить", target: self, action: #selector(unlockLocalProfile))
    button.role = .primary; button.keyEquivalent = "\r"; button.identifier = NSUserInterfaceItemIdentifier("profileUnlock")
    let stack = NSStackView(views: [image, title, message, button]); stack.orientation = .vertical
    stack.alignment = .centerX; stack.spacing = ModernSpacing.md; stack.translatesAutoresizingMaskIntoConstraints = false
    body.addSubview(stack)
    NSLayoutConstraint.activate([stack.centerXAnchor.constraint(equalTo: body.centerXAnchor), stack.centerYAnchor.constraint(equalTo: body.centerYAnchor),
      stack.leadingAnchor.constraint(greaterThanOrEqualTo: body.leadingAnchor, constant: ModernSpacing.xxl), stack.trailingAnchor.constraint(lessThanOrEqualTo: body.trailingAnchor, constant: -ModernSpacing.xxl),
      message.widthAnchor.constraint(lessThanOrEqualToConstant: 360)])
    profileLockWindow = lockWindow; profileLockButton = button; profileLockStatus = message
    lockWindow.center(); lockWindow.makeKeyAndOrderFront(nil); lockWindow.makeFirstResponder(button)
    NSApp.activate(ignoringOtherApps: true)
  }
  private func closeProfileLockWindow() {
    profileLockWindow?.orderOut(nil); profileLockWindow = nil; profileLockStatus = nil; profileLockButton = nil
  }
  @objc func lockLocalProfile() {
    guard let profileSecurity else { return }
    do { try profileSecurity.lock() } catch { showError(error.localizedDescription) }
  }
  @objc func unlockLocalProfile() {
    if profileStartupError != nil {
      closeProfileLockWindow()
      if !startupComplete { beginProfileStartup(); return }
      do {
        guard let store = profileStore, let profile = try store.load() else { throw LocalProfileError.noProfile }
        localProfile = profile
        guard authorizeLibraryForProfile(root) else { revealProfileLock(); return }
        try configureProfileSecurity(profile)
        profileSecurityChanged()
      } catch { profileStartupError = error.localizedDescription; revealProfileLock() }
      return
    }
    guard let profileSecurity else { return }
    profileLockButton?.isEnabled = false
    Task { @MainActor [weak self] in
      do { try await profileSecurity.unlock() }
      catch {
        self?.profileLockStatus?.stringValue = error.localizedDescription
        self?.profileLockButton?.isEnabled = true
      }
    }
  }

  // Deliberate attachment. Existing files are not moved; a verified copy is
  // created by the model before legacy planning is promoted in place.
  /// An application-specific consent, not an operating-system permission
  /// dialog. NSAlert's initializer itself loads IconServices before any icon
  /// override can be applied; the native CI sample confirmed a synchronous
  /// XPC stall there. Keep the two real choices in an ordinary native panel.
  private func confirmProfileAttachment(title: String, message: String) -> Bool {
    let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 410, height: 190),
      styleMask: [.titled], backing: .buffered, defer: false)
    panel.title = title; panel.isReleasedWhenClosed = false
    let explanation = NSTextField(wrappingLabelWithString: message)
    explanation.textColor = ModernPalette.text
    let actions = LocalProfileFormActions(); actions.panel = panel
    let accept = NSButton(title: "Подключить", target: actions, action: #selector(LocalProfileFormActions.accept(_:)))
    accept.keyEquivalent = "\r"; accept.setAccessibilityIdentifier("profileAttachmentAccept")
    let cancel = NSButton(title: "Отмена", target: actions, action: #selector(LocalProfileFormActions.cancel(_:)))
    cancel.keyEquivalent = "\u{1b}"; cancel.setAccessibilityIdentifier("profileAttachmentCancel")
    let buttons = NSStackView(views: [cancel, accept]); buttons.orientation = .horizontal; buttons.spacing = ModernSpacing.sm
    let form = NSStackView(views: [explanation, buttons]); form.orientation = .vertical
    form.alignment = .leading; form.spacing = ModernSpacing.xl
    let body = NSView(); panel.contentView = body; form.translatesAutoresizingMaskIntoConstraints = false; body.addSubview(form)
    let inset = ModernSpacing.xl
    NSLayoutConstraint.activate([
      form.leadingAnchor.constraint(equalTo: body.leadingAnchor, constant: inset),
      form.trailingAnchor.constraint(equalTo: body.trailingAnchor, constant: -inset),
      form.topAnchor.constraint(equalTo: body.topAnchor, constant: inset),
      form.bottomAnchor.constraint(lessThanOrEqualTo: body.bottomAnchor, constant: -inset),
      explanation.widthAnchor.constraint(equalTo: form.widthAnchor), buttons.trailingAnchor.constraint(equalTo: form.trailingAnchor)
    ])
    panel.initialFirstResponder = cancel; panel.defaultButtonCell = accept.cell as? NSButtonCell
    panel.center()
    let response = withExtendedLifetime(actions) { NSApp.runModal(for: panel) }; panel.orderOut(nil)
    return response == .alertFirstButtonReturn
  }

  func authorizeLibraryForProfile(_ directory: URL) -> Bool {
    guard let store = profileStore else { showError(LocalProfileError.noProfile.localizedDescription); return false }
    guard let profile = localProfile else {
      do {
        guard try store.existingOwner(at: directory) == nil else { throw LocalProfileError.foreignOwner }
        try WidgetBoardBridge.configureLegacyPrivacy(library: directory)
        return true
      } catch { showError(error.localizedDescription); return false }
    }
    do {
      switch try store.binding(at: directory, profileID: profile.id) {
      case .owned: break
      case .foreign: throw LocalProfileError.foreignOwner
      case .unbound:
        guard confirmProfileAttachment(title: "Подключить библиотеку к локальному профилю?",
          message: "Папка «\(directory.lastPathComponent)» останется на месте. Сначала knota создаст и проверит резервную копию. UUID документов и Markdown не изменяются. Данные не отправляются в сеть.") else { return false }
        try attachProfileLibrary(directory, store: store, profile: profile)
      }
      try WidgetBoardBridge.configurePrivacy(profileID: profile.id, library: directory, enabled: profile.lockEnabled)
      return true
    } catch { showError(error.localizedDescription); return false }
  }

  private func attachProfileLibrary(_ directory: URL, store: LocalProfileStore, profile: LocalProfile) throws {
    let captured = try LocalProfileStore.legacySettings(defaults: defaults, library: directory, libraryKeys: Self.libraryKeys)
    let legacyBytes = try PropertyListSerialization.data(fromPropertyList: captured, format: .binary, options: 0)
    // The full content snapshot is a disk operation, not a main-thread UI
    // computation. Keep a non-dismissible progress panel while checking it.
    let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 390, height: 120), styleMask: [.titled], backing: .buffered, defer: false)
    panel.title = "Подключение библиотеки"; panel.isReleasedWhenClosed = false
    let view = NSView(); panel.contentView = view
    let label = NSTextField(wrappingLabelWithString: "Создаётся и проверяется резервная копия. Не закрывай приложение.")
    let indicator = NSProgressIndicator(); indicator.style = .spinning; indicator.startAnimation(nil)
    let stack = NSStackView(views: [indicator,label]); stack.orientation = .vertical; stack.alignment = .centerX; stack.spacing = 12
    stack.translatesAutoresizingMaskIntoConstraints = false; view.addSubview(stack)
    NSLayoutConstraint.activate([stack.centerXAnchor.constraint(equalTo: view.centerXAnchor), stack.centerYAnchor.constraint(equalTo: view.centerYAnchor), label.widthAnchor.constraint(lessThanOrEqualToConstant: 340)])
    profileSetupBusy = true
    defer { profileSetupBusy = false; panel.orderOut(nil) }
    var result: Result<LocalProfileLibraryBinding, Error>?
    DispatchQueue.global(qos: .userInitiated).async {
      let completed = Result {
        guard let legacy = try PropertyListSerialization.propertyList(from: legacyBytes, options: [], format: nil) as? [String: Any] else { throw LocalProfileError.invalid }
        return try store.attach(library: directory, profileID: profile.id, confirmed: true, legacySettings: legacy) {
          try preparePortablePlanningForProfile(directory, defaults: .standard)
        }
      }
      DispatchQueue.main.async { result = completed; NSApp.stopModal() }
    }
    panel.center(); panel.makeKeyAndOrderFront(nil); NSApp.runModal(for: panel)
    guard let result else { throw LocalProfileError.backupFailed }
    _ = try result.get()
  }

  @objc func openLocalProfileEditor() {
    guard allowProfileContent(), !profileSetupBusy, let store = profileStore else { return }
    if localProfile != nil { editPersonalProfile(); return }
    let previous = localProfile
    #if PROFILE_VISUALS
    print("PROFILE FORM: construct native panel")
    #endif
    let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 410, height: 330),
      styleMask: [.titled], backing: .buffered, defer: false)
    panel.title = previous == nil ? "Создать локальный профиль" : "Локальный профиль"
    panel.isReleasedWhenClosed = false
    let explanation = NSTextField(wrappingLabelWithString: "Профиль хранится на этом Mac. Почта и сервер не нужны. Блокировка защищает окна knota, но не шифрует Markdown.")
    explanation.textColor = ModernPalette.muted
    let name = NSTextField(frame: NSRect(x: 0, y: 0, width: 315, height: 26)); name.placeholderString = "Имя"; name.stringValue = previous?.displayName ?? ""
    name.setAccessibilityLabel("Имя профиля")
    let enable = NSButton(checkboxWithTitle: "Блокировка через Touch ID / macOS", target: nil, action: nil)
    enable.state = previous?.lockEnabled == true ? .on : .off
    let timeout = NSPopUpButton(frame: .zero, pullsDown: false); timeout.setAccessibilityLabel("Автоблокировка")
    let intervals = [0,1,5,15,30,60,1440]
    for minutes in intervals { timeout.addItem(withTitle: minutes == 0 ? "Только вручную" : "Через \(minutes) мин бездействия"); timeout.lastItem?.tag = minutes }
    timeout.selectItem(withTag: previous?.autoLockMinutes ?? 0)
    let privacy = NSTextField(wrappingLabelWithString: "При включённой защите текст всегда скрыт в виджетах, чтобы не раскрыть его через системный кеш.")
    privacy.textColor = ModernPalette.muted; privacy.font = .systemFont(ofSize: 11)
    let actions = LocalProfileFormActions(); actions.panel = panel
    let accept = NSButton(title: previous == nil ? "Создать и подключить" : "Сохранить", target: actions, action: #selector(LocalProfileFormActions.accept(_:)))
    accept.keyEquivalent = "\r"; accept.setAccessibilityIdentifier("profileFormAccept")
    let cancel = NSButton(title: "Отмена", target: actions, action: #selector(LocalProfileFormActions.cancel(_:)))
    cancel.keyEquivalent = "\u{1b}"; cancel.setAccessibilityIdentifier("profileFormCancel")
    name.setAccessibilityIdentifier("profileDisplayName")
    enable.setAccessibilityIdentifier("profileProtectionEnabled"); timeout.setAccessibilityIdentifier("profileAutoLock")
    let buttons = NSStackView(views: [cancel, accept]); buttons.orientation = .horizontal; buttons.spacing = ModernSpacing.sm
    let form = NSStackView(views: [explanation,name,enable,timeout,privacy,buttons]); form.orientation = .vertical; form.alignment = .leading; form.spacing = ModernSpacing.md
    let body = NSView(); panel.contentView = body; form.translatesAutoresizingMaskIntoConstraints = false; body.addSubview(form)
    let inset = ModernSpacing.xl
    NSLayoutConstraint.activate([
      form.leadingAnchor.constraint(equalTo: body.leadingAnchor, constant: inset),
      form.trailingAnchor.constraint(equalTo: body.trailingAnchor, constant: -inset),
      form.topAnchor.constraint(equalTo: body.topAnchor, constant: inset),
      form.bottomAnchor.constraint(lessThanOrEqualTo: body.bottomAnchor, constant: -inset),
      explanation.widthAnchor.constraint(equalTo: form.widthAnchor), privacy.widthAnchor.constraint(equalTo: form.widthAnchor),
      name.widthAnchor.constraint(equalTo: form.widthAnchor),
      timeout.widthAnchor.constraint(equalTo: form.widthAnchor), buttons.trailingAnchor.constraint(equalTo: form.trailingAnchor)
    ])
    panel.initialFirstResponder = name; panel.defaultButtonCell = accept.cell as? NSButtonCell
    panel.center()
    #if PROFILE_VISUALS
    print("PROFILE FORM: enter native modal")
    #endif
    // Cocoa target/action does not retain its target. Keep it alive for the
    // entire synchronous modal session, including optimized release builds.
    let response = withExtendedLifetime(actions) { NSApp.runModal(for: panel) }; panel.orderOut(nil)
    #if PROFILE_VISUALS
    print("PROFILE FORM: modal returned", response.rawValue)
    #endif
    guard response == .alertFirstButtonReturn else { return }
    let avatarKey = previous?.avatar ?? LocalProfile.avatars[0]
    let wantedLock = enable.state == .on, minutes = timeout.selectedTag()
    do {
      if let previous {
        localProfile = try store.update(id: previous.id, expectedRevision: previous.revision) { $0.displayName = name.stringValue; $0.avatar = avatarKey }
      } else {
        guard canCreateLocalProfile, !saveInProgress, floatingWorkspace?.flushPendingCanvases() != false else { throw ProfileSecurityFailure.busy }
        persistDraft()
        #if PROFILE_VISUALS
        print("PROFILE FORM: enter distinct migration confirmation")
        #endif
        guard confirmProfileAttachment(title: "Подключить текущую библиотеку?",
          message: "Создадим проверенную резервную копию папки «\(root.lastPathComponent)» и локальных данных. Ничего не перемещается и не загружается в интернет.") else { return }
        let created = try store.create(displayName: name.stringValue, avatar: avatarKey)
        localProfile = created
        do { try attachProfileLibrary(root, store: store, profile: created); try configureProfileSecurity(created) }
        catch {
          profileAccessBlocked = true; profileStartupError = error.localizedDescription
          suppressProfileWindows(); revealProfileLock(); return
        }
      }
      floatingWorkspace?.refreshLocalProfileFooter()
      if let controller = profileSecurity {
        Task { @MainActor [weak self] in
          do {
            if controller.isEnabled != wantedLock { try await controller.setEnabled(wantedLock) }
            try controller.setAutoLockMinutes(minutes)
            self?.refreshDesktopWidgets()
          } catch { self?.showError(error.localizedDescription) }
        }
      }
    } catch { showError(error.localizedDescription) }
  }

  @objc func openPersonalizationSettings() {
    guard allowProfileContent() else { return }
    showSettings(); settingsController?.showAppearance()
  }
  func setProfileAccent(_ choice: String) throws {
    guard allowProfileContent(), let profile = localProfile, let store = profileStore else { throw LocalProfileError.noProfile }
    localProfile = try store.update(id: profile.id) { $0.accent = choice }
    ModernPalette.profileAccentChoice = profileAccentChoice
    applyTheme(); floatingWorkspace?.refreshLocalProfileFooter(); refreshDesktopWidgets()
  }
  @objc func openAppHelp() {
    guard allowProfileContent() else { return }
    let alert = makeKnotaAlert(); alert.messageText = "Справка knota"
    alert.informativeText = "Заметки, доски и карты остаются локальными. Профиль не является облачным аккаунтом. Блокировка интерфейса не шифрует файлы."
    alert.addButton(withTitle: "Руководство онлайн"); alert.addButton(withTitle: "Закрыть")
    if alert.runModal() == .alertFirstButtonReturn, let url = URL(string: "https://github.com/kip0VV/knota/blob/main/docs/guide.md") { NSWorkspace.shared.open(url) }
  }
  @objc func showProfileTrash() {
    guard allowProfileContent() else { return }
    guard let profile = localProfile, let store = profileStore else { openSystemTrash(); return }
    do {
      let entries = try LocalProfileTrash(store: store).entries(library: root, profileID: profile.id)
      let alert = makeKnotaAlert(); alert.messageText = "Корзина профиля"
      alert.informativeText = "Здесь показываются записи, перемещённые knota после подключения профиля. Ранее удалённые файлы доступны в Корзине macOS."
      let listing = NSTextView(frame: NSRect(x: 0,y: 0,width: 330,height: 125)); listing.isEditable = false; listing.isSelectable = true
      listing.string = entries.isEmpty ? "Нет удалённых записей" : entries.map { $0.originalRelativePath + ($0.availableURL == nil ? " · недоступно" : "") }.joined(separator: "\n")
      let scroll = OverlayThumbScrollView(frame: NSRect(x:0,y:0,width:340,height:130)); scroll.documentView = listing; scroll.installOverlayThumb()
      alert.accessoryView = scroll; alert.addButton(withTitle: "Корзина macOS"); alert.addButton(withTitle: "Закрыть")
      if alert.runModal() == .alertFirstButtonReturn { openSystemTrash() }
    } catch { showError(error.localizedDescription) }
  }
  private func openSystemTrash() {
    if let url = try? FileManager.default.url(for: .trashDirectory, in: .userDomainMask, appropriateFor: root, create: false) { NSWorkspace.shared.open(url) }
  }
}
