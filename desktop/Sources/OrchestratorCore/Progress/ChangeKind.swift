import Foundation

/// What a changed file is to the work: a part a person sees, a part that serves, a
/// test, the setup around them, words, or code both sides share. Shared with the live
/// preview, which takes the frontend changes, while the tests take the rest.
public enum ChangeKind: String, Codable, Sendable, CaseIterable {
    case frontend, backend, shared, test, config, docs, other

    /// Whether tests should run for it.
    public var runsTests: Bool { self == .backend || self == .shared || self == .test }

    /// Says what a file is by the conventions of its stack. `facts` is the directory's
    /// own, `path` is relative to it.
    public static func of(_ path: String, in facts: ProjectFacts) -> ChangeKind {
        ChangeKindRules(facts: facts).kind(path)
    }
}

/// The conventions behind `ChangeKind.of`, kept apart so they read as a list.
struct ChangeKindRules {
    let facts: ProjectFacts

    static let serverNode: Set<String> = [
        "express", "hono", "fastify", "koa", "@nestjs/core", "@hapi/hapi", "restify", "elysia", "@trpc/server", "h3", "polka", "@hono/node-server",
    ]
    static let frontendNode: Set<String> = [
        "react", "react-dom", "vue", "svelte", "solid-js", "preact", "@angular/core", "lit", "astro", "next", "nuxt", "@remix-run/react",
        "@sveltejs/kit", "vite", "@builder.io/qwik",
    ]
    static let backendFolders: Set<String> = [
        "api", "server", "servers", "backend", "db", "database", "migrations", "migration", "prisma", "drizzle", "models", "controllers",
        "services", "middleware", "middlewares", "handlers", "resolvers", "repositories", "jobs", "workers", "queues", "cron", "graphql",
        "trpc", "schema", "seeds", "seeders",
    ]
    static let frontendFolders: Set<String> = [
        "components", "pages", "views", "layouts", "styles", "public", "static", "assets", "ui", "hooks", "client", "frontend", "web",
        "app", "widgets", "screens",
    ]
    static let frontendEndings: Set<String> = [
        "tsx", "jsx", "vue", "svelte", "astro", "css", "scss", "sass", "less", "styl", "html", "htm", "mdx", "png", "jpg", "jpeg", "gif",
        "svg", "webp", "avif", "ico", "woff", "woff2", "ttf",
    ]
    static let scriptEndings: Set<String> = ["ts", "js", "mjs", "cjs", "mts", "cts"]
    static let backendEndings: Set<String> = ["py", "go", "rs", "sql", "rb", "java", "kt", "ex", "exs", "php", "prisma", "graphql", "gql", "proto"]
    static let configNames: Set<String> = [
        "package.json", "package-lock.json", "pnpm-lock.yaml", "yarn.lock", "bun.lockb", "bun.lock", "pnpm-workspace.yaml", "tsconfig.json",
        "jsconfig.json", "Dockerfile", "docker-compose.yml", "docker-compose.yaml", "compose.yml", "compose.yaml", "Makefile", "justfile",
        "Cargo.toml", "Cargo.lock", "go.mod", "go.sum", "pyproject.toml", "setup.py", "setup.cfg", "requirements.txt", "requirements-dev.txt",
        "Pipfile", "Pipfile.lock", "poetry.lock", "uv.lock", "pytest.ini", "tox.ini", "conftest.py", ".gitignore", ".nvmrc", ".node-version",
        ".tool-versions", "turbo.json", "nx.json", "vercel.json", "netlify.toml", "fly.toml", "Procfile", ".editorconfig", ".prettierrc",
        ".npmrc", "biome.json", "deno.json",
    ]
    static let configStarts = [
        "vite.config.", "vitest.config.", "vitest.workspace.", "jest.config.", "playwright.config.", "next.config.", "nuxt.config.",
        "svelte.config.", "astro.config.", "remix.config.", "tailwind.config.", "postcss.config.", "eslint.config.", ".eslintrc", "babel.config.",
        ".babelrc", "webpack.config.", "rollup.config.", "tsconfig.", "drizzle.config.", "knexfile.", ".env", "prettier.config.", "esbuild.",
    ]

    func kind(_ path: String) -> ChangeKind {
        let parts = path.split(separator: "/").map(String.init)
        guard let name = parts.last else { return .other }
        let lower = name.lowercased()
        let ending = (lower as NSString).pathExtension
        let folders = parts.dropLast().map { $0.lowercased() }

        if isTest(name: lower, ending: ending, folders: folders) { return .test }
        if Self.configNames.contains(name) || Self.configStarts.contains(where: { lower.hasPrefix($0) }) || folders.first == ".github" { return .config }
        if ["md", "txt", "rst", "adoc"].contains(ending) || folders.contains("docs") { return .docs }

        let package = facts.package(of: path)
        let dependencies = package?.dependencies ?? facts.nodeDependencies
        let isServer = !dependencies.isDisjoint(with: Self.serverNode)
        let isNext = dependencies.contains("next")
        let isKit = dependencies.contains("@sveltejs/kit")
        let isRemix = !dependencies.filter { $0.hasPrefix("@remix-run/") || $0.hasPrefix("@react-router/") }.isEmpty
        let isNuxt = dependencies.contains("nuxt")
        let local = Array(folders.dropFirst(package.map { $0.path.isEmpty ? 0 : $0.path.split(separator: "/").count } ?? 0))

        // Files whose framework says they run on the server.
        if isNext, local.contains("api") && local.contains("pages") { return .backend }
        if isNext, name.hasPrefix("route.") || lower.hasPrefix("middleware.") && local.count <= 1 { return .backend }
        if isNext || isRemix, lower.contains(".server.") || local.contains(".server") { return .backend }
        if isKit, name.hasPrefix("+server.") || name.hasPrefix("+page.server.") || name.hasPrefix("+layout.server.") || name.hasPrefix("hooks.server.") || local.contains("server") && local.contains("lib") { return .backend }
        if isNuxt, local.first == "server" { return .backend }
        if Self.backendEndings.contains(ending) { return .backend }
        if Self.frontendEndings.contains(ending) {
            // A tsx file under a server folder is still a server's (JSX views of Hono).
            if ending == "tsx" || ending == "jsx", isServer, !Set(local).isDisjoint(with: Self.backendFolders.union(["routes"])) { return .backend }
            return .frontend
        }
        guard Self.scriptEndings.contains(ending) else { return .other }

        if !Set(local).isDisjoint(with: Self.backendFolders) { return .backend }
        if local.contains("routes") || local.contains("router") || local.contains("routers") {
            if isKit || isRemix { return .frontend }
            if isServer { return .backend }
        }
        if !Set(local).isDisjoint(with: Self.frontendFolders) {
            if local.contains("app") && isServer && !isNext { return .backend }
            return .frontend
        }
        let isFront = !dependencies.isDisjoint(with: Self.frontendNode)
        if isServer && !isFront { return .backend }
        if isFront && !isServer { return .frontend }
        if ["server", "index", "main", "app"].contains((lower as NSString).deletingPathExtension), isServer { return .backend }
        if package?.language == .node, !isFront { return .backend }
        return .shared
    }

    func isTest(name: String, ending: String, folders: [String]) -> Bool {
        let stem = (name as NSString).deletingPathExtension
        if stem.hasSuffix(".test") || stem.hasSuffix(".spec") || stem.hasSuffix(".e2e") || stem.hasSuffix(".e2e-spec") { return true }
        if ending == "py", name.hasPrefix("test_") || stem.hasSuffix("_test") { return true }
        if ending == "go", stem.hasSuffix("_test") { return true }
        let testFolders: Set<String> = ["__tests__", "tests", "test", "e2e", "spec", "specs", "__mocks__", "fixtures", "integration-tests", "playwright"]
        if !Set(folders).isDisjoint(with: testFolders), Self.scriptEndings.contains(ending) || ["py", "rs", "go", "json", "tsx", "jsx"].contains(ending) { return true }
        return false
    }
}
