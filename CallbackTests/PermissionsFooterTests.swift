import Testing
@testable import Callback

/// The note under the Settings tab's Permissions section.
struct PermissionsFooterTests {
    @Test func saysHowToTurnTheMicrophoneBackOn() {
        let text = SettingsView.permissionsFooter(microphoneRefused: true, notificationsAllowed: true)

        #expect(text == SettingsView.microphoneRefusedText)
    }

    #if os(macOS)
    @Test func saysBothAreNeededWhenAllIsWellOnMac() {
        let text = SettingsView.permissionsFooter(microphoneRefused: false, notificationsAllowed: true)

        #expect(text == "Both are needed for calls to ring and work.")
    }

    @Test func saysHowToTurnNotificationsBackOnOnMac() {
        let text = SettingsView.permissionsFooter(microphoneRefused: false, notificationsAllowed: false)

        #expect(text == "Turn on notifications for Callback in System Settings.")
    }
    #else
    @Test func explainsNoNotificationPermissionIsNeededWhenAllIsWell() {
        let text = SettingsView.permissionsFooter(microphoneRefused: false, notificationsAllowed: true)

        #expect(text == "Calls ring through the system's call screen, so they need no notification permission.")
    }

    @Test func ignoresNotificationsOnIPhone() {
        let text = SettingsView.permissionsFooter(microphoneRefused: false, notificationsAllowed: false)

        #expect(text == "Calls ring through the system's call screen, so they need no notification permission.")
    }
    #endif
}
