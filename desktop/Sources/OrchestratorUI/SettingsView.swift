import AppKit
import OrchestratorCore
import SwiftUI

/// Where the parts of the Settings window stand, for every size it can have.
struct SettingsLayout: Equatable {
    var isNarrow: Bool
    var isTight: Bool
    var edge: CGFloat
    var top: CGFloat
    var side: CGFloat
    var panel: CGRect
    var inset: CGFloat

    init(size: CGSize, scale: CGFloat) {
        side = 168 * scale
        isNarrow = size.width < side + 520 * scale
        isTight = isNarrow || size.height < 560
        edge = isTight ? 10 : 19
        top = size.height < 560 ? 34 : 49
        inset = isTight ? 12 : 23
        let left = isNarrow ? edge : edge + side + 12
        panel = CGRect(x: left, y: top, width: max(0, size.width - left - edge), height: max(0, size.height - top - edge))
    }
}

/// The world behind Settings, with the glass its page lies on.
private struct SettingsWorld: NSViewRepresentable {
    let panel: CGRect
    let solid: Bool

    static func part(_ panel: CGRect, dark: Bool, solid: Bool) -> PanePart {
        PanePart(frame: panel, radius: Theme.Radius.panel, look: Theme.Glass.pane(dark: dark, solid: solid))
    }

    func makeNSView(context: Context) -> WorldView { WorldView(frame: .zero) }

    func updateNSView(_ view: WorldView, context: Context) {
        view.show([Self.part(panel, dark: context.environment.colorScheme == .dark, solid: solid)], flat: solid)
    }
}

/// Settings: the pages at the side, or one after the other where it is narrow.
struct SettingsView: View {
    @ObservedObject var model: SettingsModel
    @ObservedObject var app: AppModel
    @State var scale = Preferences.textScale
    @State private var surfaces = SolidSurfaces()
    var now = Date()

    init(model: SettingsModel, scale: CGFloat? = nil, now: Date = Date()) {
        self.model = model
        app = model.app
        _scale = State(initialValue: scale ?? Preferences.textScale)
        self.now = now
    }

    var body: some View {
        GeometryReader { proxy in
            let layout = SettingsLayout(size: proxy.size, scale: scale)
            ZStack(alignment: .topLeading) {
                SettingsWorld(panel: layout.panel, solid: surfaces.isSolid)
                if !layout.isNarrow {
                    ScrollView { SettingsSide(model: model) }
                        .modifier(FootFade())
                        .frame(width: layout.side, height: layout.panel.height)
                        .offset(x: layout.edge, y: layout.panel.minY)
                }
                VStack(spacing: 0) {
                    if layout.isNarrow { SettingsPicker(model: model).padding([.horizontal, .top], layout.inset) }
                    content(layout)
                }
                .frame(width: layout.panel.width, height: layout.panel.height, alignment: .top)
                .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.panel))
                .offset(x: layout.panel.minX, y: layout.panel.minY)
            }
        }
        .ignoresSafeArea()
        .environment(\.textScale, scale)
        .environment(\.surfaces, surfaces)
        .onReceive(NotificationCenter.default.publisher(for: SolidSurfaces.changed)) { _ in
            surfaces = SolidSurfaces()
            scale = Preferences.textScale
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification)) { _ in
            surfaces = SolidSurfaces()
        }
    }

    @ViewBuilder private func content(_ layout: SettingsLayout) -> some View {
        if let editor = model.editor {
            SettingsEditorView(model: model, editor: editor, layout: layout)
        } else {
            SettingsPageView(model: model, app: app, layout: layout, now: now)
        }
        if let notice = model.notice { SettingsNotice(model: model, notice: notice).padding(.horizontal, layout.inset) }
    }
}

// MARK: Pages

private struct SettingsSide: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(SettingsPage.allCases) { page in
                Button { model.show(page) } label: {
                    Fit(page.title, color: model.page == page ? Theme.text : Theme.muted)
                        .padding(.horizontal, 12).padding(.vertical, 7)
                        .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: Theme.Radius.row, style: .continuous)
                            .fill(model.page == page ? Theme.button : Theme.clear))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(model.page == page ? .isSelected : [])
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Pages of Settings")
    }
}

private struct SettingsPicker: View {
    @ObservedObject var model: SettingsModel
    @Environment(\.textScale) private var scale

    var body: some View {
        HStack(spacing: Theme.unit) {
            step("chevron.left", "The page before", -1)
            Fit(model.page.title, .title).frame(maxWidth: .infinity)
            step("chevron.right", "The next page", 1)
        }
        .padding(.bottom, 4)
    }

    private func step(_ symbol: String, _ says: String, _ by: Int) -> some View {
        Button { model.turn(by) } label: {
            Image(systemName: symbol).font(TextStyle.glyph.font(scale)).foregroundStyle(Theme.text)
                .frame(width: 28, height: 28).contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(says).accessibilityLabel(says)
    }
}

private struct SettingsPageView: View {
    @ObservedObject var model: SettingsModel
    @ObservedObject var app: AppModel
    let layout: SettingsLayout
    let now: Date

    var body: some View {
        ScrollViewReader { reader in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: Theme.unit) {
                    if model.page.find != nil { SettingsFind(model: model) }
                    switch model.page {
                    case .orchestrator: OrchestratorPage(model: model, app: app, now: now)
                    case .memories: MemoriesPage(model: model, now: now)
                    case .instructions: InstructionsPage(model: model, now: now)
                    case .skills: SkillsPage(model: model)
                    case .usage: UsagePage(model: model)
                    case .sessions: SessionsPage(model: model, now: now)
                    case .appearance: AppearancePage(model: model)
                    }
                }
                .padding(layout.inset)
                .padding(.bottom, FootFade.height)
                .frame(maxWidth: 760)
                .frame(maxWidth: .infinity)
            }
            .id(model.page)
            .modifier(FootFade())
            .onChange(of: model.selected) { if let id = model.selected { reader.scrollTo(id) } }
        }
    }
}

private struct SettingsFind: View {
    @ObservedObject var model: SettingsModel
    @Environment(\.textScale) private var scale
    @Environment(\.surfaces) private var surfaces
    @FocusState private var focused: Bool

    var body: some View {
        TextField("", text: $model.query)
            .textFieldStyle(.plain)
            .modifier(Prompt(text: model.page.find ?? "", isEmpty: model.query.isEmpty))
            .font(TextStyle.field.font(scale))
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(RoundedRectangle(cornerRadius: Theme.Radius.field).fill(surfaces.isSolid ? Theme.panel : Theme.inset))
            .overlay(RoundedRectangle(cornerRadius: Theme.Radius.field)
                .strokeBorder(focused ? Theme.accent : Theme.line, lineWidth: Theme.Stroke.rim))
            .focused($focused)
            .accessibilityLabel(model.page.find ?? "")
            .onChange(of: model.findFocus) { focused = true }
    }
}

/// A thing one can choose, open and act on.
private struct SettingsRow<Content: View>: View {
    @ObservedObject var model: SettingsModel
    let id: String
    var act: (() -> Void)?
    @ViewBuilder let content: Content
    @Environment(\.surfaces) private var surfaces

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.Radius.card)
        content
            .padding(1.5 * Theme.unit)
            .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
            .modifier(Card())
            .overlay { if model.selected == id { shape.strokeBorder(Theme.accent, lineWidth: Theme.Stroke.accent) } }
            .contentShape(shape)
            .onTapGesture { act?() ?? model.activate(id) }
            .accessibilityElement(children: .contain)
            .accessibilityAddTraits(model.selected == id ? .isSelected : [])
            .id(id)
    }
}

private struct SettingsSection: View {
    let title: String
    var note = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Fit(title, .title).accessibilityAddTraits(.isHeader)
            Fit(note, .small, color: Theme.muted)
        }
        .padding(.top, Theme.unit)
    }
}

/// A row as one button for VoiceOver, with all it says.
private struct SpokenButton: ViewModifier {
    let isOn: Bool
    let act: () -> Void

    func body(content: Content) -> some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(isOn ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction(.default, act)
    }
}

/// Words and a switch that has the words as its name.
private struct SettingsSwitch: View {
    let title: String
    var note = ""
    let isOn: Bool
    var enabled = true
    let set: (Bool) -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 1.5 * Theme.unit) {
            VStack(alignment: .leading, spacing: 2) {
                Fit(title)
                Fit(note, .small, color: Theme.muted)
            }
            .accessibilityHidden(true)
            Spacer(minLength: 0)
            Toggle("", isOn: Binding(get: { isOn }, set: set))
                .labelsHidden().toggleStyle(.switch).tint(Theme.accent).controlSize(.small).disabled(!enabled)
                .accessibilityLabel(title).accessibilityHint(note)
        }
    }
}

/// Text of any length, a line at a time.
private struct SettingsText: View {
    let text: String
    var style = TextStyle.body
    var color = Theme.text
    /// Bold is bold, and a heading has no signs before it.
    var isProse = false
    @Environment(\.textScale) private var scale

    /// No line is so long that drawing it takes a while, and no text has so many.
    static func lines(_ text: String) -> [String] {
        var found: [String] = []
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            var rest = OrchestratorCore.Text.clean(String(line))[...]
            repeat {
                found.append(String(rest.prefix(1000)))
                rest = rest.dropFirst(1000)
            } while !rest.isEmpty
            if found.count > 2000 { return Array(found.prefix(2000)) + ["There is more. Edit it to see all."] }
        }
        return found
    }

    static func prose(_ line: String) -> (AttributedString, Bool) {
        let signs = line.prefix { $0 == "#" }.count
        let isHeading = (1...6).contains(signs) && line.dropFirst(signs).first == " "
        let words = isHeading ? String(line.dropFirst(signs + 1)) : line
        guard var text = try? AttributedString(
            markdown: words, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))
        else { return (AttributedString(words), isHeading) }
        // It names addresses, it does not lead to them.
        for run in text.runs { text[run.range].link = nil }
        return (text, isHeading)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(Self.lines(text).enumerated()), id: \.offset) { line in
                if line.element.isEmpty {
                    Theme.clear.frame(height: 6)
                } else if isProse {
                    let (text, isHeading) = Self.prose(line.element)
                    Text(text).font((isHeading ? TextStyle.title : style).font(scale)).foregroundStyle(color)
                        .fixedSize(horizontal: false, vertical: true).probe("text")
                } else {
                    Fit(line.element, style, color: color)
                }
            }
        }
        .textSelection(.enabled)
    }
}

private struct SettingsEmpty: View {
    let model: SettingsModel
    let text: String

    var body: some View {
        Fit(model.isReading.contains(model.page) && !model.wasRead.contains(model.page) ? "Reading" : text, color: Theme.muted)
            .padding(.vertical, Theme.unit)
    }
}

private struct SettingsNotice: View {
    @ObservedObject var model: SettingsModel
    let notice: SettingsModel.Notice

    var body: some View {
        Flow {
            Fit(OrchestratorCore.Text.clean(notice.text))
        } trailing: {
            WrapLayout(spacing: Theme.unit) {
                if !notice.changes.isEmpty { Button("Undo") { model.takeBack() }.buttonStyle(GlassButton()) }
                if notice.tell != nil { Button("Tell the orchestrator") { model.tellOrchestrator() }.buttonStyle(GlassButton()).help("⌘T") }
                CloseButton("Dismiss") { model.notice = nil }
            }
        }
        .padding(.horizontal, 1.5 * Theme.unit).padding(.vertical, Theme.unit)
        .modifier(Tall(limit: 160))
        .modifier(Card())
        .padding(.bottom, Theme.unit)
        .transformPreference(ProbeKey.self) { frames in
            for index in frames.indices { frames[index].group = 1 }
        }
        .accessibilityElement(children: .contain)
        .onAppear { announce() }
        .onChange(of: notice) { announce() }
    }

    private func announce() {
        NSAccessibility.post(
            element: NSApp as Any, notification: .announcementRequested,
            userInfo: [.announcement: notice.text, .priority: NSAccessibilityPriorityLevel.medium.rawValue])
    }
}

enum SettingsTime {
    /// The same everywhere: the time of today, the day of this year, else all.
    static func words(_ date: Date?, now: Date) -> String {
        guard let date else { return "" }
        let calendar = Calendar.current
        let form = DateFormatter()
        form.dateFormat = calendar.isDate(date, inSameDayAs: now) ? "HH:mm"
            : calendar.isDate(date, equalTo: now, toGranularity: .year) ? "d MMM, HH:mm" : "d MMM yyyy"
        return form.string(from: date)
    }
}

/// The file something comes from, its change, and the way to it.
private struct SettingsSource: View {
    let model: SettingsModel
    let url: URL
    let changed: Date?
    let now: Date

    var body: some View {
        Fit([model.home.short(url), SettingsTime.words(changed, now: now)].filter { !$0.isEmpty }.joined(separator: ", "), .small, color: Theme.muted)
    }
}

private struct FileRow: View {
    @ObservedObject var model: SettingsModel
    let file: Instruction
    let now: Date

    var body: some View {
        SettingsRow(model: model, id: file.id) {
            Flow {
                VStack(alignment: .leading, spacing: 2) {
                    Fit(model.home.short(file.url))
                    Fit(file.note, .small, color: Theme.muted)
                }
            } trailing: {
                Fit(model.drafts[file.url] != nil ? "Not saved" : file.changed == nil ? "Not there yet" : SettingsTime.words(file.changed, now: now),
                    .small, color: model.drafts[file.url] != nil ? Theme.color(.needsYou) : Theme.muted)
            }
            .modifier(SpokenButton(isOn: model.selected == file.id) { model.activate(file.id) })
        }
        .contextMenu { Button("Show in Finder") { model.reveal(inFinder: file.url) } }
    }
}

// MARK: Orchestrator

private struct AwakeRows: View {
    @ObservedObject var model: SettingsModel
    @ObservedObject var app: AppModel
    let awake: Awake

    var body: some View {
        SettingsRow(model: model, id: "awake", act: { model.selected = "awake" }) {
            VStack(alignment: .leading, spacing: 6) {
                Fit("Keep the Mac awake")
                ForEach(AwakeChoice.status(awake), id: \.self) { line in
                    Fit(line, .small, color: awake.lidNotReleased && line.contains("NOT") ? Theme.text : Theme.muted)
                }
                WrapLayout(spacing: 6) {
                    ForEach(AwakeChoice.modes(awake), id: \.title) { choice in
                        Button { app.setAwake(choice.change.params(now: Date())) } label: {
                            Fit(choice.title, .small, color: choice.isOn ? Theme.text : Theme.muted)
                                .padding(.horizontal, 10).padding(.vertical, 5).frame(minHeight: 28)
                                .background(RoundedRectangle(cornerRadius: Theme.Radius.chip).fill(choice.isOn ? Theme.button : Theme.clear))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(choice.isOn ? .isSelected : [])
                    }
                }
            }
        }
        // What is held changes by itself.
        .task {
            while (try? await Task.sleep(for: .seconds(5))) != nil {
                if app.store.phase == .live { await app.readAwake() }
            }
        }
        ForEach(AwakeChoice.switches(awake), id: \.title) { choice in
            SettingsRow(model: model, id: choice.title, act: { model.selected = choice.title }) {
                SettingsSwitch(title: choice.title, isOn: choice.isOn, set: { _ in app.setAwake(choice.change.params(now: Date())) })
            }
        }
    }
}

private struct OrchestratorPage: View {
    @ObservedObject var model: SettingsModel
    @ObservedObject var app: AppModel
    let now: Date

    var body: some View {
        if let master = model.master {
            SettingsSection(title: master.model, note: master.effort.isEmpty ? "" : "Effort: \(master.effort)")
        }
        if let bypass = app.bypass {
            SettingsRow(model: model, id: "bypass", act: { model.selected = "bypass" }) {
                SettingsSwitch(
                    title: "Run without permission questions",
                    note: "For the orchestrator and every agent from its next start on. They can then run any command.",
                    isOn: bypass == .on, set: { app.setBypass($0) })
            }
        }
        if let awake = app.awake { AwakeRows(model: model, app: app, awake: awake) }
        ForEach([("Never", model.extensions.deny), ("Ask first", model.extensions.ask), ("Always", model.extensions.allow)], id: \.0) { title, rules in
            if !rules.isEmpty {
                SettingsSection(title: title)
                SettingsText(text: rules.joined(separator: "\n"), style: .mono, color: Theme.muted)
            }
        }
        if !model.rules.isEmpty {
            SettingsSection(title: "Rules")
            ForEach(model.rules) { FileRow(model: model, file: $0, now: now) }
        }
        if model.master == nil, app.bypass == nil, model.rules.isEmpty {
            SettingsEmpty(model: model, text: "The orchestrator does not run, and it has no rules of its own.")
        }
    }
}

// MARK: Memories

private struct MemoriesPage: View {
    @ObservedObject var model: SettingsModel
    let now: Date

    var body: some View {
        WrapLayout(spacing: 6) {
            if model.memoryFolders.count > 1 {
                ForEach(model.memoryFolders, id: \.self) { folder in
                    chip(model.memoryPlaces[folder] ?? "", model.memories.url == folder) {
                        model.choose(folder)
                    }
                }
            }
            if model.memoryTypes.count > 1 {
                ForEach(model.memoryTypes, id: \.self) { type in
                    chip(type, model.memoryType == type) { model.memoryType = model.memoryType == type ? nil : type }
                }
            }
            Button("New") { model.newMemory() }.buttonStyle(GlassButton()).help("⌘N").accessibilityLabel("New memory")
        }
        ForEach(model.memories.faults, id: \.self) { Fit(OrchestratorCore.Text.clean($0), color: Theme.color(.needsYou)) }
        let shown = model.shownMemories
        if shown.isEmpty {
            SettingsEmpty(model: model, text: model.memories.memories.isEmpty ? "Nothing is remembered here yet." : "Not found")
        }
        ForEach(shown) { memory in
            SettingsRow(model: model, id: memory.id) { row(memory) }
        }
    }

    private func chip(_ title: String, _ isOn: Bool, _ act: @escaping () -> Void) -> some View {
        Button(action: act) {
            Fit(OrchestratorCore.Text.clean(title), .small, color: isOn ? Theme.text : Theme.muted)
                .padding(.horizontal, 10).padding(.vertical, 5).frame(minHeight: 28)
                .background(RoundedRectangle(cornerRadius: Theme.Radius.chip).fill(isOn ? Theme.button : Theme.clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    @ViewBuilder private func row(_ memory: Memory) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            VStack(alignment: .leading, spacing: 4) {
            Flow { Fit(OrchestratorCore.Text.clean(memory.name), .title) } trailing: {
                Fit(OrchestratorCore.Text.clean(memory.type), .small, color: Theme.muted)
            }
            Fit(OrchestratorCore.Text.clean(memory.summary), color: Theme.muted)
            ForEach(memory.faults, id: \.self) { Fit(OrchestratorCore.Text.clean($0), .small, color: Theme.color(.needsYou)) }
            if model.drafts[memory.url] != nil { Fit("Not saved", .small, color: Theme.color(.needsYou)) }
            }
            .modifier(SpokenButton(isOn: model.opened == memory.id) { model.activate(memory.id) })
            if model.opened == memory.id {
                SettingsText(text: memory.body, isProse: true).padding(.vertical, Theme.unit)
                let known = memory.links.compactMap { link in model.memories.memories.first { $0.slug == link || $0.name == link } }
                WrapLayout(spacing: Theme.unit) {
                    ForEach(known) { other in
                        Button { model.query = ""; model.selected = other.id; model.opened = other.id } label: {
                            Fit(OrchestratorCore.Text.clean(other.name), .small, color: Theme.accent).frame(minHeight: 28).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    Button("Edit") { model.edit(memory.url) }.buttonStyle(GlassButton()).help("⌘E")
                    Button("Delete") { model.remove(memory) }.buttonStyle(GlassButton()).help("⌘⌫")
                    Button("Show in Finder") { model.reveal(inFinder: memory.url) }.buttonStyle(GlassButton())
                }
                SettingsSource(model: model, url: memory.url, changed: memory.changed, now: now)
            }
        }
    }
}

// MARK: Instructions

private struct InstructionsPage: View {
    @ObservedObject var model: SettingsModel
    let now: Date

    var body: some View {
        if model.instructions.isEmpty { SettingsEmpty(model: model, text: "There are none.") }
        ForEach(model.instructions) { group in
            SettingsSection(title: OrchestratorCore.Text.clean(group.title))
            ForEach(group.files) { FileRow(model: model, file: $0, now: now) }
        }
    }
}

// MARK: Skills and hooks

private struct SkillsPage: View {
    @ObservedObject var model: SettingsModel

    private var canSwitch: Bool { model.extensions.problem == nil }

    var body: some View {
        if let problem = model.extensions.problem { Fit(problem, color: Theme.color(.needsYou)) }
        let skills = model.shownSkills, plugins = model.shownPlugins, hooks = model.shownHooks
        if skills.isEmpty, plugins.isEmpty, hooks.isEmpty {
            SettingsEmpty(model: model, text: model.query.isEmpty ? "There are none." : "Not found")
        }
        if !skills.isEmpty { SettingsSection(title: "Skills") }
        ForEach(skills) { skill in
            SettingsRow(model: model, id: skill.id, act: { model.selected = skill.id }) {
                SettingsSwitch(
                    title: OrchestratorCore.Text.clean(skill.name), note: OrchestratorCore.Text.clean(skill.summary), isOn: skill.isOn,
                    enabled: canSwitch && skill.other == nil, set: { model.setSkill(skill, $0) })
            }
            .contextMenu { Button("Show in Finder") { model.reveal(inFinder: skill.url) } }
        }
        if !plugins.isEmpty { SettingsSection(title: "Plugins") }
        ForEach(plugins) { plugin in
            SettingsRow(model: model, id: plugin.id, act: { model.selected = plugin.id }) {
                SettingsSwitch(
                    title: OrchestratorCore.Text.clean(plugin.name),
                    note: OrchestratorCore.Text.clean([plugin.summary, plugin.skills == 0 ? "" : plugin.skills == 1 ? "1 skill" : "\(plugin.skills) skills", "From \(plugin.source)"]
                        .filter { !$0.isEmpty }.map { $0.hasSuffix(".") ? $0 : $0 + "." }.joined(separator: " ")),
                    isOn: plugin.isOn, enabled: canSwitch, set: { model.setPlugin(plugin, $0) })
            }
        }
        if !hooks.isEmpty || !model.extensions.hooksRun {
            SettingsSection(title: "Hooks")
            SettingsRow(model: model, id: "hooks", act: { model.selected = "hooks" }) {
                SettingsSwitch(
                    title: "Run hooks", note: "Off also keeps the app from knowing what the agents do.",
                    isOn: model.extensions.hooksRun, enabled: canSwitch, set: { model.setHooks($0) })
            }
            ForEach(hooks) { hook in
                VStack(alignment: .leading, spacing: 4) {
                    Flow { Fit(OrchestratorCore.Text.clean(hook.event)) } trailing: { Fit(OrchestratorCore.Text.clean(hook.matcher), .small, color: Theme.muted) }
                    SettingsText(text: hook.command, style: .mono, color: Theme.muted)
                }
                .padding(1.5 * Theme.unit).frame(maxWidth: .infinity, alignment: .leading).modifier(Card())
            }
        }
    }
}

// MARK: Usage

private struct UsagePage: View {
    @ObservedObject var model: SettingsModel

    static func count(_ number: Int) -> String {
        number < 1000 ? "\(number)" : number < 999_500 ? "\(Int((Double(number) / 1000).rounded()))k" : String(format: "%.1fM", Double(number) / 1_000_000)
    }

    var body: some View {
        if model.usage.isEmpty { SettingsEmpty(model: model, text: "Nothing runs.") }
        ForEach(model.usage) { row in
            VStack(alignment: .leading, spacing: 4) {
                Flow { Fit(OrchestratorCore.Text.clean(row.name), .title) } trailing: {
                    Fit(OrchestratorCore.Text.clean(row.usage.map { [$0.model, $0.effort].filter { !$0.isEmpty }.joined(separator: ", ") } ?? ""), .small, color: Theme.muted)
                }
                if let usage = row.usage {
                    Fit("\(Self.count(usage.context)) tokens in context, \(Self.count(usage.written)) written")
                } else {
                    Fit(model.isReading.contains(.usage) ? "Reading" : "Its session says nothing yet.", color: Theme.muted)
                }
            }
            .padding(1.5 * Theme.unit).frame(maxWidth: .infinity, alignment: .leading).modifier(Card())
            .accessibilityElement(children: .combine)
        }
    }
}

// MARK: Sessions

private struct SessionsPage: View {
    @ObservedObject var model: SettingsModel
    let now: Date

    var body: some View {
        if model.isSearching { Fit("Searching", .small, color: Theme.muted) }
        let shown = model.shownSessions
        if shown.isEmpty, !model.isSearching { SettingsEmpty(model: model, text: model.query.isEmpty ? "There are none." : "Not found") }
        ForEach(shown) { session in
            SettingsRow(model: model, id: session.id) {
                VStack(alignment: .leading, spacing: 4) {
                    Flow { Fit(OrchestratorCore.Text.clean(session.title)) } trailing: {
                        Fit(SettingsTime.words(session.changed, now: now), .small, color: Theme.muted)
                    }
                    .modifier(SpokenButton(isOn: model.opened == session.id) { model.activate(session.id) })
                    let said = model.matches.filter { $0.session == session.id }
                    ForEach(said.prefix(model.opened == session.id ? 100 : 3)) { match in
                        Fit("\(match.byPerson ? "You" : "Claude"): \(OrchestratorCore.Text.clean(match.text))", .small, color: Theme.muted)
                    }
                    if model.opened == session.id {
                        WrapLayout(spacing: Theme.unit) {
                            Button("Go on with it") { model.goOn(session) }.buttonStyle(GlassButton()).help("Puts it in the message, ⌘Return")
                            Button("Show in Finder") { model.reveal(inFinder: session.url) }.buttonStyle(GlassButton())
                        }
                        .padding(.top, 4)
                        SettingsSource(model: model, url: session.url, changed: nil, now: now)
                    } else if said.count > 3 {
                        Fit("and \(said.count - 3) more", .small, color: Theme.muted)
                    }
                }
            }
        }
    }
}

// MARK: Appearance

private struct AppearancePage: View {
    @ObservedObject var model: SettingsModel

    private var percent: Int { Int((Preferences.textScale * 100).rounded()) }

    var body: some View {
        SettingsRow(model: model, id: "text", act: { model.selected = "text" }) {
            VStack(alignment: .leading, spacing: 4) {
                Flow { Fit("Text") } trailing: { Fit("\(percent) percent", color: Theme.muted) }.accessibilityHidden(true)
                Slider(value: Binding(get: { Double(Preferences.textScale) }, set: { model.setText(CGFloat($0)) }), in: 0.8...2, step: 0.1)
                    .tint(Theme.accent).labelsHidden()
                    .accessibilityLabel("Size of all text").accessibilityValue("\(percent) percent")
            }
        }
        ForEach(SettingsModel.Look.allCases, id: \.rawValue) { look in
            SettingsRow(model: model, id: look.rawValue, act: { model.selected = look.rawValue }) {
                SettingsSwitch(title: look.title, isOn: model.isOn(look)) { model.set(look, $0) }
            }
        }
    }
}

// MARK: Editor

private struct SettingsEditorView: View {
    @ObservedObject var model: SettingsModel
    let editor: SettingsEditor
    let layout: SettingsLayout

    var body: some View {
        // Where it is low, all of it scrolls and the text has a height of its own.
        GeometryReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: Theme.unit) {
                    Flow {
                        Fit(editor.isNew ? "New memory" : model.home.short(editor.url), .small, color: Theme.muted)
                    } trailing: {
                        WrapLayout(spacing: Theme.unit) {
                            Button("Save") { model.save() }.buttonStyle(GlassButton()).disabled(!editor.isChanged).help("⌘S")
                            if editor.isChanged { Button("Discard") { model.discard() }.buttonStyle(GlassButton()) }
                            Button("Close") { model.closeEditor() }.buttonStyle(GlassButton()).help("Escape")
                        }
                    }
                    if let problem = editor.problem { Fit(problem, color: Theme.color(.needsYou)) }
                    if editor.masked.count > 0 {
                        Fit("Secrets are not shown. Their marks stand for them and are saved as they were.", .small, color: Theme.muted)
                    }
                    if let theirs = editor.theirs {
                        difference(LineDifference(theirs: theirs, mine: editor.text))
                        Button("Go on from what is there") { model.takeTheirs() }.buttonStyle(GlassButton())
                    } else if let mine = editor.mine {
                        difference(LineDifference(theirs: editor.text, mine: mine))
                    }
                    SettingsTextEditor(model: model)
                        .frame(height: max(140, proxy.size.height - 2 * layout.inset - (layout.isTight ? 90 : 60)))
                        .padding(Theme.unit).modifier(Card())
                }
                .padding(layout.inset)
            }
        }
        .accessibilityElement(children: .contain)
    }

    private func difference(_ found: LineDifference) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if found.isTooLong { Fit("Too much differs to show it here.", color: Theme.muted) }
            ForEach(Array(found.lines.enumerated()), id: \.offset) { line in
                Fit((line.element.isMine ? "Yours: " : "There: ") + OrchestratorCore.Text.clean(String(line.element.text.prefix(2000))), .small,
                    color: line.element.isMine ? Theme.color(.working) : Theme.color(.needsYou))
            }
        }
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading).padding(Theme.unit)
        .modifier(Tall(limit: 180)).modifier(Card())
    }
}

/// AppKit's own text view, for input methods, undo and search in the text.
private struct SettingsTextEditor: NSViewRepresentable {
    @ObservedObject var model: SettingsModel
    @Environment(\.textScale) private var scale

    @MainActor final class Coordinator: NSObject, NSTextViewDelegate {
        let model: SettingsModel
        init(_ model: SettingsModel) { self.model = model }
        func textDidChange(_ notification: Notification) {
            if let view = notification.object as? NSTextView { model.type(view.string) }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(model) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.drawsBackground = false
        scroll.autohidesScrollers = true
        guard let view = scroll.documentView as? NSTextView else { return scroll }
        view.delegate = context.coordinator
        view.isRichText = false
        view.allowsUndo = true
        view.drawsBackground = false
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.isContinuousSpellCheckingEnabled = false
        view.textColor = Theme.textNS
        view.insertionPointColor = Theme.textNS
        view.setAccessibilityLabel("Text of the file")
        DispatchQueue.main.async { view.window?.makeFirstResponder(view) }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let view = scroll.documentView as? NSTextView else { return }
        let font = NSFont.monospacedSystemFont(ofSize: 14 * scale, weight: .regular)
        if view.font != font { view.font = font }
        if let text = model.editor?.text, view.string != text {
            view.string = text
            view.setSelectedRange(NSRange(location: 0, length: 0))
        }
    }
}

// MARK: Window

/// Keys of Settings. The main window's own commands stay its own.
final class SettingsPanelWindow: MainWindow {
    var settings: SettingsModel?

    private var isInText: Bool { firstResponder is NSText }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard let settings, let key = event.charactersIgnoringModifiers?.lowercased() else { return super.performKeyEquivalent(with: event) }
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        if flags == .command, Self.command(key, settings, inText: isInText) { return true }
        return super.performKeyEquivalent(with: event)
    }

    /// Whether the key had a use.
    static func command(_ key: String, _ settings: SettingsModel, inText: Bool) -> Bool {
        switch key {
        case "[": settings.turn(-1)
        case "]": settings.turn(1)
        case "s" where settings.editor != nil: settings.save()
        case "f" where settings.editor == nil && settings.page.find != nil: settings.findFocus += 1
        case "n" where settings.page == .memories && settings.editor == nil: settings.newMemory()
        case "t" where settings.notice?.tell != nil: settings.tellOrchestrator()
        case "\r":
            guard settings.page == .sessions, let session = settings.sessions.first(where: { $0.id == settings.selected }) else { return false }
            settings.goOn(session)
        case "z" where !inText && settings.editor == nil: settings.takeBack()
        case "e":
            guard settings.editor == nil, settings.page == .memories, let id = settings.selected,
                let memory = settings.memories.memories.first(where: { $0.id == id })
            else { return false }
            settings.edit(memory.url)
        case "\u{7f}", "\u{8}":
            guard !inText, settings.editor == nil, settings.page == .memories, let id = settings.selected,
                let memory = settings.memories.memories.first(where: { $0.id == id })
            else { return false }
            settings.remove(memory)
        default:
            return false
        }
        return true
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, let settings, attachedSheet == nil,
            event.modifierFlags.intersection([.command, .control, .option]).isEmpty, press(event.keyCode, settings)
        { return }
        super.sendEvent(event)
    }

    private func press(_ code: UInt16, _ settings: SettingsModel) -> Bool {
        let editing = settings.editor != nil
        if code == 53 {
            // An input method or a search in the text has it first.
            if let view = firstResponder as? NSTextView, view.hasMarkedText() { return false }
            if settings.back() { makeFirstResponder(nil) } else { performClose(nil) }
            return true
        }
        guard !editing else { return false }
        if isInText, (firstResponder as? NSTextView)?.hasMarkedText() == true { return false }
        // What has the keys by itself keeps them.
        let isFree = firstResponder === self || firstResponder === contentView || isInText
        guard isFree else { return false }
        switch code {
        case 125: settings.move(1)
        case 126: settings.move(-1)
        case 123 where !isInText: return settings.sideways(-1)
        case 124 where !isInText: return settings.sideways(1)
        case 36, 76: if let id = settings.selected { settings.activate(id) } else { return false }
        case 49 where !isInText: if let id = settings.selected { settings.activate(id) } else { return false }
        default: return false
        }
        return true
    }
}

@MainActor
enum SettingsWindow {
    private static var open: SettingsPanelWindow?
    private static var model: SettingsModel?
    private static var watch: NSObjectProtocol?

    static func model(_ app: AppModel) -> SettingsModel {
        if let model { return model }
        let made = SettingsModel(app: app)
        model = made
        return made
    }

    /// The orchestrator may lead here. It only navigates.
    /// It takes the keyboard only when the person asked for it.
    static func show(_ app: AppModel, page: SettingsPage? = nil, item: String? = nil, keyboard: Bool = true) {
        let model = model(app)
        let window = open ?? make(model)
        model.show(page ?? model.page, item: item)
        guard !TestRun.isHidden else { return }
        if keyboard { window.makeKeyAndOrderFront(nil) } else { window.orderFront(nil) }
    }

    private static func make(_ model: SettingsModel) -> SettingsPanelWindow {
        let window = SettingsPanelWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 620),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.settings = model
        window.title = TestRun.isOn ? "TEST settings" : "Settings"
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.titlebarSeparatorStyle = .none
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.collectionBehavior = [.fullScreenAuxiliary, .managed]
        window.minSize = NSSize(width: 440, height: 326)
        window.contentView = NSHostingView(rootView: SettingsView(model: model))
        window.center()
        if TestRun.isHidden { window.park() } else if !TestRun.isOn { window.setFrameAutosaveName("settings") }
        watch = NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main) { _ in
            MainActor.assumeIsolated { model.read() }
        }
        open = window
        return window
    }

    /// Back to the message.
    static func leave() { open?.performClose(nil) }
}

extension AppModel {
    /// Opens Settings at a page. False when there is no such page.
    @discardableResult
    public func showSettings(page: String?, item: String? = nil) -> Bool {
        let found = page.map { SettingsPage.named($0) }
        if case .some(nil) = found { return false }
        SettingsWindow.show(self, page: found ?? nil, item: item)
        return true
    }

    /// `ui show settings [page] [name]` of the orchestrator. It leads there and
    /// changes nothing, and what the person is writing is not taken from them.
    public func show(_ ask: AppSocket.Ask) async -> AppSocket.Answer {
        let settings = SettingsWindow.model(self)
        var wanted = settings.page
        if let page = ask.page {
            guard let found = SettingsPage.named(page) else {
                let all = SettingsPage.allCases.map(\.rawValue).joined(separator: ", ")
                return .refused(code: "unknown_page", message: "There is no such page. There are: \(all).")
            }
            wanted = found
        }
        if settings.editor?.isChanged == true {
            return .refused(code: "busy", message: "Something is being edited there and is not saved.")
        }
        SettingsWindow.show(self, page: wanted, keyboard: false)
        guard let name = ask.name else { return .shown(page: wanted.rawValue, found: true) }
        return .shown(page: wanted.rawValue, found: await settings.lead(to: name, on: wanted))
    }
}
