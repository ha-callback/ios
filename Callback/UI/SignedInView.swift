import SwiftDependencyInjection
import SwiftUI

/// Signed in: the Home, Sessions and Settings tabs.
struct SignedInView: View {
    private let resolver: DependencyContainer

    init(_ resolver: DependencyContainer) {
        self.resolver = resolver
    }

    var body: some View {
        TabView {
            NavigationStack {
                HomeView(resolver)
            }
            .tabItem { Label("Home", systemImage: "house.fill") }

            NavigationStack {
                SessionsView(resolver)
            }
            .tabItem { Label("Sessions", systemImage: "clock.fill") }

            NavigationStack {
                SettingsView(resolver)
            }
            .tabItem { Label("Settings", systemImage: "gearshape.fill") }
        }
    }
}

#Preview {
    SignedInView(.forPreview())
}
