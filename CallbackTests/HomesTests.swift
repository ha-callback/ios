import Foundation
import SwiftDependencyInjection
import Testing
@testable import Callback

/// Several homes: adding, choosing, renaming and signing out.
@MainActor
struct HomesTests {
    private func state(homes: [Home] = []) async -> AppState {
        let resolver = DependencyContainer.forPreview(signedIn: !homes.isEmpty, homes: homes)
        let state = AppState(resolver)
        await state.register()
        return state
    }

    @Test func signingInAddsAHomeAndSelectsTheFirst() async {
        let state = await state()
        #expect(!state.isSignedIn)

        var first = HASession.preview
        first.baseURL = URL(string: "https://one.example.com")!
        await state.signedIn(first)
        var second = HASession.preview
        second.baseURL = URL(string: "https://two.example.com")!
        await state.signedIn(second)

        #expect(state.homes.count == 2)
        #expect(state.selectedHome?.session.baseURL == first.baseURL)
        // Registration filled in what Home Assistant said about itself.
        #expect(state.homes[0].entityID == "assist_satellite.preview_iphone")
        #expect(state.status(of: state.homes[0]).text == "Ready to receive calls" ||
                state.status(of: state.homes[0]).text == "Registered, waiting for push token")
    }

    @Test func signingInAgainToTheSameAddressKeepsOneHome() async {
        let state = await state(homes: [.preview])
        await state.signedIn(.preview)
        #expect(state.homes.count == 1)
    }

    @Test func entityIDMustBeAnAssistSatellite() async {
        let state = await state(homes: [.preview])
        let error = await state.setEntityID(Home.preview.id, to: "light.kitchen")
        #expect(error != nil)
        #expect(await state.setEntityID(Home.preview.id, to: "assist_satellite.Kitchen") == nil)
        #expect(state.homes[0].entityID == "assist_satellite.kitchen")
    }

    @Test func renameIsSavedForThatHomeOnly() async {
        let state = await state(homes: [.preview, .previewBeach])
        _ = await state.rename(Home.previewBeach.id, to: "  Beach iPad ")
        #expect(state.homes.first { $0.id == Home.previewBeach.id }?.deviceName == "Beach iPad")
        #expect(state.homes.first { $0.id == Home.preview.id }?.deviceName == "Preview iPhone")
    }

    @Test func signingOutOfTheSelectedHomeSelectsAnother() async {
        let state = await state(homes: [.preview, .previewBeach])
        state.selectedHomeID = Home.previewBeach.id
        await state.remove(Home.previewBeach.id)
        #expect(state.homes.map(\.id) == [Home.preview.id])
        #expect(state.selectedHome?.id == Home.preview.id)
    }

    @Test func callDisplayName() {
        #expect(CallDisplay.name(caller: "Sunny Villa", subject: "Question") == "Sunny Villa · Question")
        #expect(CallDisplay.name(caller: "Sunny Villa", subject: nil) == "Sunny Villa")
        #expect(CallDisplay.name(caller: "Sunny Villa", subject: "") == "Sunny Villa")
    }
}

/// A home's client that knows one call, and says which home it is.
private struct KnowsCall: HomeAssistantClient {
    let home: String
    let call: String
    func register(voipToken: String?) async throws -> DeviceRegistration { DeviceRegistration() }
    func update(name: String?, entityID: String?) async throws -> DeviceUpdate { DeviceUpdate(name: home) }
    func unregister() async {}
    func startCall() async throws -> String { home }
    func scheduleTestCall(delay: Int) async throws {}
    func decline(callID: String, reason: String) async {}
    func callSocketRequest(callID: String) async throws -> URLRequest { throw URLError(.badURL) }
    func resolve(_ path: String) async throws -> (URL, String) { throw URLError(.badURL) }
    func hasCall(_ callID: String) async -> Bool { callID == call }
}

private struct Clients: HomeClients {
    /// Which home has which call.
    let calls: [String: String]
    func client(for homeID: String) -> HomeAssistantClient {
        KnowsCall(home: homeID, call: calls[homeID] ?? "")
    }
}

/// Which home an incoming call is from.
struct IncomingCallTests {
    private let homes = InMemorySessionStore(homes: [.preview, .previewBeach])
    private let clients = Clients(calls: [Home.preview.id: "c1", Home.previewBeach.id: "c2"])

    private func home(for homeID: String?, call: String) async throws -> String {
        let client = IncomingCallClient(
            homeID: homeID, callID: call, clients: clients, sessions: homes, log: InMemoryDebugLog()
        )
        return try await client.startCall()  // KnowsCall answers with its home
    }

    @Test func pushNamesTheHome() async throws {
        #expect(try await home(for: "beach-instance", call: "anything") == Home.previewBeach.id)
    }

    @Test func pushWithoutAHomeFindsTheOneWithTheCall() async throws {
        #expect(try await home(for: nil, call: "c2") == Home.previewBeach.id)
        #expect(try await home(for: "unknown-instance", call: "c1") == Home.preview.id)
    }

    @Test func noHomeHasTheCall() async {
        await #expect(throws: HTTPError.self) { try await home(for: nil, call: "nope") }
    }
}
