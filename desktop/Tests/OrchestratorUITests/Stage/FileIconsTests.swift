import AppKit
@testable import OrchestratorCore
import XCTest

@testable import OrchestratorUI

/// Our own icons, drawn where no icon theme is chosen ("Simple") and where a theme has
/// no picture: well known names first, then tests, then the extension, then dotfiles,
/// and a plain page for the rest.
@MainActor
final class FileIconsTests: XCTestCase {
    func look(_ name: String) -> FileLook { FileIcons.look(for: name) }

    func testEveryCommonKindHasAnIconOfItsOwnAndNotThePlainPage() {
        let common = ["a.swift", "a.ts", "a.tsx", "a.js", "a.jsx", "a.json", "a.md", "a.rs", "a.py", "a.go", "a.html",
                      "a.css", "a.scss", "a.yml", "a.yaml", "a.toml", "a.sh", "a.zsh", "a.sql", "a.png", "a.jpg", "a.gif",
                      "a.svg", "a.webp", "a.pdf", "a.txt", "yarn.lock", ".env", ".gitignore", ".prettierrc", "Dockerfile",
                      "Makefile", "package.json", "Cargo.toml", "README.md"]
        for name in common { XCTAssertNotEqual(look(name), FileIcons.fallback, "\(name) has an icon of its own") }
    }

    func testTheKindsThatAreDifferentLookDifferent() {
        let distinct = ["a.swift", "a.ts", "a.tsx", "a.js", "a.jsx", "a.json", "a.md", "a.rs", "a.py", "a.go", "a.html", "a.css",
                        "a.scss", "a.yml", "a.toml", "a.sh", "a.sql", "a.png", "a.svg", "a.pdf", "a.txt", "yarn.lock", ".env",
                        ".gitignore", ".prettierrc", "Dockerfile", "Makefile", "package.json", "Cargo.toml", "README.md", "a.test.ts"]
        var seen: [FileLook: String] = [:]
        for name in distinct {
            let found = look(name)
            XCTAssertNil(seen[found], "\(name) looks like \(seen[found] ?? "")")
            seen[found] = name
        }
    }

    func testTheSameKindLooksTheSame() {
        XCTAssertEqual(look("a.yml"), look("b.yaml"))
        XCTAssertEqual(look("a.sh"), look("b.zsh"))
        XCTAssertEqual(look("a.png"), look("b.JPG"))
        XCTAssertEqual(look("a.gif"), look("b.webp"))
        XCTAssertEqual(look("yarn.lock"), look("Cargo.lock"))
        XCTAssertEqual(look("a.lock"), look("package-lock.json"))
    }

    func testAWellKnownNameWinsOverItsExtension() {
        XCTAssertEqual(look("package.json"), FileIcons.package)
        XCTAssertNotEqual(look("package.json"), look("other.json"))
        XCTAssertEqual(look("Cargo.toml"), FileIcons.names["cargo.toml"])
        XCTAssertNotEqual(look("Cargo.toml"), look("other.toml"))
        XCTAssertEqual(look("package-lock.json"), FileIcons.lock)
        XCTAssertEqual(look("README.md"), FileIcons.readme)
        XCTAssertEqual(look("readme"), FileIcons.readme)
        XCTAssertEqual(look("Dockerfile"), FileIcons.docker)
        XCTAssertEqual(look("Dockerfile.dev"), FileIcons.docker)
        XCTAssertEqual(look("Makefile"), FileIcons.make)
        XCTAssertEqual(look("LICENSE"), FileIcons.license)
    }

    func testDotfiles() {
        XCTAssertEqual(look(".env"), FileIcons.env)
        XCTAssertEqual(look(".env.local"), FileIcons.env)
        XCTAssertEqual(look(".gitignore"), FileIcons.git)
        XCTAssertEqual(look(".gitattributes"), FileIcons.git)
        XCTAssertEqual(look(".eslintrc"), FileIcons.config, "a dotfile nobody named is a setting")
        XCTAssertEqual(look(".zshrc"), FileIcons.config)
        XCTAssertEqual(look(".github.yml"), look("ci.yml"), "a dotfile with a known extension goes by it")
    }

    func testTests() {
        for name in ["cart.test.ts", "cart.spec.js", "CartTests.swift", "cart_test.go", "test_cart.py", "cart_test.py"] {
            XCTAssertEqual(look(name), FileIcons.test, "\(name) is a test")
        }
        XCTAssertNotEqual(look("testing.ts"), FileIcons.test)
        XCTAssertNotEqual(look("latest.py"), FileIcons.test)
    }

    func testTheRestGetAClearFallback() {
        XCTAssertEqual(look("notes"), FileIcons.fallback)
        XCTAssertEqual(look("data.xyz"), FileIcons.fallback)
        XCTAssertEqual(look("archive."), FileIcons.fallback)
        XCTAssertEqual(look(""), FileIcons.fallback)
    }

    func testCaseDoesNotMatter() {
        XCTAssertEqual(look("A.SWIFT"), look("a.swift"))
        XCTAssertEqual(look("MAKEFILE"), FileIcons.make)
    }

    func testTheCacheGivesWhatTheMappingGives() {
        for name in ["a.swift", "package.json", ".env", "x"] {
            XCTAssertEqual(FileIcons.cached(name), look(name))
            XCTAssertEqual(FileIcons.cached(name), look(name))
        }
    }

    /// A symbol the system does not have would draw nothing.
    func testEverySymbolExistsOnThisSystem() {
        let looks = Array(FileIcons.names.values) + Array(FileIcons.extensions.values) + [FileIcons.fallback, FileIcons.test, FileIcons.config]
        for case let .symbol(name) in looks.map(\.glyph) {
            XCTAssertNotNil(NSImage(systemSymbolName: name, accessibilityDescription: nil), "the symbol \(name) exists")
        }
        for case let .letters(text) in looks.map(\.glyph) {
            XCTAssertTrue((1...3).contains(text.count), "\(text) fits its tile")
        }
    }

    func testEveryTintReadsInLightAndDark() {
        // Against the tree's ground, so the glyph reads in both.
        func luminance(_ hex: UInt32) -> Double {
            func channel(_ shift: UInt32) -> Double {
                let c = Double((hex >> shift) & 0xFF) / 255
                return c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * channel(16) + 0.7152 * channel(8) + 0.0722 * channel(0)
        }
        func contrast(_ a: UInt32, _ b: UInt32) -> Double {
            let (x, y) = (luminance(a), luminance(b))
            return (max(x, y) + 0.05) / (min(x, y) + 0.05)
        }
        for tint in FileTint.allCases {
            XCTAssertGreaterThan(contrast(tint.hex.light, 0xE8F1EF), 2.2, "\(tint) reads in light")
            XCTAssertGreaterThan(contrast(tint.hex.dark, 0x0E2A2F), 4, "\(tint) reads in dark")
        }
    }

    /// The tree takes the theme's picture, and ours only where the theme has none.
    func testTheTreeTakesTheThemesPictureFirst() throws {
        let theme = try IconThemeStore.loadBuiltIn()
        let file = OrchestratorCore.FileRow(entry: .init(path: "/p/src/index.ts", name: "index.ts", isFolder: false), depth: 1, isOpen: false)
        let folder = OrchestratorCore.FileRow(entry: .init(path: "/p/src", name: "src", isFolder: true), depth: 0, isOpen: true)
        XCTAssertEqual(FileTreeView.picture(file, theme, .dark)?.lastPathComponent, "typescript.svg")
        XCTAssertEqual(FileTreeView.picture(folder, theme, .dark)?.lastPathComponent, "folder-src-open.svg")
        XCTAssertNil(FileTreeView.picture(file, nil, .dark), "with Simple chosen, our own icon")
        let image = try XCTUnwrap(ThemeIconCache.image(try XCTUnwrap(FileTreeView.picture(file, theme, .dark)), side: 16))
        XCTAssertEqual(image.representations.first?.pixelsWide, 32, "drawn once at two pixels a point")
        XCTAssertTrue(ThemeIconCache.image(try XCTUnwrap(FileTreeView.picture(file, theme, .dark)), side: 16) === image, "and kept")
    }
}
