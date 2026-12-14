// ClaudeUsage — a tiny macOS menu bar gadget showing your Claude plan usage.
// Reads the Claude Code login from the macOS Keychain ("Claude Code-credentials"),
// asks Anthropic for current usage every 60 s, and shows it in the menu bar.

import AppKit
import Security

let kService = "Claude Code-credentials"
let kClientID = "9d1c250a-e61b-44d9-88ed-5944d1962f5e"
let kUsageURL = URL(string: "https://api.anthropic.com/api/oauth/usage")!
let kTokenURL = URL(string: "https://console.anthropic.com/v1/oauth/token")!
let kRefreshSeconds: TimeInterval = 120
func enDF() -> DateFormatter { let f = DateFormatter(); f.locale = Locale(identifier: "en_US"); return f }
let kAgentLabel = "com.local.claudeusage"

struct Window: Codable { let label: String; let pct: Double; let resets: Date? }

// Last good numbers, so a restart or a "slow down" from Anthropic never blanks the gadget.
let kLastFile = URL(fileURLWithPath: NSHomeDirectory() + "/Library/Caches/claudeusage-last.json")
struct Saved: Codable { let windows: [Window]; let updated: Date }
func saveLast(_ w: [Window]) { try? JSONEncoder().encode(Saved(windows: w, updated: Date())).write(to: kLastFile) }
func loadLast() -> Saved? { (try? Data(contentsOf: kLastFile)).flatMap { try? JSONDecoder().decode(Saved.self, from: $0) } }

// MARK: - Token counting from Claude Code session logs (~/.claude/projects/**/*.jsonl)
// raw = every token processed; weighted = tokens scaled by Opus price ratios, which is
// how plan limits appear to be metered (output 5×, 1h cache write 2×, 5m 1.25×, cache read 0.1×).
struct TokenEntry { let date: Date; let raw: Double; let weighted: Double }
/// Per log file: how far we've read and what we found, so each refresh only reads new lines.
struct LogState { var offset: UInt64 = 0; var entries: [TokenEntry] = []; var seen = Set<String>() }
var logCache: [String: LogState] = [:]
let logLock = NSLock()
let usageKey = Data("\"usage\"".utf8)
let isoFrac: ISO8601DateFormatter = { let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return f }()

/// Reads only the bytes added to the log since last time (logs can be hundreds of MB).
func updateLog(_ url: URL, _ st: inout LogState) {
    guard let fh = try? FileHandle(forReadingFrom: url) else { return }
    defer { try? fh.close() }
    let size = (try? fh.seekToEnd()) ?? 0
    if size < st.offset { st = LogState() }            // file was rewritten: start over
    guard size > st.offset else { return }
    try? fh.seek(toOffset: st.offset)
    guard let data = try? fh.readToEnd(), let nl = data.lastIndex(of: 10) else { return }
    let chunk = data[data.startIndex...nl]               // only complete lines
    st.offset += UInt64(chunk.count)
    for line in chunk.split(separator: 10) {
        guard line.range(of: usageKey) != nil else { continue }   // cheap skip of non-reply lines
        guard let j = try? JSONSerialization.jsonObject(with: line) as? [String: Any], (j["type"] as? String) == "assistant",
              let m = j["message"] as? [String: Any], let u = m["usage"] as? [String: Any],
              let ts = j["timestamp"] as? String, let d = isoFrac.date(from: ts) else { continue }
        if let id = m["id"] as? String { if st.seen.contains(id) { continue }; st.seen.insert(id) }
        func n(_ k: String, _ o: [String: Any] = u) -> Double { (o[k] as? NSNumber)?.doubleValue ?? 0 }
        let inp = n("input_tokens"), out_ = n("output_tokens"), read = n("cache_read_input_tokens"), write = n("cache_creation_input_tokens")
        let cc = u["cache_creation"] as? [String: Any] ?? [:]
        var w1h = n("ephemeral_1h_input_tokens", cc), w5m = n("ephemeral_5m_input_tokens", cc)
        if w1h + w5m == 0 { w5m = write } else if w1h + w5m < write { w5m += write - w1h - w5m }
        if w1h > write { w1h = write }
        st.entries.append(TokenEntry(date: d, raw: inp + out_ + read + write,
                                     weighted: inp + 5 * out_ + 0.1 * read + 1.25 * w5m + 2 * w1h))
    }
}

func tokensSince(_ start: Date) -> (raw: Double, weighted: Double) {
    let dir = URL(fileURLWithPath: NSHomeDirectory() + "/.claude/projects")
    var raw = 0.0, weighted = 0.0
    guard let e = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: [.contentModificationDateKey]) else { return (0, 0) }
    logLock.lock(); defer { logLock.unlock() }
    for case let u as URL in e where u.pathExtension == "jsonl" {
        guard let mt = try? u.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate, mt >= start else { continue }
        var st = logCache[u.path] ?? LogState()
        updateLog(u, &st)
        logCache[u.path] = st
        for t in st.entries where t.date >= start { raw += t.raw; weighted += t.weighted }
    }
    return (raw, weighted)
}

func fmtTokens(_ v: Double) -> String {
    v >= 1e9 ? String(format: "%.1fB", v / 1e9) : v >= 1e6 ? String(format: "%.1fM", v / 1e6) : v >= 1e3 ? String(format: "%.0fK", v / 1e3) : String(format: "%.0f", v)
}

/// "1.2M tokens used · ≈ 38M left" for one limit window.
func tokenLine(_ w: Window) -> String {
    guard let resets = w.resets else { return "" }
    let span: TimeInterval = w.label.hasPrefix("Current") ? 5 * 3600 : 7 * 86400
    let t = tokensSince(resets.addingTimeInterval(-span))
    guard t.raw > 0 else { return "" }
    if w.pct >= 2, t.weighted > 0 {
        let left = (t.weighted / (w.pct / 100) - t.weighted) * (t.raw / t.weighted)
        return "\(fmtTokens(t.raw)) / \(fmtTokens(max(left, 0)))"
    }
    return "\(fmtTokens(t.raw)) / …"
}

enum UsageError: Error { case noLogin, unauthorized, http(Int), rateLimited(TimeInterval), bad }
var lastRetryAfter: TimeInterval = 600

// MARK: - Credentials
// The gadget keeps its own copy of the Claude Code login in a private file and renews it there.
// The Keychain is read only once, to make that copy (or when you choose "Reconnect").

let kCredsFile = URL(fileURLWithPath: NSHomeDirectory() + "/Library/Application Support/ClaudeUsage/credentials.json")

func readCredentials() -> [String: Any]? {
    guard let d = try? Data(contentsOf: kCredsFile) else { return nil }
    return try? JSONSerialization.jsonObject(with: d) as? [String: Any]
}

func writeCredentials(_ creds: [String: Any]) -> Bool {
    guard let d = try? JSONSerialization.data(withJSONObject: creds) else { return false }
    try? FileManager.default.createDirectory(at: kCredsFile.deletingLastPathComponent(), withIntermediateDirectories: true,
                                             attributes: [.posixPermissions: 0o700])
    guard (try? d.write(to: kCredsFile, options: [.atomic])) != nil else { return false }
    try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: kCredsFile.path)
    return true
}

/// One-time copy from the Keychain item Claude Code created. macOS may ask for permission this once.
func importFromKeychain() -> Bool {
    let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/security")
    p.arguments = ["find-generic-password", "-s", kService, "-w"]
    let pipe = Pipe(); p.standardOutput = pipe; p.standardError = Pipe()
    guard (try? p.run()) != nil else { return false }
    let data = pipe.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
    guard p.terminationStatus == 0, let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          j["claudeAiOauth"] != nil else { return false }
    return writeCredentials(j)
}

// MARK: - Network

func send(_ req: URLRequest) async throws -> (Data, Int) {
    let (d, r) = try await URLSession.shared.data(for: req)
    let h = r as? HTTPURLResponse
    if h?.statusCode == 429 { lastRetryAfter = (h?.value(forHTTPHeaderField: "Retry-After")).flatMap(Double.init) ?? 600 }
    return (d, h?.statusCode ?? 0)
}

func refresh(_ creds: [String: Any]) async throws -> String {
    guard var oauth = creds["claudeAiOauth"] as? [String: Any],
          let rt = oauth["refreshToken"] as? String else { throw UsageError.noLogin }
    var req = URLRequest(url: kTokenURL); req.httpMethod = "POST"
    req.setValue("application/json", forHTTPHeaderField: "Content-Type")
    req.httpBody = try JSONSerialization.data(withJSONObject:
        ["grant_type": "refresh_token", "refresh_token": rt, "client_id": kClientID])
    let (d, code) = try await send(req)
    guard code == 200, let j = try JSONSerialization.jsonObject(with: d) as? [String: Any],
          let at = j["access_token"] as? String else { throw UsageError.unauthorized }
    oauth["accessToken"] = at
    if let nrt = j["refresh_token"] as? String { oauth["refreshToken"] = nrt }
    if let exp = j["expires_in"] as? Double { oauth["expiresAt"] = (Date().timeIntervalSince1970 + exp) * 1000 }
    var updated = creds; updated["claudeAiOauth"] = oauth
    _ = writeCredentials(updated)
    return at
}

func fetchUsage() async throws -> [Window] {
    guard let creds = readCredentials(), let oauth = creds["claudeAiOauth"] as? [String: Any],
          var token = oauth["accessToken"] as? String else { throw UsageError.noLogin }
    if let exp = oauth["expiresAt"] as? Double, exp / 1000 < Date().timeIntervalSince1970 + 60 {
        token = try await refresh(creds)
    }
    var req = URLRequest(url: kUsageURL)
    req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
    req.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
    var (d, code) = try await send(req)
    if code == 401 {
        req.setValue("Bearer \(try await refresh(creds))", forHTTPHeaderField: "Authorization")
        (d, code) = try await send(req)
    }
    if code == 401 { throw UsageError.unauthorized }
    guard code == 200, let j = try JSONSerialization.jsonObject(with: d) as? [String: Any] else { throw UsageError.http(code) }

    let iso = ISO8601DateFormatter(); iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    let iso2 = ISO8601DateFormatter()
    func win(_ key: String, _ label: String) -> Window? {
        guard let w = j[key] as? [String: Any], let u = w["utilization"] as? Double else { return nil }
        let s = w["resets_at"] as? String
        return Window(label: label, pct: u, resets: s.flatMap { iso.date(from: $0) ?? iso2.date(from: $0) })
    }
    return [win("five_hour", "Current session"), win("seven_day", "This week"),
            win("seven_day_opus", "This week · Opus"), win("seven_day_sonnet", "This week · Sonnet")]
        .compactMap { $0 }
}

// MARK: - UI

final class App: NSObject, NSApplicationDelegate {
    var item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    var windows: [Window] = []
    var status = "Loading…"
    var updated: Date?
    var pausedUntil = Date.distantPast
    var tokenLines: [String: String] = [:]

    func applicationDidFinishLaunching(_ n: Notification) {
        if readCredentials() == nil { _ = importFromKeychain() }   // first run only
        item.button?.title = " …"
        item.button?.imagePosition = .imageLeft
        // Fixed spot: macOS remembers where the icon sits (no auto-moving).
        item.autosaveName = Bundle.main.bundleIdentifier ?? "gadget"
        item.button?.image = starImage(scale: 1, working: false)
        if let p = UserDefaults.standard.object(forKey: "pausedUntil") as? Date, p > Date() {
            pausedUntil = p; status = "Anthropic asked to slow down — waiting a few minutes"
        }
        if let last = loadLast(), last.updated.timeIntervalSinceNow > -12 * 3600 {
            windows = last.windows.filter { ($0.resets ?? .distantFuture) > Date() }   // drop windows that already reset
            updated = last.updated; status = ""
            render()
        }
        rebuildMenu()
        Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.checkActivity() }
        Timer.scheduledTimer(withTimeInterval: kRefreshSeconds, repeats: true) { [weak self] _ in self?.reload() }
        reload()
    }

    @objc func manualReload() { pausedUntil = .distantPast; reload() }

    @objc func reload() {
        if Date() < pausedUntil { return }
        Task { @MainActor in
            do {
                windows = try await fetchUsage(); status = ""; updated = Date()
                saveLast(windows)
                let ws = windows
                tokenLines = await Task.detached { Dictionary(uniqueKeysWithValues: ws.map { ($0.label, tokenLine($0)) }) }.value
            }
            catch UsageError.noLogin { status = "Not connected to your Claude account" }
            catch UsageError.unauthorized { status = "Login expired" }
            catch UsageError.http(429) {
                pausedUntil = Date().addingTimeInterval(max(lastRetryAfter, 120))
                UserDefaults.standard.set(pausedUntil, forKey: "pausedUntil")
                let f = enDF(); f.timeStyle = .short
                status = "Anthropic asked to slow down — next try \(f.string(from: pausedUntil))"
            }
            catch UsageError.http(let c) { status = "Server error (\(c)) — showing last numbers" }
            catch { status = "Offline / can't reach Anthropic" }
            render()
        }
    }

    @objc func noop() {}

    @objc func reconnectAccount() {
        if importFromKeychain() { manualReload() } else { status = "Couldn't read the login — run `claude auth login` in Terminal, then Reconnect"; render() }
    }

    /// One limit in the dropdown: "Current session  3% used   19.5M / 468M", bar, reset time.
    func rowText(_ w: Window) -> NSAttributedString {
        let mono = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        let small: [NSAttributedString.Key: Any] = [.font: NSFont.menuFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor]
        let s = NSMutableAttributedString(string: "\(w.label)  ", attributes: [.font: NSFont.menuFont(ofSize: 13), .foregroundColor: NSColor.labelColor])
        s.append(NSAttributedString(string: "\(Int(w.pct.rounded()))% used", attributes: [.font: NSFont.boldSystemFont(ofSize: 13), .foregroundColor: color(w.pct)]))
        if let tl = tokenLines[w.label], !tl.isEmpty { s.append(NSAttributedString(string: "   " + tl, attributes: small)) }
        s.append(NSAttributedString(string: "\n" + bar(w.pct) + "\n", attributes: [.font: mono, .foregroundColor: color(w.pct)]))
        s.append(NSAttributedString(string: resetText(w.resets), attributes: small))
        return s
    }

    // MARK: Working indicator — pulses ✳ while any Claude Code session is writing its log.
    var working = false
    var anim: Timer?
    var phase: Double = 0
    var frames: [NSImage] = []
    let logsDir = URL(fileURLWithPath: NSHomeDirectory() + "/.claude/projects")

    func newestLogWrite() -> Date {
        var newest = Date.distantPast
        guard let e = FileManager.default.enumerator(at: logsDir, includingPropertiesForKeys: [.contentModificationDateKey],
                                                     options: [.skipsHiddenFiles]) else { return newest }
        for case let u as URL in e where u.pathExtension == "jsonl" {
            if let d = try? u.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate, d > newest { newest = d }
        }
        return newest
    }

    // A Claude Code session is busy if it is running a tool (has a child process)
    // or using CPU (thinking / streaming a reply). Idle sessions sit at ~0.
    var lastCPU: [Int: Double] = [:]
    func sessionsBusy() -> Bool {
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/ps")
        p.arguments = ["-Ao", "pid=,ppid=,time=,comm="]
        let pipe = Pipe(); p.standardOutput = pipe; p.standardError = Pipe()
        guard (try? p.run()) != nil else { return false }
        let out = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self); p.waitUntilExit()
        var rows: [(pid: Int, ppid: Int, cpu: Double, comm: String)] = []
        for line in out.split(separator: "\n") {
            let f = line.split(separator: " ", maxSplits: 3, omittingEmptySubsequences: true)
            guard f.count == 4, let pid = Int(f[0]), let ppid = Int(f[1]) else { continue }
            let cpu = f[2].split(separator: ":").reduce(0.0) { $0 * 60 + (Double($1) ?? 0) }
            rows.append((pid, ppid, cpu, String(f[3])))
        }
        let sessions = rows.filter { $0.comm.contains("/claude-code/") && $0.comm.hasSuffix("/claude") }
        let ids = Set(sessions.map(\.pid))
        var busy = rows.contains { ids.contains($0.ppid) }
        var seen: [Int: Double] = [:]
        for r in sessions {
            seen[r.pid] = r.cpu
            if let prev = lastCPU[r.pid], r.cpu - prev >= 0.06 { busy = true }   // >3% CPU over the last 2 s
        }
        lastCPU = seen
        return busy
    }

    func checkActivity() {
        let now = newestLogWrite().timeIntervalSinceNow > -8 || sessionsBusy()
        guard now != working else { return }
        working = now
        try? (working ? "working" : "idle").write(toFile: NSHomeDirectory() + "/Library/Caches/claudeusage-activity.txt", atomically: true, encoding: .utf8)
        if working {
            phase = 0
            if frames.isEmpty {   // one 1.4 s grow-and-shrink cycle, drawn once
                frames = (0..<16).map { starImage(scale: 1 + 0.3 * sin(Double($0) / 16 * 2 * .pi), working: true) }
            }
            anim = Timer.scheduledTimer(withTimeInterval: 0.09, repeats: true) { [weak self] _ in
                guard let self else { return }
                self.phase += 1
                self.item.button?.image = self.frames[Int(self.phase) % self.frames.count]
            }
            RunLoop.main.add(anim!, forMode: .common)
        } else {
            anim?.invalidate(); anim = nil
            item.button?.image = starImage(scale: 1, working: false)
        }
    }

    func starImage(scale: Double, working: Bool) -> NSImage {
        let size = NSSize(width: 18, height: 18)
        let img = NSImage(size: size, flipped: false) { r in
            let f = NSFont.systemFont(ofSize: 13 * scale, weight: .medium)
            let col: NSColor = working ? NSColor(red: 0.85, green: 0.47, blue: 0.34, alpha: 1) : .black
            let s = NSAttributedString(string: "✳", attributes: [.font: f, .foregroundColor: col])
            let sz = s.size()
            s.draw(at: NSPoint(x: (r.width - sz.width) / 2, y: (r.height - sz.height) / 2))
            return true
        }
        img.isTemplate = !working
        return img
    }

    func color(_ p: Double) -> NSColor { p >= 90 ? .systemRed : p >= 70 ? .systemOrange : .labelColor }

    func render() {
        let font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        let t = NSMutableAttributedString(string: " ", attributes: [.font: font])
        let shown = windows.prefix(2)
        if shown.isEmpty { t.append(NSAttributedString(string: "–", attributes: [.font: font])) }
        for (i, w) in shown.enumerated() {
            if i > 0 { t.append(NSAttributedString(string: " · ", attributes: [.font: font, .foregroundColor: NSColor.secondaryLabelColor])) }
            t.append(NSAttributedString(string: "\(Int(w.pct.rounded()))%", attributes: [.font: font, .foregroundColor: color(w.pct)]))
        }
        item.button?.attributedTitle = t
        let summary = status.isEmpty ? "✳" + t.string + "  " + windows.map { "\($0.label): \(Int($0.pct.rounded()))% — \(resetText($0.resets)) — \(tokenLines[$0.label] ?? "")" }.joined(separator: " | ") : status
        try? summary.write(toFile: NSHomeDirectory() + "/Library/Caches/claudeusage-status.txt", atomically: true, encoding: .utf8)
        item.button?.toolTip = "Claude usage — session · week"
        rebuildMenu()
    }

    func bar(_ p: Double) -> String {
        let n = max(0, min(20, Int((p / 5).rounded())))
        return String(repeating: "█", count: n) + String(repeating: "░", count: 20 - n)
    }

    func resetText(_ raw: Date?) -> String {
        guard let raw else { return "" }
        let d = Date(timeIntervalSince1970: (raw.timeIntervalSince1970 / 60).rounded() * 60)
        let f = enDF()
        f.dateFormat = Calendar.current.isDateInToday(d) ? "'today' h:mm a" : "EEEE h:mm a"
        let mins = Int(d.timeIntervalSinceNow / 60)
        let rel = mins < 60 ? "\(max(mins, 0))m" : mins < 1440 ? "\(mins / 60)h \(mins % 60)m" : "\(mins / 1440)d \((mins % 1440) / 60)h"
        return "Resets \(f.string(from: d))  (in \(rel))"
    }

    func rebuildMenu() {
        let m = NSMenu()
        if !status.isEmpty {
            m.addItem(withTitle: status, action: nil, keyEquivalent: "")
            if status.hasPrefix("Not connected") || status.hasPrefix("Login") {
                let rc = NSMenuItem(title: "Reconnect (macOS may ask for your password once)", action: #selector(reconnectAccount), keyEquivalent: "")
                rc.target = self; m.addItem(rc)
            }
            m.addItem(.separator())
        }
        for w in windows {
            let it = NSMenuItem()
            let s = rowText(w)
            it.attributedTitle = s
            it.action = #selector(noop); it.target = self
            m.addItem(it)
            m.addItem(.separator())
        }
        if let updated {
            let f = enDF(); f.timeStyle = .medium
            m.addItem(withTitle: "Updated \(f.string(from: updated))", action: nil, keyEquivalent: "")
        }
        let rf = NSMenuItem(title: "Refresh now", action: #selector(manualReload), keyEquivalent: "r"); rf.target = self; m.addItem(rf)
        let login = NSMenuItem(title: "Open at login", action: #selector(toggleLogin), keyEquivalent: "")
        login.target = self; login.state = FileManager.default.fileExists(atPath: agentPath) ? .on : .off
        m.addItem(login)
        m.addItem(NSMenuItem(title: "Quit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        item.menu = m
    }

    var agentPath: String { NSHomeDirectory() + "/Library/LaunchAgents/\(kAgentLabel).plist" }

    @objc func toggleLogin() {
        if FileManager.default.fileExists(atPath: agentPath) {
            try? FileManager.default.removeItem(atPath: agentPath)
        } else {
            let plist: [String: Any] = ["Label": kAgentLabel, "RunAtLoad": true,
                                        "ProgramArguments": ["/usr/bin/open", "-a", Bundle.main.bundlePath]]
            try? FileManager.default.createDirectory(atPath: NSHomeDirectory() + "/Library/LaunchAgents", withIntermediateDirectories: true)
            (plist as NSDictionary).write(toFile: agentPath, atomically: true)
        }
        rebuildMenu()
    }
}

if CommandLine.arguments.count > 2 && CommandLine.arguments[1] == "--snapshot" {
    // Renders the gadget (menu bar label + dropdown) with live data into a JPG.
    let out = CommandLine.arguments[2]
    let sem = DispatchSemaphore(value: 0)
    var ws: [Window] = []
    Task { ws = (try? await fetchUsage()) ?? []; sem.signal() }
    sem.wait()
    let a = App(); a.windows = ws; a.status = ""; a.updated = Date()
    a.tokenLines = Dictionary(uniqueKeysWithValues: ws.map { ($0.label, tokenLine($0)) })
    let rows = ws.map { a.rowText($0) }
    let pad: CGFloat = 16
    let W = max(300, (rows.map { $0.size().width }.max() ?? 0) + pad * 2 + 20)
    let H = rows.reduce(pad) { $0 + $1.size().height + 14 } + pad
    let img = NSImage(size: NSSize(width: W, height: H))
    img.lockFocus()
    NSAppearance(named: .darkAqua)!.performAsCurrentDrawingAppearance {
        NSColor(white: 0.09, alpha: 1).setFill(); NSRect(x: 0, y: 0, width: W, height: H).fill()
        NSColor(white: 0.16, alpha: 1).setFill()
        NSBezierPath(roundedRect: NSRect(x: 0, y: 0, width: W, height: H), xRadius: 10, yRadius: 10).fill()
        var y = H - pad
        for (i, r) in rows.enumerated() {
            y -= r.size().height
            r.draw(at: NSPoint(x: pad + 8, y: y))
            y -= 7
            if i < rows.count - 1 { NSColor(white: 0.3, alpha: 1).setFill(); NSRect(x: pad, y: y, width: W - pad * 2, height: 1).fill() }
            y -= 7
        }
    }
    img.unlockFocus()
    let rep = NSBitmapImageRep(data: img.tiffRepresentation!)!
    try! rep.representation(using: .jpeg, properties: [.compressionFactor: 0.92])!.write(to: URL(fileURLWithPath: out))
    exit(0)
}

let app = NSApplication.shared
let delegate = App()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
