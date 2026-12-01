import AppKit
import OrchestratorCore

/// What one can choose about staying awake, in the menu and in Settings.
struct AwakeChoice: Equatable {
    enum Change: Equatable {
        case mode(Awake.Mode), hours(Int), display(Bool), lid(Bool), lidOnBattery(Bool)

        func params(now: Date) -> [String: any Sendable] {
            switch self {
            case .mode(let mode): ["mode": mode.rawValue]
            case .hours(let hours):
                ["mode": "until", "until_ms": UInt64((now.timeIntervalSince1970 + Double(hours) * 3600) * 1000)]
            case .display(let on): ["display": on]
            case .lid(let on): ["lid": on]
            case .lidOnBattery(let on): ["lid_on_battery": on]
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

    @MainActor static func menuItem(_ awake: Awake, target: AnyObject?, action: Selector) -> NSMenuItem {
        let sub = NSMenu()
        for choice in all(awake) {
            let item = NSMenuItem(title: choice.title, action: action, keyEquivalent: "")
            item.target = target
            item.representedObject = choice.change
            item.state = choice.isOn ? .on : .off
            if choice.startsGroup { sub.addItem(.separator()) }
            sub.addItem(item)
        }
        let item = NSMenuItem(title: awake.awakeNow ? "Awake" : "May sleep", action: nil, keyEquivalent: "")
        item.submenu = sub
        return item
    }

    static func time(_ date: Date) -> String {
        let form = DateFormatter()
        form.dateFormat = Calendar.current.isDateInToday(date) ? "HH:mm" : "d MMM, HH:mm"
        return form.string(from: date)
    }
}
