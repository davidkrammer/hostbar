import XCTest
@testable import Hostbar

final class ScheduleTests: XCTestCase {
    private var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Europe/Vienna")!
        return c
    }

    private func date(_ text: String) -> Date {
        // 2026-12-14 is a Monday.
        let f = DateFormatter()
        f.calendar = calendar
        f.timeZone = calendar.timeZone
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f.date(from: text)!
    }

    func testDaytimeWindow() {
        let w = ScheduleWindow(weekdays: [2, 3, 4, 5, 6], start: 7 * 60, end: 22 * 60)
        XCTAssertTrue(w.contains(date("2026-12-14 07:00"), calendar: calendar))
        XCTAssertTrue(w.contains(date("2026-12-18 21:59"), calendar: calendar))
        XCTAssertFalse(w.contains(date("2026-12-18 22:00"), calendar: calendar))
        XCTAssertFalse(w.contains(date("2026-12-19 12:00"), calendar: calendar)) // Saturday
    }

    func testOvernightWindow() {
        // Friday 22:00 → Saturday 02:00
        let w = ScheduleWindow(weekdays: [6], start: 22 * 60, end: 2 * 60)
        XCTAssertTrue(w.contains(date("2026-12-18 23:30"), calendar: calendar))
        XCTAssertTrue(w.contains(date("2026-12-19 01:59"), calendar: calendar))
        XCTAssertFalse(w.contains(date("2026-12-19 02:00"), calendar: calendar))
        XCTAssertFalse(w.contains(date("2026-12-18 01:00"), calendar: calendar)) // Thursday night not included
    }

    func testAllDayWindow() {
        let w = ScheduleWindow(weekdays: [1], start: 0, end: 0)
        XCTAssertTrue(w.contains(date("2026-12-20 15:00"), calendar: calendar))
        XCTAssertFalse(w.contains(date("2026-12-21 15:00"), calendar: calendar))
    }

    func testParsing() {
        XCTAssertEqual(ScheduleWindow.weekday(from: "Mon"), 2)
        XCTAssertEqual(ScheduleWindow.weekday(from: "sunday"), 1)
        XCTAssertEqual(ScheduleWindow.minutes(from: "07:30"), 450)
        XCTAssertNil(ScheduleWindow.minutes(from: "25:00"))
    }
}

final class SiteHandlerTests: XCTestCase {
    func testPathStaysInsideRoot() {
        let root = URL(fileURLWithPath: "/tmp/site", isDirectory: true)
        XCTAssertEqual(SiteHandler.resolve(path: "/index.html", in: root)?.path, "/tmp/site/index.html")
        XCTAssertNil(SiteHandler.resolve(path: "/../etc/passwd", in: root))
        XCTAssertNil(SiteHandler.resolve(path: "/a/../../etc", in: root))
    }

    func testProxyMatching() {
        let rules = [ProxyRule(prefix: "/device/", target: "192.168.1.50/"), ProxyRule(prefix: "/device/api", target: "http://x")]
        XCTAssertEqual(SiteHandler.matchingRule(for: "/device/api/status", in: rules)?.target, "http://x")
        XCTAssertEqual(SiteHandler.matchingRule(for: "/device/components", in: rules)?.target, "192.168.1.50/")
        XCTAssertNil(SiteHandler.matchingRule(for: "/devicex", in: rules))
        let url = SiteHandler.proxyURL(for: "/device/components/readable?a=1", rule: rules[0])
        XCTAssertEqual(url?.absoluteString, "http://192.168.1.50/components/readable?a=1")
    }

    func testRequestParsing() {
        let raw = Data("POST /mcp?x=1 HTTP/1.1\r\nHost: a\r\nContent-Length: 2\r\n\r\n{}".utf8)
        guard case .complete(let request) = HTTPServer.parse(raw, remote: "t", maxBody: 100) else {
            return XCTFail("not parsed")
        }
        XCTAssertEqual(request.method, "POST")
        XCTAssertEqual(request.rawPath, "/mcp")
        XCTAssertEqual(request.query, "x=1")
        XCTAssertEqual(request.body, Data("{}".utf8))
        let partial = Data("GET / HTTP/1.1\r\nContent-Length: 5\r\n\r\nab".utf8)
        if case .complete = HTTPServer.parse(partial, remote: "t", maxBody: 100) { XCTFail("should be incomplete") }
    }
}

final class DetectionTests: XCTestCase {
    private func folder(_ files: [String: String]) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for (name, text) in files {
            let file = dir.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: file, atomically: true, encoding: .utf8)
        }
        return dir
    }

    func testStaticFolder() throws {
        let r = ProjectDetection.detect(folder: try folder(["index.html": "<p>hi"]))
        XCTAssertEqual(r.kind, .site)
    }

    func testViteWithPnpm() throws {
        let r = ProjectDetection.detect(folder: try folder([
            "package.json": #"{"scripts":{"dev":"vite"}}"#, "pnpm-lock.yaml": "", "index.html": "",
        ]))
        XCTAssertEqual(r.kind, .command)
        XCTAssertEqual(r.command, "pnpm dev --port $PORT --host")
    }

    func testNextWithNpm() throws {
        let r = ProjectDetection.detect(folder: try folder(["package.json": #"{"scripts":{"dev":"next dev","start":"next start"}}"#]))
        XCTAssertEqual(r.command, "npm run dev -- -p $PORT")
    }

    func testProjectPortFromScript() throws {
        let r = ProjectDetection.detect(folder: try folder(["package.json": #"{"scripts":{"dev":"next dev -p 5173"}}"#]))
        XCTAssertEqual(r.port, 5173)
        XCTAssertEqual(ProjectDetection.detect(folder: try folder(["package.json": #"{"scripts":{"dev":"next dev"}}"#])).port, 3000)
        XCTAssertEqual(ProjectDetection.detect(folder: try folder(["package.json": #"{"scripts":{"dev":"vite"}}"#])).port, 5173)
        XCTAssertEqual(ProjectDetection.detect(folder: try folder(["index.html": ""])).port, 8080)
        XCTAssertEqual(ProjectDetection.portIn("PORT=3001 node server.js"), 3001)
        XCTAssertEqual(ProjectDetection.portIn("vite --port=4000 --host"), 4000)
    }

    func testInstallsMissingPackages() throws {
        let pkg = #"{"scripts":{"dev":"next dev"},"dependencies":{"next":"16.0.0"}}"#
        XCTAssertEqual(ProjectDetection.missingPackagesInstall(folder: try folder(["package.json": pkg, "package-lock.json": "{}"])), "npm ci")
        XCTAssertEqual(ProjectDetection.missingPackagesInstall(folder: try folder(["package.json": pkg, "pnpm-lock.yaml": ""])), "pnpm install --frozen-lockfile")
        XCTAssertNil(ProjectDetection.missingPackagesInstall(folder: try folder(["package.json": pkg, "node_modules/.keep": ""])))
        XCTAssertNil(ProjectDetection.missingPackagesInstall(folder: try folder(["package.json": #"{"scripts":{"start":"node a.js"}}"#])))
    }

    func testPlainNodeStart() throws {
        let r = ProjectDetection.detect(folder: try folder(["package.json": #"{"scripts":{"start":"node server.js"}}"#]))
        XCTAssertEqual(r.command, "npm run start")
    }

    func testPythonServer() throws {
        let r = ProjectDetection.detect(folder: try folder(["server.py": "print(1)"]))
        XCTAssertEqual(r.kind, .command)
        XCTAssertEqual(r.command, "python3 server.py")
    }

    func testPythonNextToIndexHtmlStaysStatic() throws {
        let r = ProjectDetection.detect(folder: try folder(["server.py": "", "index.html": ""]))
        XCTAssertEqual(r.kind, .site)
    }

    /// The server answers on loopback and on every other address of this Mac (LAN, Tailscale).
    func testServerAnswersOnAllAddresses() async throws {
        let port = 49_000 + Int.random(in: 0..<900)
        let server = try HTTPServer(port: port, loopbackOnly: false) { request in .text(200, "hi \(request.path)") }
        try await server.start()
        defer { server.stop() }
        var hosts = ["127.0.0.1", "[::1]"]
        hosts += NetworkInfo.lanAddresses() + NetworkInfo.tailscaleAddresses()
        for host in hosts {
            let (data, response) = try await URLSession.shared.data(from: URL(string: "http://\(host):\(port)/x")!)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200, host)
            XCTAssertEqual(String(decoding: data, as: UTF8.self), "hi /x", host)
        }
    }

    /// Safari tries https:// on the same port first. The server must refuse that at once, not leave it hanging,
    /// so the browser falls back to http:// instead of loading forever.
    func testRejectsNonHTTPRightAway() async throws {
        let tlsHello = Data([0x16, 0x03, 0x01, 0x02, 0x00, 0x01, 0x00, 0x01, 0xfc, 0x03, 0x03])
        guard case .invalid = HTTPServer.parse(tlsHello, remote: "x", maxBody: 1024) else { return XCTFail("TLS hello not rejected") }
        guard case .incomplete = HTTPServer.parse(Data("GE".utf8), remote: "x", maxBody: 1024) else { return XCTFail("partial GET rejected") }
        guard case .incomplete = HTTPServer.parse(Data("GET /x HTTP/1.1\r\n".utf8), remote: "x", maxBody: 1024) else { return XCTFail("GET line rejected") }

        let port = 49_000 + Int.random(in: 0..<900)
        let server = try HTTPServer(port: port, loopbackOnly: true) { _ in .text(200, "ok") }
        try await server.start()
        defer { server.stop() }
        var request = URLRequest(url: URL(string: "https://127.0.0.1:\(port)/")!)
        request.timeoutInterval = 10
        let started = Date()
        _ = try? await URLSession.shared.data(for: request)
        XCTAssertLessThan(Date().timeIntervalSince(started), 3, "https to the http port hung")
    }

    /// Restarting a project stops its server and starts a new one on the same port right away.
    func testStoppedServerFreesPortAtOnce() async throws {
        let port = 49_000 + Int.random(in: 0..<900)
        let first = try HTTPServer(port: port, loopbackOnly: false) { _ in .text(200, "one") }
        try await first.start()
        _ = try await URLSession.shared.data(from: URL(string: "http://127.0.0.1:\(port)/")!)   // leaves a closed connection behind
        first.stop()
        XCTAssertTrue(NetworkInfo.isPortFree(port))
        let second = try HTTPServer(port: port, loopbackOnly: false) { _ in .text(200, "two") }
        try await second.start()
        defer { second.stop() }
        let (data, _) = try await URLSession.shared.data(from: URL(string: "http://127.0.0.1:\(port)/")!)
        XCTAssertEqual(String(decoding: data, as: UTF8.self), "two")
    }

    func testLoopbackOnlyServerAndPortInUse() async throws {
        let port = 49_900 + Int.random(in: 0..<90)
        let server = try HTTPServer(port: port, loopbackOnly: true) { _ in .text(200, "ok") }
        try await server.start()
        defer { server.stop() }
        let (data, _) = try await URLSession.shared.data(from: URL(string: "http://127.0.0.1:\(port)/")!)
        XCTAssertEqual(String(decoding: data, as: UTF8.self), "ok")
        let second = try HTTPServer(port: port, loopbackOnly: true) { _ in .text(200, "no") }
        do {
            try await second.start()
            XCTFail("second server on the same port started")
        } catch HTTPServerError.portInUse(let p) {
            XCTAssertEqual(p, port)
        }
    }
}
