import Foundation

/// The language VS Code gives a file, by its name or its extension. Icon themes name many
/// icons only by language (Material Icon Theme gives `.ts` its icon as `typescript`).
public enum LanguageIds {
    /// Whole names, in lower case.
    public static let names: [String: String] = [
        "dockerfile": "dockerfile", "containerfile": "dockerfile",
        "makefile": "makefile", "gnumakefile": "makefile",
        ".gitignore": "ignore", ".dockerignore": "ignore", ".npmignore": "ignore", ".eslintignore": "ignore", ".prettierignore": "ignore",
        ".gitattributes": "gitattributes", ".gitmodules": "properties",
        ".bashrc": "shellscript", ".bash_profile": "shellscript", ".zshrc": "shellscript", ".zprofile": "shellscript", ".profile": "shellscript",
        "gemfile": "ruby", "rakefile": "ruby", "podfile": "ruby", "fastfile": "ruby", "vagrantfile": "ruby",
        "jenkinsfile": "groovy", "cmakelists.txt": "cmake",
        "commit_editmsg": "git-commit", "merge_msg": "git-commit", "git-rebase-todo": "git-rebase",
        ".env": "dotenv",
    ]

    /// Extensions, in lower case.
    public static let extensions: [String: String] = [
        "ts": "typescript", "mts": "typescript", "cts": "typescript",
        "tsx": "typescriptreact",
        "js": "javascript", "mjs": "javascript", "cjs": "javascript", "es6": "javascript",
        "jsx": "javascriptreact",
        "json": "json", "jsonc": "jsonc", "json5": "json5", "code-workspace": "jsonc",
        "md": "markdown", "markdown": "markdown", "mdown": "markdown", "mkd": "markdown",
        "swift": "swift", "rs": "rust", "go": "go",
        "py": "python", "pyw": "python", "pyi": "python",
        "html": "html", "htm": "html", "xhtml": "html",
        "css": "css", "scss": "scss", "sass": "sass", "less": "less",
        "yml": "yaml", "yaml": "yaml", "toml": "toml",
        "sh": "shellscript", "bash": "shellscript", "zsh": "shellscript", "ksh": "shellscript", "fish": "fish",
        "sql": "sql",
        "c": "c", "h": "c", "i": "c",
        "cpp": "cpp", "cc": "cpp", "cxx": "cpp", "c++": "cpp", "hpp": "cpp", "hh": "cpp", "hxx": "cpp", "ino": "cpp",
        "m": "objective-c", "mm": "objective-cpp",
        "cs": "csharp", "csx": "csharp", "java": "java", "kt": "kotlin", "kts": "kotlin", "scala": "scala",
        "php": "php", "rb": "ruby", "gemspec": "ruby", "pl": "perl", "pm": "perl", "lua": "lua", "r": "r",
        "dart": "dart", "ex": "elixir", "exs": "elixir", "erl": "erlang", "hs": "haskell", "clj": "clojure",
        "fs": "fsharp", "fsx": "fsharp", "vb": "vb", "groovy": "groovy", "gradle": "groovy", "jl": "julia",
        "coffee": "coffeescript", "hbs": "handlebars", "pug": "jade", "vue": "vue", "svelte": "svelte",
        "xml": "xml", "xsd": "xml", "xsl": "xsl", "plist": "xml", "svg": "xml", "csproj": "xml",
        "ini": "ini", "cfg": "ini", "conf": "ini", "properties": "properties",
        "bat": "bat", "cmd": "bat", "ps1": "powershell", "psm1": "powershell", "psd1": "powershell",
        "mk": "makefile", "dockerfile": "dockerfile",
        "txt": "plaintext", "log": "log", "diff": "diff", "patch": "diff",
        "tex": "latex", "bib": "bibtex", "cshtml": "razor", "razor": "razor",
        "graphql": "graphql", "gql": "graphql", "proto": "proto3", "tf": "terraform",
        "zig": "zig", "nim": "nim", "elm": "elm", "sol": "solidity", "prisma": "prisma",
    ]

    /// The language of a file, nil where it has none we know.
    public static func of(_ name: String) -> String? {
        let lower = name.lowercased()
        if let found = names[lower] { return found }
        if lower.hasPrefix(".env.") { return "dotenv" }
        guard let dot = lower.lastIndex(of: "."), dot != lower.startIndex else { return nil }
        return extensions[String(lower[lower.index(after: dot)...])]
    }
}
