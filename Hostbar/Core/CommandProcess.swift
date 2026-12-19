import Foundation

/// Runs any command in a project's folder: a dev server (`npm run dev`, `python3 server.py`),
/// a bot, a worker or a script. A port, if any, is passed as `PORT` (and `HOST=0.0.0.0`). Commands run with the PATH of your
/// login shell, so tools from Homebrew, nvm, volta or pyenv are found like in Terminal.
nonisolated final class CommandProcess: @unchecked Sendable {
    private let process = Process()
    private let output = Pipe()
    private let onOutput: @Sendable (String) -> Void
    private let lock = NSLock()
    private var pending = ""

    init(command: String, folder: URL, port: Int?,
         onOutput: @escaping @Sendable (String) -> Void,
         onExit: @escaping @Sendable (Int32) -> Void) {
        self.onOutput = onOutput
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        // A Node project whose packages were never installed (fresh clone): install them first.
        // sharp (Next.js images) would otherwise try to compile against a Homebrew libvips and fail.
        // If the install fails, exit with `installFailed` so Hostbar doesn't retry it every 20 s.
        if let install = ProjectDetection.missingPackagesInstall(folder: folder) {
            process.arguments = ["-c", "echo 'Installing packages with \(install)…' && { SHARP_IGNORE_GLOBAL_LIBVIPS=1 \(install) || exit \(Self.installFailed); } && exec \(command)"]
        } else {
            process.arguments = ["-c", "exec \(command)"]
        }
        process.currentDirectoryURL = folder
        var env = ProcessInfo.processInfo.environment
        if let port {
            env["PORT"] = String(port)
            env["HOST"] = "0.0.0.0"
        }
        env["PYTHONUNBUFFERED"] = "1"
        env["FORCE_COLOR"] = "0"
        env["PATH"] = ShellEnvironment.path
        process.environment = env
        process.standardOutput = output
        process.standardError = output
        process.standardInput = FileHandle.nullDevice
        process.terminationHandler = { proc in onExit(proc.terminationStatus) }
        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard let self, !data.isEmpty else { return }
            self.consume(String(decoding: data, as: UTF8.self))
        }
    }

    /// Exit code when installing the project's packages failed.
    static let installFailed: Int32 = 86

    var isRunning: Bool { process.isRunning }
    var pid: Int32 { process.processIdentifier }

    func start() throws { try process.run() }

    /// Stops the command and everything it started (npm → node → esbuild, …):
    /// SIGTERM to the whole tree, SIGKILL after 3 s for anything left.
    func stop() {
        guard process.isRunning else { return }
        let tree = Self.descendants(of: process.processIdentifier) + [process.processIdentifier]
        for pid in tree { kill(pid, SIGTERM) }
        DispatchQueue.global().asyncAfter(deadline: .now() + 3) {
            for pid in tree where kill(pid, 0) == 0 { kill(pid, SIGKILL) }
        }
    }

    static func descendants(of pid: Int32) -> [Int32] {
        let pgrep = Process()
        pgrep.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
        pgrep.arguments = ["-P", String(pid)]
        let pipe = Pipe()
        pgrep.standardOutput = pipe
        pgrep.standardError = FileHandle.nullDevice
        guard (try? pgrep.run()) != nil else { return [] }
        pgrep.waitUntilExit()
        let text = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        let children = text.split(whereSeparator: \.isNewline).compactMap { Int32($0) }
        return children.flatMap { descendants(of: $0) + [$0] }
    }

    private func consume(_ text: String) {
        lock.lock()
        pending += text
        var lines = pending.components(separatedBy: "\n")
        pending = lines.removeLast()
        lock.unlock()
        // Drop terminal color codes so the log stays readable.
        for line in lines where !line.isEmpty {
            onOutput(line.replacingOccurrences(of: "\u{1B}\\[[0-9;]*[A-Za-z]", with: "", options: .regularExpression))
        }
    }
}

/// PATH from the user's login shell. Apps started from Finder only get a minimal PATH,
/// which would miss Homebrew, nvm, volta, pyenv and friends.
nonisolated enum ShellEnvironment {
    static let fallback = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"

    static let path: String = {
        let shell = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
        let process = Process()
        process.executableURL = URL(fileURLWithPath: shell)
        process.arguments = ["-ilc", "printf '__HOSTBAR__%s__HOSTBAR__' \"$PATH\""]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return fallback }
        let deadline = Date().addingTimeInterval(5)
        while process.isRunning && Date() < deadline { Thread.sleep(forTimeInterval: 0.05) }
        if process.isRunning { process.terminate(); return fallback }
        let text = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        let parts = text.components(separatedBy: "__HOSTBAR__")
        guard parts.count >= 3, !parts[1].isEmpty else { return fallback }
        // Keep the shell's order, then add the usual places in case they're missing.
        var seen = Set<String>()
        return (parts[1].split(separator: ":").map(String.init) + fallback.split(separator: ":").map(String.init))
            .filter { seen.insert($0).inserted }
            .joined(separator: ":")
    }()
}
