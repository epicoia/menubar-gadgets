// Price menu bar gadget: BTC / ETH (Binance USDT perpetual) or a stock like TQQQ (Yahoo Finance).
// Settings live in Coin.swift (made by build.sh).

import AppKit

let kRest = URL(string: kStock ? "https://query1.finance.yahoo.com/v8/finance/chart/\(kSym)?interval=1m&range=1d&includePrePost=true"
                              : "https://fapi.binance.com/fapi/v1/ticker/24hr?symbol=\(kSym)")!
/// Yahoo refuses requests without a browser-like User-Agent.
let kRestReq: URLRequest = { var r = URLRequest(url: kRest); r.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent"); return r }()
let kEvery: TimeInterval = kStock ? 5 : 2
let kRef = kStock ? "Prev close" : "Today's open"     // what "Today" is measured from
let kStream = URL(string: "wss://fstream.binance.com/market/ws/\(kSym.lowercased())@ticker")!  // not used (REST polling)
let kAgentLabel = kBundle
// Today's daily candle (opens 00:00 UTC, same as Binance / TradingView "D").
let kDaily = URL(string: "https://fapi.binance.com/fapi/v1/klines?symbol=\(kSym)&interval=1d&limit=1")!

func fetchDayOpen(_ done: @escaping (Double) -> Void) {
    if kStock {   // stocks: measure from yesterday's close, like every broker app
        URLSession.shared.dataTask(with: kRestReq) { d, _, _ in if let d, let t = parseTicker(d) { done(t.open) } }.resume()
        return
    }
    URLSession.shared.dataTask(with: kDaily) { d, _, _ in
        guard let d, let a = try? JSONSerialization.jsonObject(with: d) as? [[Any]], let o = (a.first?[1] as? String).flatMap(Double.init) else { return }
        done(o)
    }.resume()
}

/// Green when the price is at/above today's open, red when below.
func dayColor(_ price: Double, _ open: Double?) -> NSColor {
    guard let open else { return .labelColor }
    return price >= open ? .systemGreen : .systemRed
}
func pctText(_ price: Double, _ open: Double) -> String {
    let p = (price - open) / open * 100
    return String(format: "%@%.2f%%", p >= 0 ? "+" : "−", abs(p))
}

/// Move since today's open in whole steps of kStep (a step counts only once reached).
/// Stocks (kStep 0): whole percent, +7%, −2%.
/// BTC (500): $0K, +$0.5K, +$1K…   ETH (10): $0, +$10, +$20…
func stepText(_ price: Double, _ open: Double) -> String {
    let d = price - open
    if kStep == 0 {
        let p = Int((d / open * 100).rounded())
        return p == 0 ? "0%" : (p > 0 ? "+" : "−") + "\(abs(p))%"
    }
    let steps = Int((abs(d) / kStep).rounded(.down))
    let v = Double(steps) * kStep
    let n: String
    if kStep >= 500 {
        let k = v / 1000
        n = (k == k.rounded() ? String(Int(k)) : String(format: "%.1f", k)) + "K"
    } else { n = String(Int(v)) }
    if steps == 0 { return "$" + n }
    return (d >= 0 ? "+" : "−") + "$" + n
}

/// Coin symbol in front of the price. ETH gets a drawn diamond logo; BTC uses the ₿ character.
func glyphPrefix(_ f: NSFont) -> NSMutableAttributedString {
    guard kGlyph == "Ξ" else {
        return NSMutableAttributedString(string: kGlyph + " ", attributes: [.font: f, .foregroundColor: kGlyphColor])
    }
    let h = (f.capHeight + 4).rounded(), w = (h * 0.62).rounded()
    let img = NSImage(size: NSSize(width: w, height: h), flipped: false) { _ in
        let light = NSColor(srgbRed: 0.72, green: 0.76, blue: 1, alpha: 1)
        let mid = NSColor(srgbRed: 0.53, green: 0.58, blue: 0.98, alpha: 1)
        let dark = NSColor(srgbRed: 0.38, green: 0.42, blue: 0.85, alpha: 1)
        func poly(_ pts: [(CGFloat, CGFloat)], _ c: NSColor) {
            let p = NSBezierPath(); p.move(to: NSPoint(x: pts[0].0 * w, y: pts[0].1 * h))
            for q in pts.dropFirst() { p.line(to: NSPoint(x: q.0 * w, y: q.1 * h)) }
            p.close(); c.setFill(); p.fill()
        }
        // Upper diamond: left/right faces, darker lower half.
        poly([(0.5, 1), (0, 0.49), (0.5, 0.37)], light)
        poly([(0.5, 1), (1, 0.49), (0.5, 0.37)], mid)
        poly([(0, 0.49), (0.5, 0.63), (0.5, 0.37)], mid)
        poly([(1, 0.49), (0.5, 0.63), (0.5, 0.37)], dark)
        // Lower chevron.
        poly([(0, 0.41), (0.5, 0.29), (0.5, 0)], light)
        poly([(1, 0.41), (0.5, 0.29), (0.5, 0)], mid)
        return true
    }
    let a = NSTextAttachment(); a.image = img
    a.bounds = NSRect(x: 0, y: ((f.capHeight - h) / 2).rounded(), width: w, height: h)
    let s = NSMutableAttributedString(attachment: a)
    s.append(NSAttributedString(string: " ", attributes: [.font: f]))
    return s
}

struct Ticker { var last, open, high, low, changePct, quoteVol: Double }

var stockSession = ""          // "Pre-market", "Market open", "After-hours", "Closed"
var stockClose: Double?        // last regular-hours price
func sessionName(_ m: [String: Any]) -> String {
    guard let tp = m["currentTradingPeriod"] as? [String: Any] else { return "" }
    let now = Date().timeIntervalSince1970
    func inP(_ k: String) -> Bool {
        guard let p = tp[k] as? [String: Any], let a = (p["start"] as? NSNumber)?.doubleValue, let b = (p["end"] as? NSNumber)?.doubleValue else { return false }
        return now >= a && now < b
    }
    return inP("pre") ? "Pre-market" : inP("regular") ? "Market open" : inP("post") ? "After-hours" : "Closed (overnight)"
}

func parseTicker(_ data: Data) -> Ticker? {
    guard let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
    if kStock {
        guard let r = ((j["chart"] as? [String: Any])?["result"] as? [[String: Any]])?.first,
              let m = r["meta"] as? [String: Any], let reg = (m["regularMarketPrice"] as? NSNumber)?.doubleValue else { return nil }
        func v(_ k: String) -> Double? { (m[k] as? NSNumber)?.doubleValue }
        let prev = v("chartPreviousClose") ?? v("previousClose") ?? reg
        // Latest 1-minute price including pre-market and after-hours (regularMarketPrice is regular hours only).
        var c = reg
        if let closes = ((r["indicators"] as? [String: Any])?["quote"] as? [[String: Any]])?.first?["close"] as? [Any],
           let lastX = closes.last(where: { $0 is NSNumber }) as? NSNumber { c = lastX.doubleValue }
        stockSession = sessionName(m)
        stockClose = (m["regularMarketPrice"] as? NSNumber)?.doubleValue
        return Ticker(last: c, open: prev, high: v("regularMarketDayHigh") ?? c, low: v("regularMarketDayLow") ?? c,
                      changePct: (c - prev) / prev * 100, quoteVol: v("regularMarketVolume") ?? 0)
    }
    return parseTicker(j)
}

func parseTicker(_ j: [String: Any]) -> Ticker? {
    // Stream uses short keys (c,o,h,l,P,q); REST uses long ones.
    func d(_ a: String, _ b: String) -> Double? { ((j[a] ?? j[b]) as? String).flatMap(Double.init) }
    guard let c = d("c", "lastPrice") else { return nil }
    return Ticker(last: c, open: d("o", "openPrice") ?? c, high: d("h", "highPrice") ?? c, low: d("l", "lowPrice") ?? c,
                  changePct: d("P", "priceChangePercent") ?? 0, quoteVol: d("q", "quoteVolume") ?? 0)
}

let priceFmt: NumberFormatter = {
    let f = NumberFormatter(); f.numberStyle = .decimal; f.locale = Locale(identifier: "en_US")
    f.minimumFractionDigits = kStock ? 2 : 1; f.maximumFractionDigits = kStock ? 2 : 1; return f
}()
func fmt(_ v: Double) -> String { priceFmt.string(from: v as NSNumber) ?? String(v) }

final class App: NSObject, NSApplicationDelegate, URLSessionWebSocketDelegate {
    var item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    var ticker: Ticker?
    var lastPrice: Double?
    var socket: URLSessionWebSocketTask?
    var session: URLSession!
    var connected = false
    var lastUpdate = Date.distantPast
    var dayOpen: Double?

    func applicationDidFinishLaunching(_ n: Notification) {
        session = URLSession(configuration: .default, delegate: self, delegateQueue: .main)
        // Fixed spot: macOS remembers where the icon sits (no auto-moving).
        item.autosaveName = Bundle.main.bundleIdentifier ?? "gadget"
        item.button?.title = "\(kGlyph) …"
        rebuildMenu()
        fetchRest()
        refreshDayOpen()
        Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in self?.refreshDayOpen() }
        // One small request every 2 s (lighter than a live stream). Mark offline after 15 s without data.
        Timer.scheduledTimer(withTimeInterval: kEvery, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.fetchRest()
            if Date().timeIntervalSince(self.lastUpdate) > 15, self.connected { self.connected = false; self.render() }
        }
    }

    // MARK: Data
    func refreshDayOpen() { fetchDayOpen { o in DispatchQueue.main.async { self.dayOpen = o; self.render() } } }

    func fetchRest() {
        URLSession.shared.dataTask(with: kRestReq) { [weak self] d, _, _ in
            guard let d, let t = parseTicker(d) else { return }
            DispatchQueue.main.async { self?.connected = true; self?.apply(t) }
        }.resume()
    }

    func connect() {
        socket = session.webSocketTask(with: kStream)
        socket?.resume()
        receive()
    }

    func reconnect() {
        socket?.cancel(with: .goingAway, reason: nil)
        connected = false
        render()
        fetchRest()
        connect()
    }

    func receive() {
        socket?.receive { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(.string(let s)):
                if let j = try? JSONSerialization.jsonObject(with: Data(s.utf8)) as? [String: Any], let t = parseTicker(j) {
                    DispatchQueue.main.async { self.connected = true; self.apply(t) }
                }
                self.receive()
            case .success: self.receive()
            case .failure:
                DispatchQueue.main.asyncAfter(deadline: .now() + 3) { self.reconnect() }
            }
        }
    }

    func apply(_ t: Ticker) {
        lastPrice = t.last
        ticker = t
        lastUpdate = Date()
        render()
    }

    // MARK: UI
    func render() {
        guard let t = ticker else { return }
        let f = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        let s = glyphPrefix(f)
        let col = dayColor(t.last, dayOpen)
        s.append(NSAttributedString(string: fmt(t.last), attributes: [.font: f, .foregroundColor: col]))
        if let o = dayOpen {
            s.append(NSAttributedString(string: "  " + stepText(t.last, o),
                                        attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular), .foregroundColor: col]))
        }
        if !connected { s.append(NSAttributedString(string: " ⚠︎", attributes: [.font: f, .foregroundColor: NSColor.secondaryLabelColor])) }
        item.button?.attributedTitle = s
        if item.menu?.highlightedItem == nil { rebuildMenu() }
        try? "\(fmt(t.last)) open=\(dayOpen ?? 0) connected=\(connected)".write(toFile: NSHomeDirectory() + "/Library/Caches/\(kBundle)-status.txt", atomically: true, encoding: .utf8)
    }

    func rowText(_ title: String, _ value: String, _ color: NSColor = .labelColor) -> NSAttributedString {
        let s = NSMutableAttributedString(string: title + "  ", attributes: [.font: NSFont.menuFont(ofSize: 13), .foregroundColor: NSColor.labelColor])
        s.append(NSAttributedString(string: value, attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .semibold), .foregroundColor: color]))
        return s
    }

    @objc func noop() {}

    func rebuildMenu() {
        let m = NSMenu()
        let small: [NSAttributedString.Key: Any] = [.font: NSFont.menuFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor]
        func add(_ a: NSAttributedString) { let it = NSMenuItem(); it.attributedTitle = a; it.action = #selector(noop); it.target = self; m.addItem(it) }
        add(NSAttributedString(string: kStock ? "\(kSym) · Nasdaq (Yahoo Finance)" : "\(kSym) Perpetual · Binance", attributes: small))
        if let t = ticker {
            add(rowText("Price", fmt(t.last), dayColor(t.last, dayOpen)))
            if let o = dayOpen {
                let d = t.last - o
                add(rowText("Today", String(format: "%@%@  (%@)", d >= 0 ? "+" : "−", fmt(abs(d)), pctText(t.last, o)), dayColor(t.last, o)))
                add(rowText(kRef, fmt(o)))
                if kStock, let rc = stockClose, stockSession != "Market open", abs(rc - o) > 0.001 { add(rowText("Today's close", fmt(rc))) }
                if kStock, !stockSession.isEmpty { add(rowText("Session", stockSession)) }
                m.addItem(.separator())
            }
            let ch = t.last - t.open
            if !kStock {   // for stocks this is the same as "Today"
                add(rowText("24h change", String(format: "%@%@  (%@%.2f%%)", ch >= 0 ? "+" : "−", fmt(abs(ch)), t.changePct >= 0 ? "+" : "−", abs(t.changePct)),
                            t.changePct >= 0 ? .systemGreen : .systemRed))
            }
            add(rowText(kStock ? "Day high" : "24h high", fmt(t.high)))
            add(rowText(kStock ? "Day low" : "24h low", fmt(t.low)))
            add(rowText(kStock ? "Volume" : "24h volume", (kStock ? String(format: "%.1fM shares", t.quoteVol / 1e6) : String(format: "$%.2fB", t.quoteVol / 1e9))))
            m.addItem(.separator())
            add(NSAttributedString(string: connected ? "Live · updates every \(Int(kEvery)) s" : "Offline — retrying…", attributes: small))
        } else {
            add(NSAttributedString(string: "Connecting to Binance…", attributes: small))
        }
        m.addItem(.separator())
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

// --snapshot <file.jpg>: draw the menu bar label + dropdown with live data, for previews.
if CommandLine.arguments.count > 2 && CommandLine.arguments[1] == "--snapshot" {
    let sem = DispatchSemaphore(value: 0); var tk: Ticker?
    URLSession.shared.dataTask(with: kRestReq) { d, _, _ in
        if let d { tk = parseTicker(d) }
        sem.signal()
    }.resume()
    sem.wait()
    guard let t = tk else { exit(1) }
    var dop: Double?
    let sem2 = DispatchSemaphore(value: 0)
    fetchDayOpen { dop = $0; sem2.signal() }
    _ = sem2.wait(timeout: .now() + 10)
    let a = App(); a.ticker = t; a.connected = true
    let ch = t.last - t.open
    let dcol = dayColor(t.last, dop), o = dop ?? t.last
    let lines: [NSAttributedString] = [NSAttributedString?](arrayLiteral:
        a.rowText("Price", fmt(t.last), dcol),
        a.rowText("Today", String(format: "%@%@  (%@)", t.last >= o ? "+" : "−", fmt(abs(t.last - o)), pctText(t.last, o)), dcol),
        a.rowText(kRef, fmt(o)),
        kStock && stockSession != "Market open" ? stockClose.flatMap { abs($0 - o) > 0.001 ? a.rowText("Today's close", fmt($0)) : nil } : nil,
        kStock && !stockSession.isEmpty ? a.rowText("Session", stockSession) : nil,
        kStock ? nil : a.rowText("24h change", String(format: "%@%@  (%@%.2f%%)", ch >= 0 ? "+" : "−", fmt(abs(ch)), t.changePct >= 0 ? "+" : "−", abs(t.changePct)), t.changePct >= 0 ? .systemGreen : .systemRed),
        a.rowText(kStock ? "Day high" : "24h high", fmt(t.high)), a.rowText(kStock ? "Day low" : "24h low", fmt(t.low)),
        a.rowText(kStock ? "Volume" : "24h volume", (kStock ? String(format: "%.1fM shares", t.quoteVol / 1e6) : String(format: "$%.2fB", t.quoteVol / 1e9))))
        .compactMap { $0 }
    let W: CGFloat = 340, lineH: CGFloat = 24, barH: CGFloat = 30
    let H = barH + 40 + CGFloat(lines.count) * lineH + 30
    let img = NSImage(size: NSSize(width: W, height: H))
    img.lockFocus()
    NSAppearance(named: .darkAqua)!.performAsCurrentDrawingAppearance {
        NSColor(white: 0.09, alpha: 1).setFill(); NSRect(x: 0, y: 0, width: W, height: H).fill()
        NSColor(white: 0.18, alpha: 1).setFill(); NSRect(x: 0, y: H - barH, width: W, height: barH).fill()
        let f = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .medium)
        let title = glyphPrefix(f)
        title.append(NSAttributedString(string: fmt(t.last), attributes: [.font: f, .foregroundColor: dcol]))
        title.append(NSAttributedString(string: "  " + stepText(t.last, o),
                                        attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular), .foregroundColor: dcol]))
        title.draw(at: NSPoint(x: (W - title.size().width) / 2, y: H - barH + (barH - title.size().height) / 2))
        NSColor(white: 0.16, alpha: 1).setFill()
        NSBezierPath(roundedRect: NSRect(x: 8, y: 8, width: W - 16, height: H - barH - 16), xRadius: 10, yRadius: 10).fill()
        var y = H - barH - 34
        NSAttributedString(string: kStock ? "\(kSym) · Nasdaq (Yahoo Finance)" : "\(kSym) Perpetual · Binance", attributes: [.font: NSFont.menuFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor]).draw(at: NSPoint(x: 24, y: y))
        for l in lines { y -= lineH; l.draw(at: NSPoint(x: 24, y: y)) }
        NSAttributedString(string: "Live · updates every \(Int(kEvery)) s", attributes: [.font: NSFont.menuFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor]).draw(at: NSPoint(x: 24, y: 18))
    }
    img.unlockFocus()
    let rep = NSBitmapImageRep(data: img.tiffRepresentation!)!
    try! rep.representation(using: .jpeg, properties: [.compressionFactor: 0.92])!.write(to: URL(fileURLWithPath: CommandLine.arguments[2]))
    exit(0)
}

let app = NSApplication.shared
let delegate = App()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
