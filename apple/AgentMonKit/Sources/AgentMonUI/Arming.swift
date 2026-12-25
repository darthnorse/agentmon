import SwiftUI

extension View {
    /// Buttons work only while `armed` is what there is to press. Once one of these goes, the
    /// next one can move under the finger that pressed, so it takes a moment after each change.
    func arms<ID: Hashable & Sendable>(_ armed: Binding<[ID]?>, with ids: [ID], after delay: Duration) -> some View {
        task(id: ids) {
            armed.wrappedValue = nil
            try? await Task.sleep(for: delay)
            if !Task.isCancelled { armed.wrappedValue = ids }
        }
    }
}
