#if os(macOS)
import SwiftDependencyInjection
import SwiftUI

/// The Mac's call window: the same call screen as on iPhone (InCallView),
/// ringing included. It closes itself when the call ends.
struct MacCallView: View {
    private let resolver: DependencyContainer
    @ObservedObject private var calls: CallManager
    @Environment(\.dismissWindow) private var dismissWindow
    @Environment(\.openWindow) private var openWindow

    init(_ resolver: DependencyContainer) {
        self.resolver = resolver
        calls = resolver.resolveRequired()
    }

    var body: some View {
        InCallView(resolver)
            .frame(width: 380, height: 640)
            // Stays above other windows for the whole call. (SwiftUI's
            // windowLevel needs macOS 15; the app supports 14.)
            .background(FloatingWindow())
            .onChange(of: calls.phase == nil) { _, ended in
                if ended { dismissWindow(id: CallWindowID.value) }
            }
            .onAppear {
                // macOS reopens windows from the last session at launch,
                // this one included, with no call on. Close it, and open the
                // main window if nothing else is showing.
                guard calls.phase == nil else { return }
                DispatchQueue.main.async {
                    let mainShowing = NSApp.windows.contains { $0.isVisible && $0.level == .normal && $0.canBecomeMain }
                    if !mainShowing { openWindow(id: MainWindowID.value) }
                    dismissWindow(id: CallWindowID.value)
                }
            }
    }
}

/// Raises the window it's in above normal windows.
private struct FloatingWindow: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { Raiser() }
    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class Raiser: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            window?.level = .floating
        }
    }
}

#Preview("Ringing") {
    let resolver = DependencyContainer.forPreview()
    resolver.resolveRequired(CallManager.self).showForPreview(caller: "Home Assistant", phase: .ringing)
    return MacCallView(resolver)
}

#Preview("On a call") {
    let resolver = DependencyContainer.forPreview()
    resolver.resolveRequired(CallManager.self).showForPreview(
        caller: "Home Assistant",
        phase: .active,
        transcript: CallManager.Line.previewTranscript,
        connectedAt: Date().addingTimeInterval(-83),
        activity: .listening
    )
    return MacCallView(resolver)
}
#endif
