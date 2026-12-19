import Foundation

/// Guesses how to serve a folder:
/// - package.json with a `dev` or `start` script → run it with the folder's package manager
///   (Vite gets `--port $PORT --host`, Next gets `-p $PORT`, everything else reads `PORT`)
/// - server.py / app.py / main.py / manage.py → run it with python3 (port only if it looks like a web server)
/// - anything else → Hostbar serves the folder itself
/// The suggested port is the project's own: a port written in its script (`-p 5173`, `--port 4000`, `PORT=3001`),
/// otherwise the framework's usual one (Next 3000, Vite 5173, Astro 4321, Django/Python 8000), 8080 for websites.
nonisolated enum ProjectDetection {
    struct Result {
        var kind: ServerKind
        var command: String
        var isWebServer: Bool
        var port: Int
    }

    static func detect(folder: URL) -> Result {
        let fm = FileManager.default
        func has(_ name: String) -> Bool { fm.fileExists(atPath: folder.appendingPathComponent(name).path) }

        if let node = nodeCommand(folder: folder, has: has) {
            return Result(kind: .command, command: node.command, isWebServer: true, port: node.port)
        }
        if has("manage.py") { return Result(kind: .command, command: "python3 manage.py runserver 0.0.0.0:$PORT", isWebServer: true, port: 8000) }
        for script in ["server.py", "app.py", "main.py"] where has(script) && !has("index.html") {
            let text = (try? String(contentsOf: folder.appendingPathComponent(script), encoding: .utf8)) ?? ""
            let web = ["http.server", "PORT", "flask", "Flask", "fastapi", "FastAPI", "uvicorn", "aiohttp", "bottle", "serve_forever"]
                .contains { text.contains($0) }
            return Result(kind: .command, command: "python3 \(script)", isWebServer: web, port: portIn(text) ?? 8000)
        }
        return Result(kind: .site, command: "", isWebServer: true, port: 8080)
    }

    /// The install command for a Node project whose packages aren't installed yet (no node_modules), or nil.
    static func missingPackagesInstall(folder: URL) -> String? {
        let fm = FileManager.default
        func has(_ name: String) -> Bool { fm.fileExists(atPath: folder.appendingPathComponent(name).path) }
        guard has("package.json"), !has("node_modules"),
              let data = try? Data(contentsOf: folder.appendingPathComponent("package.json")),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let deps = (json["dependencies"] as? [String: Any] ?? [:]).count + (json["devDependencies"] as? [String: Any] ?? [:]).count
        guard deps > 0 else { return nil }
        if has("bun.lockb") || has("bun.lock") { return "bun install" }
        if has("pnpm-lock.yaml") { return "pnpm install --frozen-lockfile" }
        if has("yarn.lock") { return "yarn install" }
        if has("package-lock.json") { return "npm ci" }
        return "npm install"
    }

    /// A port written in a script: `-p 5173`, `--port 4000`, `--port=4000`, `PORT=3001`, `port=5000`.
    static func portIn(_ text: String) -> Int? {
        let patterns = [#"(?:^|\s)(?:-p|--port)[=\s]+(\d{2,5})\b"#, #"\bPORT\s*=\s*(\d{2,5})\b"#, #"\bport\s*=\s*(\d{2,5})\b"#]
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern),
                  let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
                  let range = Range(match.range(at: 1), in: text),
                  let port = Int(text[range]), (1024...65535).contains(port) else { continue }
            return port
        }
        return nil
    }

    private static func nodeCommand(folder: URL, has: (String) -> Bool) -> (command: String, port: Int)? {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent("package.json")),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let scripts = json["scripts"] as? [String: String] ?? [:]
        let script = scripts["dev"] != nil ? "dev" : (scripts["start"] != nil ? "start" : nil)
        guard let script else { return nil }

        let manager: String
        if has("bun.lockb") || has("bun.lock") { manager = "bun" }
        else if has("pnpm-lock.yaml") { manager = "pnpm" }
        else if has("yarn.lock") { manager = "yarn" }
        else { manager = "npm" }

        let run = manager == "npm" ? "npm run \(script)" : "\(manager) \(script)"
        let scriptText = scripts[script] ?? ""
        let separator = manager == "npm" ? " --" : ""
        let own = portIn(scriptText)
        if scriptText.contains("vite") || scriptText.contains("astro") {
            return ("\(run)\(separator) --port $PORT --host", own ?? (scriptText.contains("astro") ? 4321 : 5173))
        }
        if scriptText.contains("next") {
            return ("\(run)\(separator) -p $PORT", own ?? 3000)
        }
        return (run, own ?? 3000)
    }
}
