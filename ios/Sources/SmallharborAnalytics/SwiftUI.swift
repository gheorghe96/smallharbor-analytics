#if canImport(SwiftUI)
import SwiftUI

public extension View {
    /// Records a screen view each time this view appears:
    /// `OnboardingPage1().trackScreen("onboarding_1")`
    func trackScreen(_ name: String, properties: AnalyticsProperties? = nil) -> some View {
        onAppear { Analytics.screen(name, properties) }
    }
}
#endif
