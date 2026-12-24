import SwiftUI
import UIKit

extension Notification.Name {
    /// The tab you are already on was tapped (object: tab index).
    static let tabReselected = Notification.Name("musik.tabReselected")
    /// Already at the root of that tab: scroll its list back to the top (object: tab index).
    static let tabScrollToTop = Notification.Name("musik.tabScrollToTop")
}

/// Observe selection through the owning controller so the system determines which tab was hit.
struct TabReselectObserver: UIViewRepresentable {
    func makeUIView(context: Context) -> Probe { Probe(frame: .zero) }
    func updateUIView(_ uiView: Probe, context: Context) { uiView.scheduleAttach() }
    static func dismantleUIView(_ uiView: Probe, coordinator: ()) { uiView.detach() }

    final class Probe: UIView {
        private weak var controller: UITabBarController?
        private let observer = SelectionDelegate()
        private var attachTask: Task<Void, Never>?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window == nil { detach() } else { scheduleAttach() }
        }

        func scheduleAttach() {
            guard window != nil, attachTask == nil, controller?.delegate !== observer else { return }
            attachTask = Task { @MainActor [weak self] in
                for _ in 0..<10 {
                    guard !Task.isCancelled, let self, self.window != nil else { return }
                    if let target = self.owningTabController() {
                        self.attach(to: target)
                        self.attachTask = nil
                        return
                    }
                    do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
                }
                self?.attachTask = nil
            }
        }

        private func owningTabController() -> UITabBarController? {
            var responder: UIResponder? = next
            while let current = responder {
                if let host = current as? UIViewController {
                    return (host as? UITabBarController) ?? host.tabBarController ?? Self.findTab(in: host)
                }
                responder = current.next
            }
            return nil
        }

        private static func findTab(in parent: UIViewController) -> UITabBarController? {
            if let tabs = parent as? UITabBarController { return tabs }
            return parent.children.lazy.compactMap { findTab(in: $0) }.first
        }

        private func attach(to target: UITabBarController) {
            guard target.delegate !== observer else { return }
            restoreDelegate()
            observer.forwarded = target.delegate
            controller = target
            target.delegate = observer
        }

        private func restoreDelegate() {
            if controller?.delegate === observer { controller?.delegate = observer.forwarded }
            controller = nil
            observer.forwarded = nil
        }

        func detach() {
            attachTask?.cancel()
            attachTask = nil
            restoreDelegate()
        }
    }

    private final class SelectionDelegate: DelegateForwarder, UITabBarControllerDelegate {
        private var repeated: Int?

        func tabBarController(_ tabs: UITabBarController, shouldSelect viewController: UIViewController) -> Bool {
            let allowed = forwarded?.tabBarController?(tabs, shouldSelect: viewController) ?? true
            repeated = allowed && tabs.selectedViewController === viewController
                ? tabs.viewControllers?.firstIndex(where: { $0 === viewController }) : nil
            return allowed
        }

        func tabBarController(_ tabs: UITabBarController, didSelect viewController: UIViewController) {
            let previous = repeated
            repeated = nil
            forwarded?.tabBarController?(tabs, didSelect: viewController)
            if #available(iOS 18.0, *), !tabs.tabs.isEmpty,
               responds(to: #selector(UITabBarControllerDelegate.tabBarController(_:didSelectTab:previousTab:))) { return }
            if let previous, tabs.viewControllers?.firstIndex(where: { $0 === viewController }) == previous {
                NotificationCenter.default.post(name: .tabReselected, object: previous)
            }
        }

        @available(iOS 18.0, *)
        func tabBarController(_ tabs: UITabBarController, didSelectTab selectedTab: UITab, previousTab: UITab?) {
            forwarded?.tabBarController?(tabs, didSelectTab: selectedTab, previousTab: previousTab)
            if let previousTab, previousTab === selectedTab,
               let index = tabs.tabs.firstIndex(where: { $0 === selectedTab }) {
                NotificationCenter.default.post(name: .tabReselected, object: index)
            }
        }

    }

    private class DelegateForwarder: NSObject {
        weak var forwarded: UITabBarControllerDelegate?

        override func responds(to selector: Selector!) -> Bool {
            if #available(iOS 18.0, *),
               selector == #selector(UITabBarControllerDelegate.tabBarController(_:didSelectTab:previousTab:)) {
                // A SwiftUI delegate that implements only the view-controller API still owns that path.
                return forwarded?.responds(to: selector) == true ||
                    forwarded?.responds(to: #selector(UITabBarControllerDelegate.tabBarController(_:didSelect:))) != true
            }
            return super.responds(to: selector) || forwarded?.responds(to: selector) == true
        }

        override func forwardingTarget(for selector: Selector!) -> Any? {
            if forwarded?.responds(to: selector) == true { return forwarded }
            return super.forwardingTarget(for: selector)
        }
    }
}

/// A list that jumps back to its top when its tab is tapped again at the root.
/// It rebuilds the list view only; the screen's own state (search text, segment) stays.
private struct ResetScrollOnReselect: ViewModifier {
    let tab: Int
    @State private var token = 0

    func body(content: Content) -> some View {
        content
            .id(token)
            .onReceive(NotificationCenter.default.publisher(for: .tabScrollToTop)) { note in
                if note.object as? Int == tab { token += 1 }
            }
    }
}

extension View {
    func resetScrollOnReselect(tab: Int) -> some View { modifier(ResetScrollOnReselect(tab: tab)) }
}
