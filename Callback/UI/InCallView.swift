// The call screen: a full screen cover on iPhone, iPad and Vision Pro, and
// the call window on the Mac (MacCallView), where it also rings.
import SwiftDependencyInjection
import SwiftUI

/// While a call is on: who it's with, how long it's been, what's been said,
/// and mute, speaker (iPhone) and hang up. On the Mac, Answer and Decline
/// while it rings (CallKit does that on iPhone).
struct InCallView: View {
    @ObservedObject private var calls: CallManager

    init(_ resolver: DependencyContainer) {
        calls = resolver.resolveRequired()
    }

    var body: some View {
        VStack(spacing: 24) {
            header
                .padding(.top, Self.topPadding)
            transcript
            controls
                .padding(.bottom, 32)
        }
        .padding(.horizontal, 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            LinearGradient(colors: [Color(white: 0.16), .black], startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()
        )
        .environment(\.colorScheme, .dark)
    }

    #if os(macOS)
    private static let topPadding: CGFloat = 24
    private var ringing: Bool { calls.phase == .ringing }
    #else
    private static let topPadding: CGFloat = 48
    private var ringing: Bool { false }
    #endif

    private var header: some View {
        VStack(spacing: 8) {
            Image("mdi.home")
                .font(.system(size: 36))
                .foregroundStyle(.white)
                .frame(width: 80, height: 80)
                .background(Color.orange, in: Circle())
            Text(calls.activeCaller ?? "Home Assistant")
                .font(.title.bold())
                .foregroundStyle(.white)
            if let subject = calls.activeSubject {
                Text(subject)
                    .font(.headline)
                    .foregroundStyle(.white.opacity(0.8))
            }
            status
                .font(.title3.monospacedDigit())
                .foregroundStyle(.secondary)
            activityIndicator
                .frame(height: 32)
                .animation(.easeInOut(duration: 0.2), value: calls.activity)
        }
    }

    /// A microphone while Home Assistant listens; a spinner while it speaks.
    @ViewBuilder private var activityIndicator: some View {
        switch calls.activity {
        case .listening:
            Label(calls.muted ? "Listening, but you're muted" : "Listening",
                  image: calls.muted ? "mdi.microphone-off" : "mdi.microphone")
                .symbolEffect(.pulse, isActive: !calls.muted)
                .foregroundStyle(calls.muted ? .red : .green)
                .font(.headline)
                .transition(.opacity)
        case .speaking:
            HStack(spacing: 8) {
                ProgressView()
                    .tint(.orange)
                    .controlSize(.small)
                Text("Speaking")
                    .foregroundStyle(.orange)
            }
            .font(.headline)
            .accessibilityElement(children: .combine)
            .transition(.opacity)
        case .idle:
            Color.clear
        }
    }

    @ViewBuilder private var status: some View {
        if ringing {
            Text("Incoming call")
        } else if let connectedAt = calls.connectedAt {
            TimelineView(.periodic(from: connectedAt, by: 1)) { context in
                Text(Self.elapsed(from: connectedAt, to: context.date))
            }
        } else {
            Text("Connecting…")
        }
    }

    static func elapsed(from start: Date, to now: Date) -> String {
        let seconds = max(0, Int(now.timeIntervalSince(start)))
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(Array(calls.transcript.enumerated()), id: \.element.id) { index, line in
                        transcriptLine(line, speech: calls.speech?.lineIndex == index ? calls.speech : nil)
                            .id(line.id)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .overlay {
                if calls.transcript.isEmpty {
                    Text("What's said appears here.")
                        .foregroundStyle(.secondary)
                }
            }
            .onChange(of: calls.transcript.count) {
                guard let last = calls.transcript.last else { return }
                withAnimation { proxy.scrollTo(last.id, anchor: .bottom) }
            }
        }
        .frame(maxWidth: 480, maxHeight: .infinity)
    }

    /// Home Assistant on the left; what you said on the right, icon trailing.
    /// `speech` is set while this line is being read out.
    @ViewBuilder private func transcriptLine(_ line: CallManager.Line, speech: SpeechProgress?) -> some View {
        if line.role == "user" {
            HStack(alignment: .top, spacing: 10) {
                Spacer(minLength: 40)
                Text(line.text)
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.trailing)
                Image("mdi.account")
                    .foregroundStyle(.blue)
                    .frame(width: 20)
            }
        } else {
            HStack(alignment: .top, spacing: 10) {
                Image("mdi.home")
                    .foregroundStyle(.orange)
                    .frame(width: 20)
                VStack(alignment: .leading, spacing: 8) {
                    Text(line.text)
                        .foregroundStyle(.white)
                    if let speech {
                        TimelineView(.animation) { context in
                            ProgressView(value: speech.fraction(at: context.date))
                                .tint(.orange)
                        }
                        .accessibilityLabel("Reading out")
                        .transition(.opacity)
                    }
                }
                .animation(.easeInOut(duration: 0.2), value: speech == nil)
                Spacer(minLength: 40)
            }
        }
    }

    @ViewBuilder private var controls: some View {
        if ringing {
            HStack(spacing: 64) {
                roundButton("Decline", icon: "mdi.phone-hangup", colour: .red) { calls.endActiveCall() }
                #if os(macOS)
                roundButton("Answer", icon: "mdi.phone", colour: .green) { calls.answer() }
                #endif
            }
        } else {
            callControls
        }
    }

    /// A large round button with its name underneath.
    private func roundButton(_ title: String, icon: String, colour: Color,
                             action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 8) {
                Image(icon)
                    .font(.system(size: 32, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 76, height: 76)
                    .background(colour, in: Circle())
                Text(title)
                    .font(.footnote)
                    .foregroundStyle(.white)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }

    private var callControls: some View {
        VStack(spacing: 32) {
            HStack(spacing: 40) {
                toggleButton("Mute", icon: "mdi.microphone-off", isOn: calls.muted) {
                    calls.setMuted(!calls.muted)
                }
                if calls.canUseSpeaker {
                    toggleButton("Speaker", icon: "mdi.volume-high", isOn: calls.speakerOn) {
                        calls.setSpeaker(!calls.speakerOn)
                    }
                }
            }
            Button {
                calls.endActiveCall()
            } label: {
                Image("mdi.phone-hangup")
                    .font(.system(size: 32, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 76, height: 76)
                    .background(Color.red, in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Hang up")
        }
    }

    /// A round button that turns white while on, like the Phone app's.
    private func toggleButton(_ title: String, icon: String, isOn: Bool,
                              action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 8) {
                Image(icon)
                    .font(.system(size: 26, weight: .medium))
                    .foregroundStyle(isOn ? Color.black : Color.white)
                    .frame(width: 76, height: 76)
                    .background(isOn ? Color.white : Color.white.opacity(0.18), in: Circle())
                Text(title)
                    .font(.footnote)
                    .foregroundStyle(.white)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

#Preview("Connecting") {
    let resolver = DependencyContainer.forPreview()
    resolver.resolveRequired(CallManager.self).showForPreview(caller: "Home Assistant")
    return InCallView(resolver)
}

#Preview("Listening") {
    let resolver = DependencyContainer.forPreview()
    resolver.resolveRequired(CallManager.self).showForPreview(
        caller: "Home Assistant",
        transcript: CallManager.Line.previewTranscript,
        connectedAt: Date().addingTimeInterval(-83),
        speakerOn: true,
        activity: .listening
    )
    return InCallView(resolver)
}

#Preview("Speaking") {
    let resolver = DependencyContainer.forPreview()
    resolver.resolveRequired(CallManager.self).showForPreview(
        caller: "Home Assistant",
        transcript: CallManager.Line.previewTranscript,
        connectedAt: Date().addingTimeInterval(-83),
        activity: .speaking,
        speech: SpeechProgress(lineIndex: 2, startedAt: Date().addingTimeInterval(-1), seconds: 2.5, complete: true)
    )
    return InCallView(resolver)
}

#if os(macOS)
#Preview("Ringing") {
    let resolver = DependencyContainer.forPreview()
    resolver.resolveRequired(CallManager.self).showForPreview(caller: "Front door", phase: .ringing)
    return InCallView(resolver).frame(width: 380, height: 640)
}
#endif
