import SwiftUI

@main
struct WatchPTTApp: App {
    @State private var model = PhoneAppModel()

    var body: some Scene {
        WindowGroup {
            Group {
                switch model.phase {
                case .onboarding:
                    OnboardingView()
                case .signedIn:
                    HomeView()
                }
            }
            .environment(model)
        }
    }
}

/// Formatting helpers for server timestamps (milliseconds since 1970).
enum Timestamp {
    static func date(_ milliseconds: Int64) -> Date {
        Date(timeIntervalSince1970: TimeInterval(milliseconds) / 1_000)
    }

    static func text(_ milliseconds: Int64) -> String {
        date(milliseconds).formatted(date: .abbreviated, time: .shortened)
    }
}
