import SwiftUI

extension Binding where Value == Bool {
    /// An `isPresented` binding for a presentation whose state lives in a view
    /// model or coordinator. It reads `isPresented` on demand and runs
    /// `onDismiss` when SwiftUI sets it to `false`; setting `true` does nothing,
    /// because the owner decides when something is presented.
    static func presented(
        when isPresented: @escaping @MainActor @Sendable () -> Bool,
        onDismiss: @escaping @MainActor @Sendable () -> Void
    ) -> Binding<Bool> {
        Binding<Bool>(
            get: { isPresented() },
            set: { newValue in
                if !newValue { onDismiss() }
            }
        )
    }
}

extension Binding {
    /// The `item:` counterpart of `presented(when:onDismiss:)`: it reads the
    /// owner's current item and runs `onDismiss` when SwiftUI clears it. Setting
    /// a non-nil item does nothing.
    static func presentedItem<Item: Sendable>(
        _ item: @escaping @MainActor @Sendable () -> Item?,
        onDismiss: @escaping @MainActor @Sendable () -> Void
    ) -> Binding<Item?> where Value == Item? {
        Binding<Item?>(
            get: { item() },
            set: { newValue in
                if newValue == nil { onDismiss() }
            }
        )
    }
}
