import Foundation
import Observation

/// «Настройка после регистрации» (Android `settings.setupPending`): set right before
/// `auth.register`, cleared when the setup screens (friends from contacts, notifications) are
/// done or skipped. Kept in UserDefaults so a killed app shows the setup on the next launch.
///
/// It outlives `AuthFlow` (AppModel replaces the flow once signed in), hence a shared instance.
@MainActor
@Observable
final class OnboardingState {
    static let shared = OnboardingState()

    private static let key = "cordice.setupPending"

    private(set) var pending = UserDefaults.standard.bool(forKey: OnboardingState.key)

    private init() {}

    func begin() {
        pending = true
        UserDefaults.standard.set(true, forKey: Self.key)
    }

    func finish() {
        pending = false
        UserDefaults.standard.set(false, forKey: Self.key)
    }
}
