import Foundation
import SwiftDependencyInjection
import Testing
@testable import Callback

/// When the Settings tab shows its "!" badge for permissions.
@MainActor
struct PermissionBadgeTests {
    @Test func noBadgeWhenEverythingIsAllowed() async {
        let state = await appState(microphone: true, notifications: true)

        #expect(!state.needsPermissions)
    }

    @Test func badgeWhenTheMicrophoneIsOff() async {
        let state = await appState(microphone: false, notifications: true)

        #expect(state.needsPermissions)
    }

    @Test func badgeWhenNotificationsAreOff() async {
        let state = await appState(microphone: true, notifications: false)

        #expect(state.needsPermissions)
    }

    @Test func badgeGoesOnceTurnedOnInSystemSettings() async {
        let notifications = SwitchableNotifications(allowed: false)
        let state = await appState(microphone: true, notifications: notifications)

        await notifications.set(true)
        await state.refreshPermissions()

        #expect(!state.needsPermissions)
    }

    private func appState(microphone: Bool, notifications: Bool) async -> AppState {
        await appState(microphone: microphone, notifications: SwitchableNotifications(allowed: notifications))
    }

    private func appState(microphone: Bool, notifications: SwitchableNotifications) async -> AppState {
        let resolver = DependencyContainer.forPreview(signedIn: true, microphoneAllowed: microphone)
        resolver.register(NotificationPermission.self, registration: .singleton) { notifications }
        let state = AppState(resolver)
        await state.refreshPermissions()
        return state
    }
}

/// Notifications that can be turned on, as if in the system's settings.
private actor SwitchableNotifications: NotificationPermission {
    private var allowed: Bool

    init(allowed: Bool) { self.allowed = allowed }

    func set(_ allowed: Bool) { self.allowed = allowed }

    func isAllowed() async -> Bool { allowed }
}
