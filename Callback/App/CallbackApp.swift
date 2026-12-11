import SwiftDependencyInjection
import SwiftUI

#if os(macOS)
import AppKit
import UserNotifications

final class AppDelegate: NSObject, NSApplicationDelegate {
    /// The app's dependencies, for its whole lifetime.
    let resolver = DependencyContainer.forCurrentProcess()

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard !DependencyContainer.isRunningForPreviews else { return }
        CrashReporting.start(log: resolver.resolveRequired())
        MainActor.assumeIsolated {
            RemoteFlags.start(status: resolver.resolveRequired(), log: resolver.resolveRequired())
        }
        let calls: CallManager = resolver.resolveRequired()
        // Record every call from launch, including ones answered while the
        // app has no window.
        _ = resolver.resolveRequired(CallHistory.self)
        // Must be set before the app finishes launching for a notification
        // action (Answer) that launched the app to be delivered.
        UNUserNotificationCenter.current().delegate = calls
        calls.registerCategories()
        resolver.resolveRequired(PushManager.self).start()
    }

    func application(_ application: NSApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        resolver.resolveRequired(PushManager.self).didRegister(deviceToken: deviceToken)
    }

    func application(_ application: NSApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        resolver.resolveRequired(PushManager.self).didFailToRegister(error)
    }
}
#else
import UIKit

final class AppDelegate: NSObject, UIApplicationDelegate {
    /// The app's dependencies, for its whole lifetime.
    let resolver = DependencyContainer.forCurrentProcess()

    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        guard !DependencyContainer.isRunningForPreviews else { return true }
        CrashReporting.start(log: resolver.resolveRequired())
        MainActor.assumeIsolated {
            RemoteFlags.start(status: resolver.resolveRequired(), log: resolver.resolveRequired())
        }
        // Record every call from launch, including ones answered from the
        // lock screen while the app has no window.
        _ = resolver.resolveRequired(CallHistory.self)
        // Both must exist before a VoIP push is delivered to a relaunched app
        // (the push manager hands every VoIP push to the call manager).
        resolver.resolveRequired(PushManager.self).start()
        return true
    }
}
#endif

@main
struct CallbackApp: App {
    #if os(macOS)
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    #else
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    #endif

    var body: some Scene {
        WindowGroup(id: MainWindowID.value) {
            RootView(delegate.resolver)
                #if os(macOS)
                .frame(minWidth: 420, minHeight: 520)
                #endif
        }
        #if os(macOS)
        .defaultSize(width: 460, height: 640)
        #endif

        #if os(macOS)
        // Native Mac call window (macOS has no CallKit call screen).
        Window("Call", id: CallWindowID.value) {
            MacCallView(delegate.resolver)
        }
        .windowResizability(.contentSize)
        .defaultPosition(.topTrailing)
        #endif
    }
}

enum MainWindowID {
    static let value = "main"
}

#if os(macOS)
enum CallWindowID {
    static let value = "call"
}
#endif
