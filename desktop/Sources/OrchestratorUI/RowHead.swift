import OrchestratorCore
import SwiftUI

/// The time in a state. It ticks on its own, so rows do not have to.
struct Elapsed: View {
    let since: Date
    var now: Date?
    @Environment(\.textScale) private var scale

    var body: some View {
        if let now {
            label(now)
        } else {
            TimelineView(.periodic(from: .now, by: 1)) { label($0.date) }
        }
    }

    private func label(_ now: Date) -> some View {
        Text(Clock.short(now.timeIntervalSince(since)))
            .font(TextStyle.small.font(scale).monospacedDigit()).foregroundStyle(Theme.muted)
            .fixedSize().probe("time")
    }
}
