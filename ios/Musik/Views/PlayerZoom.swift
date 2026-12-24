import SwiftUI

extension View {
    @ViewBuilder
    func musikPlayerZoom(tab: Int?, namespace: Namespace.ID?, destination: Bool = false) -> some View {
        if #available(iOS 18.0, *), let tab, let namespace {
            if destination {
                navigationTransition(.zoom(sourceID: tab, in: namespace))
            } else {
                matchedTransitionSource(id: tab, in: namespace)
            }
        } else {
            self
        }
    }
}
