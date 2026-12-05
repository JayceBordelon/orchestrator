import XCTest

@testable import OrchestratorCore

/// The route a changed file renders, for each framework, against the fixture apps.
final class LiveRouteTests: XCTestCase {
    func map(_ name: String) throws -> RouteMap {
        let folder = LiveStackTests.fixtures.appendingPathComponent(name)
        guard case let .success(stack) = StackDetector.detect(folder) else { throw XCTSkip("no stack for \(name)") }
        return RouteMap(stack: stack)
    }

    func check(_ name: String, _ table: [(String, LiveRoute)], current: String? = nil, file: StaticString = #filePath, line: UInt = #line) throws {
        let map = try map(name)
        for (path, expected) in table {
            XCTAssertEqual(map.route(for: map.root.appendingPathComponent(path), current: current), expected, "\(name)/\(path)", file: file, line: line)
        }
    }

    func testNextAppRouter() throws {
        try check(
            "next-app",
            [
                ("app/page.tsx", .path("/")), ("app/blog/[slug]/page.tsx", .pattern("/blog/[slug]")), ("app/blog/layout.tsx", .section("/blog")),
                ("app/layout.tsx", .anywhere), ("app/globals.css", .anywhere), ("app/(marketing)/pricing/page.tsx", .path("/pricing")),
                ("app/api/users/route.ts", .none), ("app/dashboard/@stats/page.tsx", .path("/dashboard")),
                // A private folder's component, traced to the page that imports it.
                ("app/(marketing)/_parts/PriceTable.tsx", .path("/pricing")),
                // A shared component through an alias: the shortest page that uses it.
                ("components/Hero.tsx", .path("/")), ("components/Badge.tsx", .path("/")),
                ("lib/db.ts", .none), ("next.config.ts", .none), ("package.json", .none),
            ])
        // On a blog post, Hero (used there too) keeps the preview where it is.
        let map = try map("next-app")
        XCTAssertEqual(map.route(for: map.root.appendingPathComponent("components/Hero.tsx"), current: "/blog/hello"), .pattern("/blog/[slug]"))
        XCTAssertNil(LiveRoute.pattern("/blog/[slug]").target(from: "/blog/hello"))
    }

    func testNextPagesRouter() throws {
        try check(
            "next-pages",
            [
                ("src/pages/index.tsx", .path("/")), ("src/pages/blog/index.tsx", .path("/blog")), ("src/pages/blog/[id].tsx", .pattern("/blog/[id]")),
                ("src/pages/_app.tsx", .anywhere), ("src/pages/api/hello.ts", .none),
            ])
    }

    func testReactRouterRouteConfig() throws {
        try check(
            "rr-config",
            [
                ("app/routes/home.tsx", .path("/")), ("app/routes/about.tsx", .path("/about")), ("app/routes/auth/layout.tsx", .anywhere),
                ("app/routes/auth/login.tsx", .path("/login")), ("app/routes/concerts/home.tsx", .path("/concerts")),
                ("app/routes/concerts/city.tsx", .pattern("/concerts/:city")), ("app/routes/team.tsx", .section("/teams/:teamId")),
                ("app/routes/team-home.tsx", .pattern("/teams/:teamId")), ("app/routes/team-settings.tsx", .pattern("/teams/:teamId/settings")),
                ("app/root.tsx", .anywhere),
                // Commented out in routes.ts: no route.
                ("app/routes/old.tsx", .none),
            ])
    }

    func testRemixFlatRoutes() throws {
        try check(
            "remix-flat",
            [
                ("app/routes/_index.tsx", .path("/")), ("app/routes/blog.tsx", .section("/blog")), ("app/routes/blog._index.tsx", .path("/blog")),
                ("app/routes/blog.$slug.tsx", .pattern("/blog/:slug")), ("app/routes/_auth.tsx", .anywhere), ("app/routes/_auth.login.tsx", .path("/login")),
                ("app/routes/concerts_.mine.tsx", .path("/concerts/mine")), ("app/routes/files.$.tsx", .pattern("/files/*")),
                ("app/routes/sitemap[.]xml.tsx", .path("/sitemap.xml")), ("app/routes/api.users.ts", .none),
                ("app/routes/settings/route.tsx", .path("/settings")), ("app/routes/($lang).about.tsx", .path("/about")),
            ])
    }

    func testSvelteKit() throws {
        try check(
            "sveltekit",
            [
                ("src/routes/+page.svelte", .path("/")), ("src/routes/+layout.svelte", .anywhere), ("src/routes/blog/+layout.svelte", .section("/blog")),
                ("src/routes/blog/[slug]/+page.svelte", .pattern("/blog/[slug]")), ("src/routes/blog/[slug]/+page.server.ts", .none),
                ("src/routes/(app)/settings/+page.svelte", .path("/settings")), ("src/routes/api/items/+server.ts", .none),
                ("src/lib/Nav.svelte", .path("/")),
            ])
    }

    func testAstro() throws {
        try check(
            "astro",
            [
                ("src/pages/index.astro", .path("/")), ("src/pages/about.md", .path("/about")), ("src/pages/blog/index.astro", .path("/blog")),
                ("src/pages/blog/[slug].astro", .pattern("/blog/[slug]")), ("src/pages/api/data.json.ts", .none),
                ("src/components/Header.astro", .path("/")), ("src/layouts/Base.astro", .path("/")),
            ])
    }

    func testNuxt() throws {
        try check(
            "nuxt",
            [("pages/index.vue", .path("/")), ("pages/users/[id].vue", .pattern("/users/[id]")), ("app.vue", .anywhere), ("server/api/hello.ts", .none)])
    }

    func testViteCodeRoutesBestEffortFromImports() throws {
        try check(
            "vite-react",
            [
                ("src/pages/Home.tsx", .path("/")), ("src/pages/About.tsx", .path("/about")), ("src/pages/Settings.tsx", .path("/settings")),
                ("src/pages/User.tsx", .pattern("/users/:id")),
                // Two steps away from About, and one through the tsconfig alias.
                ("src/components/Button.tsx", .path("/about")), ("src/components/Avatar.tsx", .pattern("/users/:id")),
                // In the shell on every page, and the shell itself.
                ("src/components/Nav.tsx", .anywhere), ("src/App.tsx", .anywhere), ("index.html", .anywhere), ("src/index.css", .anywhere),
                // Used by nothing: still part of the frontend, the preview stays.
                ("src/lib/unused.ts", .anywhere),
            ])
        try check(
            "vite-objects",
            [("src/Root.tsx", .path("/")), ("src/routes/Dashboard.tsx", .path("/dashboard")), ("src/routes/Reports.tsx", .path("/reports"))])
    }

    func testStaticHTML() throws {
        try check("static", [("index.html", .path("/")), ("about.html", .path("/about.html")), ("style.css", .anywhere)])
    }

    func testWhereThePreviewGoes() {
        XCTAssertEqual(LiveRoute.path("/about").target(from: "/"), "/about")
        XCTAssertNil(LiveRoute.path("/about").target(from: "/about?tab=2"), "already there, a query does not count")
        XCTAssertNil(LiveRoute.anywhere.target(from: "/x"))
        XCTAssertNil(LiveRoute.section("/blog").target(from: "/blog/post-1"), "inside the layout: stay")
        XCTAssertEqual(LiveRoute.section("/blog").target(from: "/"), "/blog")
        XCTAssertNil(LiveRoute.section("/teams/:teamId").target(from: "/"), "a layout with parameters is not guessed")
        XCTAssertTrue(LiveRoute.matches("/blog/a/b", "/blog/[...slug]"))
        XCTAssertTrue(LiveRoute.matches("/docs", "/docs/[[...slug]]"))
        XCTAssertFalse(LiveRoute.matches("/blog", "/blog/[slug]"))
        XCTAssertTrue(LiveRoute.matches("/teams/7/settings", "/teams/:teamId/settings"))
        XCTAssertTrue(LiveRoute.matches("/files/a/b", "/files/*"))
    }

    func testRouteConfigParserReadsNestedCalls() {
        let routes = RouteMap.routeConfig(
            """
            export default [
              layout("./layouts/main.tsx", [index("./home.tsx"), route("/abs", "./abs.tsx")]),
              ...prefix("api", [route("v1", "./v1.tsx")]),
            ]
            """, appFolder: "app")
        XCTAssertEqual(routes["app/home.tsx"], .path("/"))
        XCTAssertEqual(routes["app/abs.tsx"], .path("/abs"))
        XCTAssertEqual(routes["app/v1.tsx"], .path("/api/v1"))
        XCTAssertEqual(routes["app/layouts/main.tsx"], .anywhere)
    }
}

/// What the session asks of the page for each change, without a dev server.
@MainActor
final class LiveSessionTests: XCTestCase {
    func session(_ name: String) throws -> LiveSession {
        let folder = LiveStackTests.fixtures.appendingPathComponent(name)
        let session = LiveSession(agent: "p1", folder: folder, logFolder: FileManager.default.temporaryDirectory) { [:] }
        XCTAssertNotNil(session.prepare())
        session.phase = .running(URL(string: "http://127.0.0.1:1/")!)
        return session
    }

    func change(_ session: LiveSession, _ rel: String, _ kind: AgentChange.Kind = .wrote) -> AgentChange {
        AgentChange(path: session.folder.appendingPathComponent(rel).path, kind: kind, agent: "builder", pane: "p1")
    }

    func testAChangeGoesToItsRouteOrMarksWhereThePreviewAlreadyIs() throws {
        let session = try session("vite-react")
        session.pageIsAt("/")
        session.take(change(session, "src/pages/About.tsx"))
        XCTAssertEqual(session.request?.kind, .go("/about"))
        XCTAssertEqual(session.front, 1)
        session.pageIsAt("/about")
        session.take(change(session, "src/components/Button.tsx"))
        XCTAssertEqual(session.request?.kind, .mark, "already on /about: the change is marked, not gone to")
        session.take(change(session, "src/components/Nav.tsx"))
        XCTAssertEqual(session.request?.kind, .mark, "on every page: marked where it is")
        let before = session.request?.id
        session.take(change(session, "package.json"))
        XCTAssertEqual(session.request?.id, before, "a file no page shows asks nothing")
        XCTAssertEqual(session.front, 3)
        XCTAssertFalse(session.claims(change(session, "src/pages/About.tsx", .removed)))
        XCTAssertTrue(session.claims(change(session, "src/pages/About.tsx")))
    }

    func testAPageErrorIsKeptUntilTheNextChangeAndTheBuildErrorComesFirst() throws {
        let session = try session("next-app")
        let thrown = LiveProblem(source: .page, title: "x is not defined", detail: "")
        session.pageSaid(thrown)
        session.pageSaid(thrown)
        XCTAssertEqual(session.problems, [thrown], "the same error twice is said once")
        session.take(change(session, "app/page.tsx"))
        XCTAssertEqual(session.problems, [], "the change may have fixed it, the page says it again if not")
        XCTAssertFalse(session.claims(change(session, "app/api/users/route.ts")), "a backend route is not the preview's")
    }

    func testAFolderWithNothingToPreviewSaysSo() {
        let session = LiveSession(agent: "p1", folder: LiveStackTests.fixtures.appendingPathComponent("library"), logFolder: FileManager.default.temporaryDirectory) { [:] }
        session.start()
        XCTAssertEqual(session.phase, .nothing("library has no frontend to preview."))
        XCTAssertNil(session.server)
    }
}

final class ChangeHintsTests: XCTestCase {
    func testTheWordsAChangePutOnThePage() {
        let old = "export default function Board() {\n  return (\n    <header className=\"page-head\">\n      <h1>Board</h1>\n    </header>\n  );\n}\n"
        let new = old.replacingOccurrences(of: "<h1>Board</h1>", with: "<h1>Team board</h1>\n      <p className=\"sub\">Everything due this week</p>")
        XCTAssertEqual(ChangeHints.words(old: old, new: new), ["Everything due this week", "Team board"])
        XCTAssertEqual(ChangeHints.words(old: old, new: old), [])
        // A label in a prop and a string, but no paths or class lists.
        let props = "import x from \"./x\"\n<Button label=\"Add to cart\" className=\"btn btn-primary\" />\n"
        XCTAssertEqual(ChangeHints.words(old: "", new: props), ["Add to cart"])
    }
}
