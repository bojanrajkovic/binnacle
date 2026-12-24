#if os(macOS)
import KubeKit
import SwiftUI

extension ResourceTable.Column {
    /// Returns the column's visibility when the user hasn't shown or hidden it.
    func defaultVisibility(wide: Bool) -> Visibility {
        isWide && !wide ? .hidden : .visible
    }
}

extension TableColumnCustomization<ResourceTable.Row> {
    /// Returns the layout without the saved choice for any column that the latest change set back
    /// to its default visibility.
    ///
    /// SwiftUI saves every click in the header's context menu as a choice. If you show Node and
    /// then hide it with wide mode off, SwiftUI saves Node as hidden. Without this function, Node
    /// would stay hidden in wide mode too. A choice from an earlier change stays, even if it
    /// matches the current mode's default.
    func forgettingDefaults(since old: Self, columns: [ResourceTable.Column], wide: Bool) -> Self {
        var layout = self
        for column in columns {
            let visibility = self[visibility: column.name]
            if visibility != old[visibility: column.name], visibility == column.defaultVisibility(wide: wide) {
                layout[visibility: column.name] = .automatic
            }
        }
        return layout
    }
}
#endif
