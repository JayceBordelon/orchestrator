import CoreGraphics
@testable import OrchestratorUI

/// Screens and windows on them, in points. Scaled modes of Macs other than this
/// one are from memory, off by a few points at most. Sizes are what counts here.
enum BreakerMatrix {
    struct Screen { var name: String; var size: CGSize; var notch = false }

    private static func s(_ name: String, _ sizes: [(Int, Int)], notch: Bool = false) -> [Screen] {
        sizes.map { Screen(name: "\(name) \($0.0)x\($0.1)", size: CGSize(width: $0.0, height: $0.1), notch: notch) }
    }

    static let screens: [Screen] =
        s("Air 13", [(1024, 665), (1147, 745), (1280, 832), (1470, 956), (1710, 1112)], notch: true)
        + s("Air 15", [(1024, 663), (1280, 828), (1440, 932), (1710, 1107), (1920, 1243)], notch: true)
        + s("Pro 14", [(1024, 665), (1147, 745), (1352, 878), (1512, 982), (1800, 1169)], notch: true)
        // Read from this Mac.
        + s("Pro 16", [(960, 600), (1168, 755), (1312, 848), (1496, 967), (1728, 1117), (2056, 1329)], notch: true)
        + s("1080p", [(1280, 720), (1600, 900), (1920, 1080)])
        + s("1440p", [(1920, 1080), (2048, 1152), (2560, 1440)])
        + s("4K", [(1504, 846), (1920, 1080), (2560, 1440), (3008, 1692), (3840, 2160)])
        + s("5K", [(1600, 900), (2048, 1152), (2560, 1440), (2880, 1620), (3200, 1800), (5120, 2880)])
        + s("34 inch", [(2560, 1080), (3440, 1440)]) + s("49 inch", [(3840, 1080), (5120, 1440)])
        + s("portrait", [(1080, 1920), (1440, 2560)])
        + s("iPad", [(1180, 820), (1210, 834), (1366, 1024), (1376, 1032), (1024, 768)])
        + s("projector", [(1024, 768)])

    struct Cell: Hashable { var width: Int; var height: Int }

    /// Every window there can be on a screen, with the Dock and the menu bar
    /// where they can be.
    static func windows(_ screen: Screen) -> [(String, CGSize)] {
        let w = screen.size.width, h = screen.size.height, menu: CGFloat = screen.notch ? 38 : 25
        var out: [(String, CGSize)] = [("full screen", CGSize(width: w, height: h - (screen.notch ? 38 : 0)))]
        for (dock, room) in [
            ("dock below", CGSize(width: w, height: h - menu - 76)), ("dock beside", CGSize(width: w - 76, height: h - menu)),
            ("dock hidden", CGSize(width: w, height: h - menu)), ("no menu bar", CGSize(width: w, height: h)),
        ] {
            out.append(("zoomed, \(dock)", room))
            for (tile, share, tall) in [("half", 0.5, 1.0), ("third", 1.0 / 3, 1), ("two thirds", 2.0 / 3, 1), ("quarter", 0.5, 0.5), ("half high", 1, 0.5)] {
                out.append(("\(tile), \(dock)", CGSize(width: room.width * share, height: room.height * tall)))
            }
        }
        for share in [0.5, 0.7, 0.3] { out.append(("split view \(Int(share * 100))", CGSize(width: w * share - 5, height: h - (screen.notch ? 38 : 0)))) }
        for share in [0.6, 0.75] { out.append(("stage manager \(Int(share * 100))", CGSize(width: (w - 190) * share, height: (h - menu) * 0.9))) }
        return out
    }

    static let special: [(String, CGSize)] = [
        ("very wide and short", CGSize(width: 1400, height: 500)), ("narrow and tall", CGSize(width: 520, height: 1200)),
        ("smallest", Crew.least(1)), ("smallest wide", CGSize(width: 1800, height: Crew.least(1).height)),
        ("smallest tall", CGSize(width: Crew.least(1).width, height: 1400)),
    ]

    /// Every different size, never under the smallest window, with where it is from.
    static func cells(least: CGSize) -> [(Cell, String)] {
        var out: [Cell: String] = [:]
        let all = screens.flatMap { screen in windows(screen).map { ("\(screen.name), \($0.0)", $0.1) } } + special
        for (name, size) in all {
            let cell = Cell(width: Int(max(size.width, least.width)), height: Int(max(size.height, least.height)))
            if out[cell] == nil { out[cell] = name }
        }
        return out.sorted { ($0.key.width, $0.key.height) < ($1.key.width, $1.key.height) }.map { ($0.key, $0.value) }
    }

    static let agents = [0, 1, 3, 7, 10, 25]
    static let scales: [CGFloat] = [0.8, 1, 1.3, 1.6, 2]
    enum Bar: CaseIterable { case empty, asks, queue, long }
}
