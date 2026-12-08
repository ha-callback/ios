import Foundation
import Testing
@testable import Callback

/// LoginViewModel warns before logging in over http.
@MainActor
struct InsecureLoginTests {
    @Test func httpsServerOpensLoginPageWithoutWarning() async {
        let sheet = LoginSheet()
        let model = makeLogin("ha.local:8123", server: ScriptedLoginService())
        await model.signIn(authenticate: sheet.authenticate)
        #expect(model.insecureServer == nil)
        #expect(sheet.shown.map(\.baseURL.scheme) == ["https"])
    }

    @Test func httpOnlyServerAsksFirst() async {
        let model = makeLogin("192.168.2.6:8123", server: ScriptedLoginService.httpOnly())
        await model.signIn(authenticate: LoginSheet().authenticate)
        #expect(model.insecureServer?.absoluteString == "http://192.168.2.6:8123")
    }

    @Test func httpOnlyServerDoesNotOpenLoginPageBeforeAnswer() async {
        let sheet = LoginSheet()
        let model = makeLogin("192.168.2.6:8123", server: ScriptedLoginService.httpOnly())
        await model.signIn(authenticate: sheet.authenticate)
        #expect(sheet.shown.isEmpty)
    }

    @Test func typedHttpAsksFirst() async {
        let model = makeLogin("http://ha.local:8123", server: ScriptedLoginService())
        await model.signIn(authenticate: LoginSheet().authenticate)
        #expect(model.insecureServer?.absoluteString == "http://ha.local:8123")
    }

    @Test func continueWithHttpOpensLoginPage() async throws {
        let sheet = LoginSheet()
        let model = makeLogin("192.168.2.6:8123", server: ScriptedLoginService.httpOnly())
        await model.signIn(authenticate: sheet.authenticate)
        let url = try #require(model.insecureServer)
        await model.continueInsecure(at: url)
        #expect(sheet.shown.map(\.baseURL.absoluteString) == ["http://192.168.2.6:8123"])
    }

    /// The alert clears `insecureServer` as it closes, before its button runs.
    @Test func continueWithHttpWorksAfterAlertCloses() async throws {
        let sheet = LoginSheet()
        let model = makeLogin("192.168.2.6:8123", server: ScriptedLoginService.httpOnly())
        await model.signIn(authenticate: sheet.authenticate)
        let url = try #require(model.insecureServer)
        model.insecureServer = nil
        await model.continueInsecure(at: url)
        #expect(sheet.shown.count == 1)
    }

    @Test func cancelDoesNotOpenLoginPage() async throws {
        let sheet = LoginSheet()
        let model = makeLogin("192.168.2.6:8123", server: ScriptedLoginService.httpOnly())
        await model.signIn(authenticate: sheet.authenticate)
        let url = try #require(model.insecureServer)
        model.cancelInsecure()
        await model.continueInsecure(at: url)
        #expect(sheet.shown.isEmpty)
    }

    @Test func warningNamesTheHost() {
        let text = LoginViewModel.insecureWarning(for: URL(string: "http://192.168.2.6:8123")!)
        #expect(text.hasPrefix("192.168.2.6 only answers over http"))
    }
}
