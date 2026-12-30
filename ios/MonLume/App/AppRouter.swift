import SwiftUI
import Observation

enum AppTab: Hashable { case home, cards, wealth, plan, ai }

/// Owns tab selection only. Each tab keeps its own NavigationStack, so switching tabs never resets another tab's path.
@Observable
final class AppRouter {
    var tab: AppTab = .home
}
