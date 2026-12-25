#if os(iOS)
    import SwiftUI
    import Testing
    import TestSupport
    import UIKit

    @testable import AgentMonUI

    @MainActor
    @Suite(.serialized) final class KeyboardLiftedTests {
        @Observable fileprivate final class Lifts {
            var hasSidebar = false
            @ObservationIgnored var windows: CGFloat?
            @ObservationIgnored var sidebar: CGFloat?
        }

        private struct Screen: View {
            let lifts: Lifts

            var body: some View {
                ZStack {
                    KeyboardLifted { lift in
                        let _ = lifts.windows = lift
                        Color.clear
                    }
                    if lifts.hasSidebar {
                        KeyboardLifted { lift in
                            let _ = lifts.sidebar = lift
                            Color.clear
                        }
                    }
                }
                .ignoresSafeArea()
            }
        }

        private let lifts = Lifts()
        private let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 400, height: 800))

        deinit {
            MainActor.assumeIsolated {
                NotificationCenter.default.post(name: UIResponder.keyboardWillHideNotification, object: nil)
                window.isHidden = true
            }
        }

        private func showKeyboard(height: CGFloat) {
            let frame = CGRect(x: 0, y: 800 - height, width: 400, height: height)
            NotificationCenter.default.post(
                name: UIResponder.keyboardWillChangeFrameNotification, object: nil,
                userInfo: [
                    UIResponder.keyboardFrameEndUserInfoKey: frame, UIResponder.keyboardAnimationDurationUserInfoKey: 0.25,
                ])
        }

        @Test func aSidebarThatOpensLaterKnowsTheKeyboard() async throws {
            window.rootViewController = UIHostingController(rootView: Screen(lifts: lifts))
            window.isHidden = false
            try await eventually { self.lifts.windows == 0 }
            showKeyboard(height: 300)
            try await eventually { self.lifts.windows == 300 }
            lifts.hasSidebar = true
            try await eventually { self.lifts.sidebar == 300 }
        }

        @Test func aSidebarOutOfTheWindowHearsOfTheKeyboardOnceItIsBack() async throws {
            lifts.hasSidebar = true
            let sidebar = UIHostingController(rootView: Screen(lifts: lifts))
            let root = UIViewController()
            window.rootViewController = root
            window.isHidden = false
            sidebar.view.frame = window.bounds
            root.view.addSubview(sidebar.view)
            try await eventually { self.lifts.sidebar == 0 }
            sidebar.view.removeFromSuperview()
            showKeyboard(height: 300)
            root.view.addSubview(sidebar.view)
            try await eventually { self.lifts.sidebar == 300 }
        }

        @Test func aSidebarThatSlidesInFromBesideTheScreenKnowsTheKeyboard() async throws {
            lifts.hasSidebar = true
            let sidebar = UIHostingController(rootView: Screen(lifts: lifts))
            let root = UIViewController()
            window.rootViewController = root
            window.isHidden = false
            sidebar.view.frame = CGRect(x: -320, y: 0, width: 320, height: 800)
            root.view.addSubview(sidebar.view)
            try await eventually { self.lifts.sidebar == 0 }
            showKeyboard(height: 300)
            sidebar.view.frame.origin.x = 0
            try await eventually { self.lifts.sidebar == 300 }
        }
    }
#endif
