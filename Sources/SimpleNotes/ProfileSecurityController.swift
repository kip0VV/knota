import Foundation
import LocalAuthentication
import Security

/// Non-secret options are stored by the local profile registry. The Keychain
/// credential only gates UI access; it does not encrypt the Markdown library.
enum ProfileSecurityFailure: LocalizedError {
  case cancelled, unavailable, credentialUnavailable, systemCheckFailed, busy, inactive, invalidTimeout
  var errorDescription: String? {
    switch self {
    case .cancelled: return "Проверка отменена."
    case .unavailable: return "Системная проверка недоступна. Проверьте настройки входа в macOS."
    case .credentialUnavailable: return "Не удалось получить защищённую запись Связки ключей. Файлы библиотеки не изменены."
    case .systemCheckFailed: return "macOS не подтвердила доступ. Можно повторить попытку."
    case .busy: return "Системная проверка уже открыта."
    case .inactive: return "Профиль больше не активен."
    case .invalidTimeout: return "Выберите допустимый интервал автоблокировки."
    }
  }
}

protocol ProfileSecurityAuthenticating {
  func authorize(profileID: UUID, enrolling: Bool) async throws
}

struct ProfileSecuritySystemAuthentication: ProfileSecurityAuthenticating {
  func authorize(profileID: UUID, enrolling: Bool) async throws {
    // All potentially blocking Keychain operations run off AppKit's main thread.
    try await Task.detached(priority: .userInitiated) {
      let context = LAContext()
      defer { context.invalidate() }
      context.localizedCancelTitle = "Отмена"
      var unavailable: NSError?
      guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &unavailable) else {
        throw ProfileSecurityFailure.unavailable
      }
      let reason = enrolling ? "Включить блокировку локального профиля knota" : "Подтвердить доступ к локальному профилю knota"
      do {
        guard try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) else {
          throw ProfileSecurityFailure.systemCheckFailed
        }
      } catch let error as LAError {
        switch error.code {
        case .userCancel, .systemCancel, .appCancel: throw ProfileSecurityFailure.cancelled
        case .notInteractive, .passcodeNotSet: throw ProfileSecurityFailure.unavailable
        default: throw ProfileSecurityFailure.systemCheckFailed
        }
      }
      let item: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "io.github.kip0vv.knota.local-profile-lock.v1",
        kSecAttrAccount as String: profileID.uuidString.lowercased(),
        kSecUseDataProtectionKeychain as String: true,
        kSecUseAuthenticationContext as String: context
      ]
      if enrolling {
        guard let acl = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
                                                        .userPresence, nil) else {
          throw ProfileSecurityFailure.credentialUnavailable
        }
        var token = Data(count: 32)
        defer { token.resetBytes(in: 0..<token.count) }
        guard token.withUnsafeMutableBytes({ SecRandomCopyBytes(kSecRandomDefault, $0.count, $0.baseAddress!) }) == errSecSuccess else {
          throw ProfileSecurityFailure.credentialUnavailable
        }
        var add = item
        add[kSecValueData as String] = token
        add[kSecAttrAccessControl as String] = acl
        let status = SecItemAdd(add as CFDictionary, nil)
        guard status == errSecSuccess || status == errSecDuplicateItem else {
          throw ProfileSecurityFailure.credentialUnavailable
        }
      }
      // Reading the protected value, not just authenticating the OS user or
      // finding an item by UUID, is the capability check.
      var query = item
      query[kSecReturnData as String] = true
      query[kSecMatchLimit as String] = kSecMatchLimitOne
      var result: CFTypeRef?
      let status = SecItemCopyMatching(query as CFDictionary, &result)
      guard status != errSecUserCanceled else { throw ProfileSecurityFailure.cancelled }
      guard status == errSecSuccess, (result as? Data)?.count == 32 else {
        throw ProfileSecurityFailure.credentialUnavailable
      }
    }.value
  }
}

@MainActor
final class ProfileSecurityController {
  let profileID: UUID
  private(set) var isEnabled: Bool
  private(set) var isLocked: Bool
  private(set) var autoLockMinutes: Int
  var prepareToLock: () throws -> Void = {}
  var stateChanged: () -> Void = {}
  var persistOptions: (Bool, Int) throws -> Void = { _, _ in }
  var setWidgetPrivacy: (Bool) throws -> Void = { _ in }
  var onAutomaticLockFailure: (Error) -> Void = { _ in }
  private let auth: ProfileSecurityAuthenticating
  private var timer: Timer?
  private var isActive = false
  private var pending = false
  private var generation: UInt64 = 0

  init(profileID: UUID, enabled: Bool, autoLockMinutes: Int,
       auth: ProfileSecurityAuthenticating = ProfileSecuritySystemAuthentication()) {
    self.profileID = profileID
    isEnabled = enabled
    isLocked = enabled
    self.autoLockMinutes = min(1440, max(0, autoLockMinutes))
    self.auth = auth
  }

  /// Never opens the UI merely because reading an enabled profile succeeded.
  func activate() throws {
    try setWidgetPrivacy(isEnabled)
    isActive = true
    userDidInteract()
  }
  /// Cancels stale completions before any window/registry is reused.
  func deactivate() {
    generation &+= 1
    isActive = false
    automaticLockPending = false
    lastActivity = nil
    timer?.invalidate()
    timer = nil
    isLocked = isEnabled
  }

  func lock() throws {
    guard isActive else { throw ProfileSecurityFailure.inactive }
    guard isEnabled else { return }
    if isLocked {
      if pending { generation &+= 1 }
      return
    }
    try prepareToLock()
    automaticLockPending = false
    lastActivity = nil
    generation &+= 1
    timer?.invalidate()
    timer = nil
    isLocked = true
    stateChanged()
  }

  func unlock() async throws {
    guard isActive else { throw ProfileSecurityFailure.inactive }
    guard isEnabled, isLocked else { return }
    try await authenticate(enrolling: false)
    isLocked = false
    userDidInteract()
    stateChanged()
  }

  func setEnabled(_ enabled: Bool) async throws {
    guard isActive else { throw ProfileSecurityFailure.inactive }
    guard enabled != isEnabled else { return }
    try await authenticate(enrolling: enabled)
    if enabled {
      // Publish the restrictive gate before committing opt-in. If the second
      // write fails widgets remain safely redacted until an explicit retry.
      try setWidgetPrivacy(true)
      try persistOptions(true, autoLockMinutes)
    } else {
      try persistOptions(false, autoLockMinutes)
    }
    isEnabled = enabled
    isLocked = false
    userDidInteract()
    defer { stateChanged() }
    // Relax only after the authenticated metadata write. No sensitive bytes
    // are left by this method if the process exits between the two writes.
    if !enabled { try setWidgetPrivacy(false) }
  }

  func setAutoLockMinutes(_ minutes: Int) throws {
    guard isActive else { throw ProfileSecurityFailure.inactive }
    guard (0...1440).contains(minutes) else { throw ProfileSecurityFailure.invalidTimeout }
    try persistOptions(isEnabled, minutes)
    autoLockMinutes = minutes
    automaticLockPending = false
    userDidInteract()
    stateChanged()
  }

  private func authenticate(enrolling: Bool) async throws {
    guard !pending else { throw ProfileSecurityFailure.busy }
    let current = generation
    pending = true
    defer { pending = false }
    try await auth.authorize(profileID: profileID, enrolling: enrolling)
    guard isActive, current == generation else { throw ProfileSecurityFailure.inactive }
  }

  private var lastActivity: Date?
  private var automaticLockPending = false
  func userDidInteract(at now: Date = Date()) {
    guard isActive, isEnabled, !isLocked, autoLockMinutes > 0 else {
      timer?.invalidate()
      timer = nil
      lastActivity = nil
      automaticLockPending = false
      return
    }
    // Activity cannot silently extend an already overdue lock, e.g. while
    // the user is dismissing a modal sheet or a save finishes.
    guard !automaticLockPending else { return }
    lastActivity = now
    scheduleLockCheck(at: now.addingTimeInterval(TimeInterval(autoLockMinutes * 60)))
  }

  private func scheduleLockCheck(at deadline: Date) {
    if let timer, timer.isValid {
      timer.fireDate = deadline
      return
    }
    let callback = Timer(fire: deadline, interval: 0, repeats: false) { [weak self] _ in
      Task { @MainActor in self?.checkInactivity() }
    }
    timer = callback
    RunLoop.main.add(callback, forMode: .common)
  }

  /// May also be called after wake: a suspended run loop cannot deliver a
  /// timer while the Mac sleeps. A renewed activity wins only before the deadline.
  func checkInactivity(at now: Date = Date()) {
    guard isActive, isEnabled, !isLocked, autoLockMinutes > 0 else { return }
    guard automaticLockPending || lastActivity.map({
      now.timeIntervalSince($0) >= TimeInterval(autoLockMinutes * 60)
    }) == true else { return }
    let alreadyPending = automaticLockPending
    automaticLockPending = true
    do { try lock() }
    catch {
      // Preserve the actual idle deadline rather than granting another
      // full timeout after a refused modal/dirty-save lock attempt.
      if !alreadyPending { onAutomaticLockFailure(error) }
      scheduleLockCheck(at: now.addingTimeInterval(1))
    }
  }

  deinit { timer?.invalidate() }
}
