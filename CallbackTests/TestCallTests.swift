import Foundation
import SwiftDependencyInjection
import Testing
@testable import Callback

/// "Ring me in 30 seconds" on a home's page.
@MainActor
struct TestCallTests {
    @Test func asksHomeAssistantToWaitThirtySeconds() async {
        let asked = Asked()
        let state = appState(clients: TestCallClients(asked: asked))

        _ = await state.scheduleTestCall(Home.preview.id)

        #expect(await asked.delays == [30])
    }

    @Test func asksTheHomeThatWasTapped() async {
        let asked = Asked()
        let state = appState(clients: TestCallClients(asked: asked))

        _ = await state.scheduleTestCall(Home.previewBeach.id)

        #expect(await asked.homes == [Home.previewBeach.id])
    }

    @Test func noErrorWhenHomeAssistantAgrees() async {
        let state = appState(clients: TestCallClients(asked: Asked()))

        #expect(await state.scheduleTestCall(Home.preview.id) == nil)
    }

    @Test func showsHomeAssistantsReasonWhenItRefuses() async {
        let refusal = HTTPError(status: 403, message: "Not your device")
        let state = appState(clients: TestCallClients(asked: Asked(), failure: refusal))

        #expect(await state.scheduleTestCall(Home.preview.id) == "Not your device")
    }

    @Test func showsOtherErrorsToo() async {
        let state = appState(clients: TestCallClients(asked: Asked(), failure: URLError(.notConnectedToInternet)))

        #expect(await state.scheduleTestCall(Home.preview.id) == URLError(.notConnectedToInternet).localizedDescription)
    }

    private func appState(clients: TestCallClients) -> AppState {
        let resolver = DependencyContainer.forPreview(signedIn: true, homes: [.preview, .previewBeach])
        resolver.register(HomeClients.self, registration: .singleton) { clients }
        return AppState(resolver)
    }
}

/// What the app asked Home Assistant for.
private actor Asked {
    private(set) var delays: [Int] = []
    private(set) var homes: [String] = []

    func record(home: String, delay: Int) {
        homes.append(home)
        delays.append(delay)
    }
}

private struct TestCallClients: HomeClients {
    let asked: Asked
    var failure: (any Error & Sendable)?

    func client(for homeID: String) -> HomeAssistantClient {
        TestCallClient(home: homeID, asked: asked, failure: failure)
    }
}

private struct TestCallClient: HomeAssistantClient {
    let home: String
    let asked: Asked
    let failure: (any Error & Sendable)?

    func scheduleTestCall(delay: Int) async throws {
        if let failure { throw failure }
        await asked.record(home: home, delay: delay)
    }

    func register(voipToken: String?) async throws -> DeviceRegistration { DeviceRegistration() }
    func update(name: String?, entityID: String?) async throws -> DeviceUpdate { DeviceUpdate(name: home) }
    func unregister() async {}
    func startCall() async throws -> String { home }
    func decline(callID: String, reason: String) async {}
    func callSocketRequest(callID: String) async throws -> URLRequest { throw URLError(.badURL) }
    func resolve(_ path: String) async throws -> (URL, String) { throw URLError(.badURL) }
    func hasCall(_ callID: String) async -> Bool { false }
}
