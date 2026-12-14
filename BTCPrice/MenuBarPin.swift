// MenuBarPin — keeps this app's menu bar icon at the far left of the icon area.
// macOS puts newly launched icons to the left of existing ones; every 3 s we look at the
// menu bar icons on our screen and, if anything sits to our left, we remove our icon and
// add it again, which puts it back at the far left.
// `allowed` = how many icons may sit to our left (1 for the Claude gadget, so BTC can stay first).

import AppKit

final class MenuBarPin {
    let allowedLeft: () -> Int
    let item: () -> NSStatusItem?
    let readd: () -> Void
    private var recent: [Date] = []
    /// How many icons stay left of a freshly added icon: macOS pins those there
    /// (new icons can't get past them), so they don't count.
    private var pinned = 0
    private var learned = false

    init(allowedLeft: @escaping () -> Int, item: @escaping () -> NSStatusItem?, readd: @escaping () -> Void) {
        self.allowedLeft = allowedLeft; self.item = item; self.readd = readd
        Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in self?.check() }
    }

    func check() {
        guard let win = item()?.button?.window, let screen = win.screen else { return }
        guard let left = iconsLeft(of: win, on: screen) else { return }
        // A pinned icon was moved away (e.g. ⌘-dragged to the right): stop leaving room for it.
        if learned && left < pinned { pinned = left }
        guard left > pinned + allowedLeft() else { return }
        // Don't fight forever with another app doing the same thing: at most 4 moves a minute.
        recent = recent.filter { $0.timeIntervalSinceNow > -60 }
        guard recent.count < 4 else { return }
        recent.append(Date())
        for k in UserDefaults.standard.dictionaryRepresentation().keys where k.hasPrefix("NSStatusItem Preferred Position") {
            UserDefaults.standard.removeObject(forKey: k)
        }
        readd()
        // Whatever is still left of us right after re-adding is pinned by macOS.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self, let w = self.item()?.button?.window, let sc = w.screen, let n = self.iconsLeft(of: w, on: sc) else { return }
            self.pinned = self.learned ? min(self.pinned, n) : n
            self.learned = true
        }
    }

    func iconsLeft(of win: NSWindow, on screen: NSScreen) -> Int? {
        let myX = win.frame.minX, sf = screen.frame
        let all = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        let left = all.filter { w in
            guard (w[kCGWindowLayer as String] as? Int) == 25, let b = w[kCGWindowBounds as String] as? [String: Any],
                  let x = (b["X"] as? NSNumber)?.doubleValue else { return false }
            return x >= sf.minX && x < myX - 1
        }.count
        return left
    }
}

/// True if the other gadget (by bundle id) is running.
func isRunning(_ bundleID: String) -> Bool {
    !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty
}
