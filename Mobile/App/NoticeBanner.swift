import BinnacleUI
import StateKit
import SwiftUI

/// Shows the result of the last change, such as "Deleted pod/checkout-api", for a few seconds.
struct NoticeBanner: View {
    let model: WindowModel

    var body: some View {
        if let notice = model.notice {
            Button(notice) { model.notice = nil }
                .buttonStyle(.plain)
                .font(.callout)
                .padding(Theme.pagePadding)
                .glassEffect()
                .padding(.horizontal, Theme.pagePadding)
                // Leaves the filter field uncovered.
                .padding(.bottom, 64)
                .accessibilityHint("Closes this message")
                .task(id: notice) {
                    AccessibilityNotification.Announcement(notice).post()
                    try? await Task.sleep(for: .seconds(5))
                    if !Task.isCancelled { model.notice = nil }
                }
        }
    }
}
