import OrchestratorCore
import SwiftUI

/// Beside the editor of an agent's window: the names of its panes in a row, and the one
/// in front under them. Every pane is made once and stays alive behind the one in
/// front, so a preview keeps its page and a test run goes on.
struct AgentSide: View {
    @ObservedObject var context: AgentPaneContext
    @Environment(\.textScale) private var scale
    @StateObject private var made = Made()

    /// The views of the panes, made once per window.
    @MainActor
    final class Made: ObservableObject {
        private(set) var views: [AgentPaneKind: AnyView] = [:]
        func view(_ kind: AgentPaneKind, _ context: AgentPaneContext) -> AnyView {
            if let view = views[kind] { return view }
            let view = AgentPanes.view(kind, context)
            views[kind] = view
            return view
        }
    }

    var body: some View {
        let offered = AgentPanes.offered(to: context)
        let front = context.front.flatMap { offered.contains($0) ? $0 : nil } ?? offered.last
        VStack(spacing: 0) {
            HStack(spacing: 2) {
                ForEach(offered) { kind in
                    AgentPaneTab(kind: kind, state: context.states[kind] ?? .none, isFront: kind == front, scale: scale) {
                        context.choose(kind)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .frame(height: Stage.paneTabs)
            Hairline()
            ZStack {
                ForEach(offered) { kind in
                    made.view(kind, context)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .opacity(kind == front ? 1 : 0)
                        .allowsHitTesting(kind == front)
                        .accessibilityHidden(kind != front)
                }
            }
            .eased(Stage.Motion.quick, value: front)
        }
        .background(Stage.ground)
        .probe("panes")
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Preview, tests and progress of \(context.agent)")
    }
}

/// The name of one pane in the row, with the few words its pane says beside it.
struct AgentPaneTab: View {
    let kind: AgentPaneKind
    let state: AgentPaneState
    let isFront: Bool
    let scale: CGFloat
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: kind.symbol).font(Crew.font(12, scale, .medium))
                    .foregroundStyle(isFront ? Theme.text : Theme.muted)
                SwiftUI.Text(kind.title).font(Crew.font(13, scale, isFront ? .semibold : .regular))
                    .foregroundStyle(isFront ? Theme.text : Theme.muted)
                if !state.words.isEmpty {
                    SwiftUI.Text(state.words).font(Crew.font(12, scale)).foregroundStyle(Self.color(state.tone))
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 26)
            .background(RoundedRectangle(cornerRadius: Stage.Radius.row, style: .continuous).fill(Theme.text.opacity(isFront ? 0.07 : hovered ? 0.04 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .eased(Stage.Motion.quick, value: isFront)
        .eased(Stage.Motion.quick, value: hovered)
        .eased(Stage.Motion.quick, value: state)
        .help(state.words.isEmpty ? kind.title : "\(kind.title): \(state.words)")
        .accessibilityLabel(state.words.isEmpty ? kind.title : "\(kind.title), \(state.words)")
        .accessibilityAddTraits(isFront ? .isSelected : [])
    }

    static func color(_ tone: AgentPaneState.Tone) -> Color {
        switch tone {
        case .quiet: Theme.muted
        case .working: Theme.color(.working)
        case .good: Theme.color(.done)
        case .bad: Theme.color(.failed)
        }
    }
}

/// In the bar of an agent's window: who works here, and on which branch or folder.
struct AgentTitle: View {
    @ObservedObject var context: AgentPaneContext
    let folder: String
    let path: String
    @Environment(\.textScale) private var scale

    var body: some View {
        HStack(spacing: 8) {
            Circle().fill(Theme.color(context.working ? .working : .idle)).frame(width: 7, height: 7)
                .eased(Stage.Motion.quick, value: context.working)
                .accessibilityHidden(true)
            SwiftUI.Text(context.agent).font(Crew.font(13, scale, .semibold)).foregroundStyle(Theme.text)
                .lineLimit(1).truncationMode(.middle).layoutPriority(1)
            SwiftUI.Text(context.branch ?? folder).font(Crew.font(12, scale)).foregroundStyle(Theme.muted)
                .lineLimit(1).truncationMode(.middle)
                .help(path)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(context.agent)\(context.working ? ", working" : ""), \(context.branch.map { "branch \($0)" } ?? "folder \(folder)")")
    }
}

/// The content of an agent's window: the stage on its directory, with what a window's
/// views need from it.
struct AgentWindowView: View {
    let site: AgentSite
    @StateObject private var settings: StageSettings

    init(site: AgentSite, scale: CGFloat? = nil, isSeen: Bool = true) {
        self.site = site
        let made = StageSettings(scale: scale ?? Preferences.textScale, now: nil)
        made.isSeen = isSeen
        _settings = StateObject(wrappedValue: made)
    }

    var body: some View {
        StageView(bench: site.bench, agent: site.context)
            .ignoresSafeArea()
            .onPreferenceChange(ProbeKey.self) { if Probes.on { Probes.last = $0 } }
            .environment(\.surfaces, settings.surfaces)
            .environment(\.textScale, settings.scale)
            .environment(\.isSeen, settings.isSeen)
            .onReceive(
                NSWorkspace.shared.notificationCenter.publisher(
                    for: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification)
            ) { _ in settings.surfaces = SolidSurfaces() }
            .onReceive(NotificationCenter.default.publisher(for: SolidSurfaces.changed)) { _ in
                settings.surfaces = SolidSurfaces()
                settings.scale = Preferences.textScale
            }
    }
}
