import BinnacleUI
import KubeKit
import StateKit
import SwiftUI

/// The path from the type the user started from to the table on screen, such as
/// `Deployments › checkout-api › Pods`. Clicking a type in the path returns to that type's table.
struct ScopeBar: View {
    let model: WindowModel

    var body: some View {
        HStack(spacing: 6) {
            ForEach(Array(model.scopes.enumerated()), id: \.offset) { depth, scope in
                Button(scope.parentType.title) { Task { await model.leaveScopes(keeping: depth) } }
                    #if os(macOS)
                    .buttonStyle(.link)
                    #endif
                separator
                Text(scope.origin.name)
                    .strikethrough(scope.originDeleted)
                    .foregroundStyle(scope.originDeleted ? .secondary : .primary)
                    .help(scope.originDeleted ? "\(scope.origin.title) was deleted." : scope.origin.title)
                separator
            }
            Text(model.currentType?.title ?? "").fontWeight(.semibold)
            Spacer()
        }
        .font(.callout)
        .lineLimit(1)
        .truncationMode(.middle)
        .padding(.horizontal, Theme.pagePadding)
        .padding(.vertical, Theme.rowSpacing)
    }

    private var separator: some View {
        Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).foregroundStyle(.tertiary)
    }
}

extension WindowModel {
    /// Returns a message that explains why a type's table has no rows.
    func emptyReason(_ type: ResourceType) -> String {
        if !labelChips.isEmpty { return "No object has the labels in the filter." }
        if let scope = scopes.last {
            switch scope.entry {
            case .children: return "\(scope.origin.title) has no \(type.title.lowercased())."
            case .release: return "\(scope.origin.name) has no objects, or was uninstalled."
            case .owner(let owner): return "\(owner.kind.lowercased())/\(owner.name) no longer exists."
            }
        }
        return type.namespaced && namespace != .all ? "Nothing in \(namespace.title)." : "The cluster has none."
    }
}
