import AppKit
import OrchestratorCore

/// What one can choose about staying awake, in the menu and in Settings.
struct AwakeChoice: Equatable {
    enum Change: Equatable {
        case mode(Awake.Mode), hours(Int), display(Bool), lid(Bool), lidOnBattery(Bool)
        /// The one switch: on holds always, and with the lid closed while on the charger where
        /// the build can, so the Mac can be shut and left (Jayce, Dec 3: plugged in only, on
        /// battery a closed lid still sleeps). Off lets it all go.
        case keepAlive(on: Bool, lid: Bool)

        func params(now: Date) -> [String: any Sendable] {
            switch self {
            case .mode(let mode): ["mode": mode.rawValue]
            case .hours(let hours):
                ["mode": "until", "until_ms": UInt64((now.timeIntervalSince1970 + Double(hours) * 3600) * 1000)]
            case .display(let on): ["display": on]
            case .lid(let on): ["lid": on]
            case .lidOnBattery(let on): ["lid_on_battery": on]
            case let .keepAlive(on, lid):
                // The display may sleep: nobody looks at a closed Mac.
                on ? (lid ? ["mode": "always", "display": false, "lid": true, "lid_on_battery": false] : ["mode": "always", "display": false])
                    : ["mode": "off", "display": false] + (lid ? ["lid": false, "lid_on_battery": false] : [:])
            }
        }
    }

    var title: String
    var change: Change
    var isOn = false
    var startsGroup = false

    static func modes(_ awake: Awake) -> [AwakeChoice] {
        var all = [
            AwakeChoice(title: "While agents work", change: .mode(.whileWorking), isOn: awake.mode == .whileWorking),
            AwakeChoice(title: "Always", change: .mode(.always), isOn: awake.mode == .always),
            AwakeChoice(title: "Off", change: .mode(.off), isOn: awake.mode == .off),
        ]
        if let end = awake.end {
            // Chosen already. Choosing it again changes nothing.
            all.append(AwakeChoice(title: "Until " + time(end), change: .display(awake.display), isOn: true))
        }
        return all
    }

    static let noLid = "This build can not hold a closed lid"

    /// The one switch that is shown (Jayce, Dec 3: "a single Keep Alive toggle"). On is
    /// anything but off, so a Mac held while agents work says on. Switched on it holds
    /// always, switched off it lets the Mac sleep. The finer choices stay in the API.
    static func keepAlive(_ awake: Awake) -> AwakeChoice {
        let on = awake.mode != .off
        return AwakeChoice(title: "Keep Alive", change: .keepAlive(on: !on, lid: awake.lidAvailable), isOn: on)
    }

    /// What must be said whatever is chosen: a closed lid that was not let go.
    static func warning(_ awake: Awake) -> String? {
        awake.lidNotReleased ? "Closed lid NOT released" : nil
    }

    static func switches(_ awake: Awake) -> [AwakeChoice] {
        var all = [AwakeChoice(title: "Display too", change: .display(!awake.display), isOn: awake.display)]
        if awake.lidAvailable {
            all.append(AwakeChoice(title: "Lid closed too", change: .lid(!awake.lid), isOn: awake.lid))
            if awake.lid {
                all.append(AwakeChoice(title: "Lid closed on battery too", change: .lidOnBattery(!awake.lidOnBattery), isOn: awake.lidOnBattery))
            }
        }
        return all
    }

    static func all(_ awake: Awake) -> [AwakeChoice] {
        var times = [1, 2, 8].map { AwakeChoice(title: $0 == 1 ? "For 1 hour" : "For \($0) hours", change: .hours($0)) }
        times[0].startsGroup = true
        var rest = switches(awake)
        rest[0].startsGroup = true
        return modes(awake) + times + rest
    }

    /// What is held right now and why, and not what is chosen.
    static func status(_ awake: Awake) -> [String] {
        var lines = [String]()
        if awake.lidNotReleased { lines.append("Closed lid NOT released") }
        if !awake.awakeNow {
            lines.append("May sleep" + reason(awake.awakeWhy))
        } else if awake.mode == .always || awake.end.map({ $0 > Date() }) == true {
            lines.append("Awake, as chosen")
        } else {
            lines.append("Awake" + names(awake.holders))
        }
        if awake.lid, !awake.lidNotReleased {
            // A choice kept from a build that could, where this one can not.
            if !awake.lidAvailable {
                lines.append(Self.noLid)
            } else {
                lines.append(awake.lidNow ? "Closed lid is held" : "Closed lid is not held" + reason(awake.lidWhy))
            }
        }
        return lines
    }

    static func title(_ awake: Awake) -> String {
        awake.lidNotReleased ? "Closed lid NOT released" : awake.awakeNow ? "Awake" : "May sleep"
    }

    /// What the title of the menu does not say already.
    static func details(_ awake: Awake) -> [String] {
        status(awake).compactMap { line in
            if line == title(awake) { return nil }
            for start in [title(awake) + ": ", title(awake) + ", "] where line.hasPrefix(start) {
                let rest = line.dropFirst(start.count)
                // A name stays as it is.
                return awake.awakeNow && start.hasSuffix(": ") ? String(rest) : rest.prefix(1).uppercased() + rest.dropFirst()
            }
            return line
        }
    }

    /// A menu greys what can not be chosen. This is read, so it is not grey.
    @MainActor static func label(_ line: String) -> NSView {
        let field = NSTextField(labelWithString: line)
        field.font = .menuFont(ofSize: 0)
        field.textColor = .labelColor
        field.sizeToFit()
        let view = NSView(frame: CGRect(x: 0, y: 0, width: field.frame.width + 44, height: field.frame.height + 6))
        field.setFrameOrigin(CGPoint(x: 22, y: 3))
        view.autoresizingMask = .width
        view.addSubview(field)
        return view
    }

    private static func reason(_ why: String?) -> String {
        switch why {
        case "low_battery": ": battery is low"
        case "on_battery": ": on battery"
        case "hot": ": the Mac is hot"
        case "no_work": ": nobody works"
        case "not_yet": ": not yet"
        default: ""
        }
    }

    /// Names that agents gave themselves.
    private static func names(_ all: [String]) -> String {
        guard !all.isEmpty else { return "" }
        let plain = all.prefix(3).map { name in
            String(name.unicodeScalars.filter { $0.properties.generalCategory != .control && $0.properties.generalCategory != .format }.map(Character.init).prefix(32))
        }
        return ": " + plain.joined(separator: ", ") + (all.count > 3 ? " and \(all.count - 3) more" : "")
    }

    @MainActor static func menuItem(_ awake: Awake, target: AnyObject?, action: Selector) -> NSMenuItem {
        let item = NSMenuItem()
        fill(item, awake, target: target, action: action)
        return item
    }

    /// Also while its menu is open.
    @MainActor static func fill(_ item: NSMenuItem, _ awake: Awake, target: AnyObject?, action: Selector) {
        let sub = item.submenu ?? NSMenu()
        sub.removeAllItems()
        let said = details(awake)
        for line in said {
            let item = NSMenuItem(title: line, action: nil, keyEquivalent: "")
            item.view = label(line)
            sub.addItem(item)
        }
        if !said.isEmpty { sub.addItem(.separator()) }
        for choice in all(awake) {
            let item = NSMenuItem(title: choice.title, action: action, keyEquivalent: "")
            item.target = target
            item.representedObject = choice.change
            item.state = choice.isOn ? .on : .off
            if choice.startsGroup { sub.addItem(.separator()) }
            sub.addItem(item)
        }
        item.title = title(awake)
        item.submenu = sub
    }

    static func time(_ date: Date) -> String {
        let form = DateFormatter()
        form.dateFormat = Calendar.current.isDateInToday(date) ? "HH:mm" : "d MMM, HH:mm"
        return form.string(from: date)
    }
}

private func + (a: [String: any Sendable], b: [String: any Sendable]) -> [String: any Sendable] {
    a.merging(b) { _, new in new }
}
