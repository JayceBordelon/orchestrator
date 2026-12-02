import OrchestratorCore
import SwiftUI

/// Over a terminal that another client has now. What is under it stands still.
struct LostView: View {
    @ObservedObject var model: AppModel
    let pane: String

    var body: some View {
        if let why = model.lost[pane] {
            VStack(spacing: Theme.unit) {
                Fit(why.contains("taken over") ? "This terminal is open in another place, so it stands still here." : "This terminal ended here: \(why)")
                Button(why.contains("taken over") ? "Take it back" : "Connect again") { model.takeBack(pane) }.buttonStyle(GlassButton())
            }
            .padding(2 * Theme.unit)
            .frame(maxWidth: 420)
            .modifier(Card(overText: true))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}
