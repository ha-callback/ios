import Foundation
import Testing
@testable import Callback

/// AppState.findServer: the first candidate that answers wins.
@MainActor
struct FindServerTests {
    private let both = LoginAPI.candidates("ha.local:8123")

    @Test func usesHttpsWhenItAnswers() async throws {
        let server = ScriptedLoginService()
        let found = try await makeState(login: server).findServer(both)
        #expect(found.scheme == "https")
    }

    @Test func doesNotTryHttpWhenHttpsAnswers() async throws {
        let server = ScriptedLoginService()
        _ = try await makeState(login: server).findServer(both)
        #expect(await server.checked.map(\.scheme) == ["https"])
    }

    @Test func fallsBackToHttpWhenHttpsCantConnect() async throws {
        let found = try await makeState(login: ScriptedLoginService.httpOnly()).findServer(both)
        #expect(found.scheme == "http")
    }

    @Test func stopsAtAnHTTPErrorWithoutTryingHttp() async {
        let server = ScriptedLoginService(failures: ["https": HTTPError(status: 404, message: "Not found")])
        await #expect(throws: HTTPError.self) {
            try await makeState(login: server).findServer(both)
        }
        #expect(await server.checked.map(\.scheme) == ["https"])
    }

    @Test func throwsTheLastNetworkErrorWhenNothingAnswers() async {
        let server = ScriptedLoginService(failures: [
            "https": URLError(.secureConnectionFailed),
            "http": URLError(.cannotConnectToHost),
        ])
        await #expect(throws: URLError(.cannotConnectToHost)) {
            try await makeState(login: server).findServer(both)
        }
    }
}
