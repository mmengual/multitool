import Foundation
import MultitoolShared
import Security

/// The lock in front of the daemons. Unlocking asks macOS for Multitool's right
/// (`HelperIdentity.daemonsRight`): macOS shows its own password window, the app
/// never sees the password. The app keeps the authorization and hands its
/// 32-byte external form to the helper with each action. Locking destroys the
/// rights: on a click, when the monitor closes, or 300 s after unlocking (the
/// countdown doesn't restart with each action). The right itself expires after
/// 300 s on macOS's side, so the helper refuses a token the app forgot to drop.
@MainActor
final class StartupLock: ObservableObject {
    static let shared = StartupLock()

    /// nil when locked.
    @Published private(set) var unlockedUntil: Date?

    var isUnlocked: Bool {
        guard let unlockedUntil else { return false }
        return unlockedUntil > Date()
    }

    static let duration: TimeInterval = 300

    private var authorization: AuthorizationRef?
    private var autoLock: Task<Void, Never>?
    /// One password window at a time.
    private var pending: Task<Bool, Never>?

    private init() {}

    /// Asks macOS for the right, with its password window. False when the user
    /// cancels or the request is refused, without a message.
    func unlock() async -> Bool {
        if isUnlocked { return true }
        if let pending { return await pending.value }
        let task = Task { await self.performUnlock() }
        pending = task
        let result = await task.value
        pending = nil
        return result
    }

    private func performUnlock() async -> Bool {
        lock()
        // The helper registers the right at start: it must run before asking.
        guard await HelperClient.shared.ensureRunning() else {
            Log.startup.error("unlock: privileged helper unavailable")
            return false
        }
        let box = await Task.detached(priority: .userInitiated) { Self.requestRight() }.value
        guard let reference = box?.reference else { return false }
        authorization = reference
        unlockedUntil = Date().addingTimeInterval(Self.duration)
        autoLock = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(Self.duration * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.lock()
        }
        return true
    }

    /// Destroys the rights. Idempotent.
    func lock() {
        autoLock?.cancel()
        autoLock = nil
        if let authorization {
            AuthorizationFree(authorization, [.destroyRights])
            self.authorization = nil
        }
        if unlockedUntil != nil { unlockedUntil = nil }
    }

    /// The authorization's external form, to send to the helper; nil when locked.
    func token() -> Data? {
        guard isUnlocked, let authorization else { return nil }
        var external = AuthorizationExternalForm()
        guard AuthorizationMakeExternalForm(authorization, &external) == errAuthorizationSuccess else {
            Log.startup.error("unlock: AuthorizationMakeExternalForm failed")
            return nil
        }
        return withUnsafeBytes(of: &external) { Data($0) }
    }

    // MARK: - Authorization Services

    private struct Reference: @unchecked Sendable {
        let reference: AuthorizationRef
    }

    /// Blocks while macOS shows its password window: never on the main thread.
    private nonisolated static func requestRight() -> Reference? {
        var reference: AuthorizationRef?
        let created = AuthorizationCreate(nil, nil, [], &reference)
        guard created == errAuthorizationSuccess, let reference else {
            Log.startup.error("unlock: AuthorizationCreate failed, status \(created)")
            return nil
        }
        let flags: AuthorizationFlags = [.interactionAllowed, .extendRights, .preAuthorize]
        let status: OSStatus = HelperIdentity.daemonsRight.withCString { name in
            var item = AuthorizationItem(name: name, valueLength: 0, value: nil, flags: 0)
            return withUnsafeMutablePointer(to: &item) { pointer in
                var rights = AuthorizationRights(count: 1, items: pointer)
                return AuthorizationCopyRights(reference, &rights, nil, flags, nil)
            }
        }
        guard status == errAuthorizationSuccess else {
            AuthorizationFree(reference, [.destroyRights])
            // The user closing the password window isn't an error.
            if status != errAuthorizationCanceled {
                Log.startup.error("unlock: AuthorizationCopyRights status \(status)")
            }
            return nil
        }
        return Reference(reference: reference)
    }
}
