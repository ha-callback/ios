import SwiftDependencyInjection
import SwiftUI

/// The Home tab: one big button to call Home Assistant (or hang up).
struct HomeView: View {
    @ObservedObject private var state: AppState
    @ObservedObject private var calls: CallManager
    @ObservedObject private var status: ServiceStatus

    init(_ resolver: DependencyContainer) {
        state = resolver.resolveRequired()
        calls = resolver.resolveRequired()
        status = resolver.resolveRequired()
    }

    var body: some View {
        GeometryReader { screen in
            ScrollView {
                VStack(spacing: 32) {
                    if status.relayOutage { OutageBanner() }
                    callButton
                    Text(caption)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 360)
                }
                .padding(24)
                // Centred on the screen; scrolls if it doesn't fit.
                .frame(maxWidth: .infinity, minHeight: screen.size.height)
            }
        }
        .alert("Couldn't start the call", isPresented: Binding(
            get: { calls.callError != nil }, set: { if !$0 { calls.callError = nil } }
        )) {
            Button("OK") { calls.callError = nil }
        } message: { Text(calls.callError ?? "") }
    }

    private var onCall: Bool { calls.activeCaller != nil }

    private var callButton: some View {
        Button {
            if onCall {
                calls.endActiveCall()
            } else {
                Task {
                    if !state.microphoneAllowed { await state.requestMicrophone() }
                    calls.startCallToHomeAssistant()
                }
            }
        } label: {
            VStack(spacing: 12) {
                Image(onCall ? "mdi.phone-hangup" : "mdi.phone")
                    .font(.system(size: 64, weight: .semibold))
                Text(onCall ? "Hang up" : "Call home")
                    .font(.title2.bold())
            }
            .foregroundStyle(.white)
            .frame(width: 220, height: 220)
            .background(onCall ? Color.red : Color.green, in: Circle())
            .shadow(color: (onCall ? Color.red : Color.green).opacity(0.35), radius: 16, y: 8)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(onCall ? "Hang up" : "Call home")
        .animation(.default, value: onCall)
    }

    private var caption: String {
        if let caller = calls.activeCaller {
            return "On a call with \(caller). What's said appears in Calls."
        }
        return "Talk to your Home Assistant's assistant. Ask anything it can do, like \"How many lights are on?\" The call stays open until you hang up or stay quiet."
    }
}

/// The relay outage message, at the top of Home.
struct OutageBanner: View {
    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 4) {
                Text(ServiceStatus.outageTitle).font(.headline)
                Text(ServiceStatus.outageMessage).font(.callout)
            }
        } icon: {
            Image("mdi.alert")
                .foregroundStyle(.orange)
        }
        .frame(maxWidth: 360, alignment: .leading)
        .padding(16)
        .background(.orange.opacity(0.15), in: RoundedRectangle(cornerRadius: 14))
        .accessibilityElement(children: .combine)
    }
}

#Preview("Relay outage") {
    NavigationStack {
        HomeView(.forPreview(relayOutage: true))
    }
}

#Preview("Home") {
    NavigationStack {
        HomeView(.forPreview())
    }
}

#Preview("On a call") {
    let resolver = DependencyContainer.forPreview()
    resolver.resolveRequired(CallManager.self).showForPreview(caller: "Home Assistant")
    return NavigationStack {
        HomeView(resolver)
    }
}
