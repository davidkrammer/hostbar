import Foundation

/// Guesses how to serve a folder:
/// - package.json with a `dev` or `start` script → run it with the folder's package manager
///   (Vite gets `--port $PORT --host`, everything else reads `PORT`)
/// - server.py / app.py / main.py / manage.py → run it with python3
/// - anything else → Hostbar serves the folder itself
nonisolated enum ProjectDetection {
    static func detect(folder: URL) -> (kind: ServerKind, command: String) {
        let fm = FileManager.default
        func has(_ name: String) -> Bool { fm.fileExists(atPath: folder.appendingPathComponent(name).path) }

        if let command = nodeCommand(folder: folder, has: has) { return (.command, command) }
        if has("manage.py") { return (.command, "python3 manage.py runserver 0.0.0.0:$PORT") }
        for script in ["server.py", "app.py", "main.py"] where has(script) && !has("index.html") {
            return (.command, "python3 \(script)")
        }
        return (.site, "")
    }

    private static func nodeCommand(folder: URL, has: (String) -> Bool) -> String? {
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
        if scriptText.contains("vite") || scriptText.contains("astro") {
            return "\(run)\(separator) --port $PORT --host"
        }
        if scriptText.contains("next") {
            return "\(run)\(separator) -p $PORT"
        }
        return run
    }
}
