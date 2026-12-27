import BinnacleUI
import EditUI
import KubeKit
import LogsUI
import ReleasesUI
import ResourcesUI
import ShellUI
import StateKit
import SwiftUI

/// The open tab of an object's or managed release's page.
struct DetailTabContent: View {
    let model: WindowModel
    let tab: DetailTab

    var body: some View {
        ZStack {
            // The shell view stays in the stack while another tab is open, so the shell keeps
            // running and keeps its output. Closing the page ends the shell.
            if model.shell.target != nil {
                ShellView(model: model.shell, isVisible: tab == .shell)
                    .opacity(tab == .shell ? 1 : 0)
                    .allowsHitTesting(tab == .shell)
            }
            if tab != .shell || model.detailProblem != nil {
                content
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        if let problem = model.detailProblem {
            ContentUnavailableView("Can't show this", systemImage: "exclamationmark.triangle", description: Text(problem))
        } else if let page = model.releasePage {
            release(page)
        } else {
            switch tab {
            case .describe:
                if let description = model.description { DescribeView(description: description) } else { ProgressView() }
            case .yaml:
                if let yaml = model.yaml { YAMLText(yaml) } else { ProgressView() }
            case .events:
                if let events = model.events { EventsView(events: events) } else { ProgressView() }
            case .logs:
                LogView(model: model.logs)
            case .shell:
                // ShellView sits under the tabs in the ZStack above.
                EmptyView()
            case .history, .values, .manifest, .notes:
                // Shows progress until `releasePage` is set. After that, `release(_:)` shows these tabs.
                ProgressView()
            }
        }
    }

    @ViewBuilder
    private func release(_ page: ReleaseModel) -> some View {
        if let problem = page.problem {
            ContentUnavailableView("No Helm history", systemImage: "clock", description: Text(problem))
        } else if tab == .history {
            HistoryView(model: page)
        } else if let problem = page.latestProblem {
            ContentUnavailableView("Can't show this", systemImage: "exclamationmark.triangle", description: Text(problem))
        } else if let record = page.latest {
            switch tab {
            case .values: text(record.values, empty: "This release uses the chart's default values.")
            case .manifest: text(record.manifest, empty: "This release's manifest is empty.")
            default: text(record.notes, empty: "The chart has no notes.", isYAML: false)
            }
        } else {
            ProgressView()
        }
    }

    @ViewBuilder
    private func text(_ text: String, empty: String, isYAML: Bool = true) -> some View {
        if text.isEmpty {
            ContentUnavailableView("Nothing to show", systemImage: "doc", description: Text(empty))
        } else if isYAML {
            YAMLText(text)
        } else {
            ScrollView {
                Text(text)
                    .font(Theme.code)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(Theme.pagePadding)
            }
        }
    }
}
