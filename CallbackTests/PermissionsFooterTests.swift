import Testing
@testable import Callback

/// The note under the Settings tab's Permissions section (iPhone build).
struct PermissionsFooterTests {
    @Test func explainsNoNotificationPermissionIsNeededWhenAllIsWell() {
        let text = SettingsView.permissionsFooter(microphoneRefused: false, notificationsAllowed: true)

        #expect(text == "Calls ring through the system's call screen, so they need no notification permission.")
    }

    @Test func saysHowToTurnTheMicrophoneBackOn() {
        let text = SettingsView.permissionsFooter(microphoneRefused: true, notificationsAllowed: true)

        #expect(text == SettingsView.microphoneRefusedText)
    }

    @Test func ignoresNotificationsOnIPhone() {
        let text = SettingsView.permissionsFooter(microphoneRefused: false, notificationsAllowed: false)

        #expect(text == "Calls ring through the system's call screen, so they need no notification permission.")
    }
}
