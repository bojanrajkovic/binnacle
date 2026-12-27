import BinnacleUI
import KubeKit
import StateKit
import SwiftUI

/// The History tab of a managed release's page. It lists the revisions that Helm kept and compares
/// the selected revision with another one. On a narrow screen, the revisions are in a menu above
/// the comparison.
public struct HistoryView: View {
    @Bindable var model: ReleaseModel
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var width
    #endif

    public init(model: ReleaseModel) {
        self.model = model
    }

    private var isNarrow: Bool {
        #if os(iOS)
        width == .compact
        #else
        false
        #endif
    }

    public var body: some View {
        if isNarrow {
            VStack(alignment: .leading, spacing: 0) {
                Picker("Revision", selection: $model.selection) {
                    ForEach(model.revisions, id: \.number) { revision in
                        Text("Revision \(revision.number) · \(revision.status)").tag(Optional(revision.number))
                    }
                }
                .padding(.horizontal, Theme.pagePadding)
                comparison
            }
        } else {
            HStack(spacing: 0) {
                List(model.revisions, id: \.number, selection: $model.selection) { revision in
                    row(revision)
                        .contextMenu { copyButton(revision) }
                }
                .listStyle(.plain)
                .frame(width: 240)
                Divider()
                comparison
            }
        }
    }

    private func row(_ revision: ReleaseRevision) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text("Revision \(revision.number)")
                Spacer()
                if let updated = revision.updated {
                    Text(updated, format: .relative(presentation: .named)).font(.caption).foregroundStyle(.secondary)
                }
            }
            Text(revision.status)
                .font(.callout)
                .foregroundStyle(Health(status: revision.status)?.color ?? .secondary)
        }
        .lineLimit(1)
        .padding(.vertical, 2)
    }

    private var comparison: some View {
        VStack(alignment: .leading, spacing: Theme.pagePadding) {
            if let revision = model.selectedRevision {
                ViewThatFits(in: .horizontal) {
                    HStack {
                        partPicker
                        basePicker
                        Spacer()
                        copyButton(revision)
                    }
                    VStack(alignment: .leading) {
                        HStack {
                            partPicker
                            basePicker
                        }
                        copyButton(revision)
                    }
                    VStack(alignment: .leading) {
                        partPicker
                        basePicker
                        copyButton(revision)
                    }
                }
                if let refusal = model.rollbackRefusal(for: revision) {
                    Text(refusal).font(.caption).foregroundStyle(.secondary)
                }
            }
            if let comparison = model.comparison {
                if !comparison.message.isEmpty {
                    // Helm's errors can be long. Without a maximum height, the text could make the
                    // page taller than the window.
                    ScrollView {
                        Text(comparison.message)
                            .foregroundStyle(Health(status: comparison.revision.status) == .failing ? .red : .primary)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 120)
                    .fixedSize(horizontal: false, vertical: true)
                }
                changes(comparison)
            } else if let problem = model.comparisonProblem {
                ContentUnavailableView("Can't compare", systemImage: "exclamationmark.triangle", description: Text(problem))
            } else if model.selectedRevision == nil, !model.revisions.isEmpty {
                ContentUnavailableView("No Revision Selected", systemImage: "clock", description: Text("Select a revision to see what it changed."))
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(Theme.pagePadding)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var partPicker: some View {
        Picker("Show", selection: $model.part) {
            ForEach(ReleaseModel.Part.allCases) { part in Text(part.rawValue).tag(part) }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
    }

    @ViewBuilder
    private var basePicker: some View {
        if model.canCompareWithCurrent {
            HStack {
                Text("Compare with").foregroundStyle(.secondary).accessibilityHidden(true)
                Picker("Compare with", selection: $model.base) {
                    Text("Previous").tag(ComparisonBase.previous)
                    Text("Current").tag(ComparisonBase.current)
                }
                .pickerStyle(.segmented)
            }
            .labelsHidden()
            .fixedSize()
        }
    }

    @ViewBuilder
    private func changes(_ comparison: ReleaseModel.Comparison) -> some View {
        if let base = comparison.base, let diff = comparison.diff {
            Text("Changes from revision \(base.number) to revision \(comparison.revision.number)").font(.headline)
            if diff.hunks.isEmpty {
                ContentUnavailableView("No Changes", systemImage: "equal", description: Text("Both revisions have the same \(model.part.rawValue.lowercased())."))
            } else {
                DiffView(diff: diff)
            }
        } else {
            ContentUnavailableView(
                "Nothing to Compare", systemImage: "clock", description: Text("This is the oldest revision that Helm kept."))
        }
    }

    private func copyButton(_ revision: ReleaseRevision) -> some View {
        Button("Copy Rollback Command", systemImage: "doc.on.doc") { copyText(model.rollbackCommand(to: revision)) }
            .disabled(model.rollbackRefusal(for: revision) != nil)
    }
}
