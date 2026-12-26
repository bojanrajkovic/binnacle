import BinnacleUI
import EditUI
import KubeKit
import LogsUI
import ResourcesUI
import ShellUI
import StateKit
import SwiftUI

/// The open tab of an object's detail page.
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
            }
        }
    }
}
