import SwiftDependencyInjection
import SwiftUI

/// Signed in: the Home, Sessions and Profile tabs.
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
                ProfileView(resolver)
            }
            .tabItem { Label("Profile", systemImage: "person.crop.circle.fill") }
        }
    }
}

#Preview {
    SignedInView(.forPreview())
}
