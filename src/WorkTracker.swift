import Cocoa
import WebKit

// Tiny native shell around ~/.worktracker/index.html: own window, own Dock icon, no browser.
// The page talks to it through window.webkit.messageHandlers.wt:
//   {type:"theme", value:"dark"|"light"}   -> window appearance follows the page theme
//   {type:"pickApp"}                       -> shows a file dialog, answers with window.wtPicked({label, match, icon, color})
//   {type:"findIcons", apps:[{id, names}]} -> looks the apps up in /Applications, answers with window.wtIcons({id:{icon, color}})
//   {type:"siteIcons", sites:[{id, domain}]} -> downloads each site's own icon, answers with window.wtIcons({id:{icon, color}})
//   {type:"saveConf", text:"..."}          -> writes apps.conf, rebuilds data.js, then calls window.wtReload()

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, WKScriptMessageHandler {
    var window: NSWindow!
    var web: WKWebView!

    let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".worktracker")

    func applicationDidFinishLaunching(_ notification: Notification) {
        let index = dir.appendingPathComponent("index.html")

        let config = WKWebViewConfiguration()
        config.userContentController.add(self, name: "wt")
        web = WKWebView(frame: NSRect(x: 0, y: 0, width: 480, height: 780), configuration: config)
        web.autoresizingMask = [.width, .height]

        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 780),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable],
                          backing: .buffered, defer: false)
        window.title = "Work Tracker"
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 380, height: 520)
        window.contentView = web
        window.delegate = self
        window.center()
        window.setFrameAutosaveName("WorkTrackerMain")
        applyTheme(nil)

        web.loadFileURL(index, allowingReadAccessTo: dir)
        buildMenu()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    // MARK: page -> native

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == "wt",
              let body = message.body as? [String: Any],
              let type = body["type"] as? String else { return }
        switch type {
        case "theme":
            if let value = body["value"] as? String { applyTheme(value) }
        case "pickApp":
            pickApp()
        case "findIcons":
            if let apps = body["apps"] as? [[String: Any]] { findIcons(apps) }
        case "siteIcons":
            if let sites = body["sites"] as? [[String: Any]] { siteIcons(sites) }
        case "saveConf":
            if let text = body["text"] as? String { saveConf(text) }
        default:
            break
        }
    }

    func applyTheme(_ t: String?) {
        var dark = false
        if t == "dark" {
            window.appearance = NSAppearance(named: .darkAqua)
            dark = true
        } else if t == "light" {
            window.appearance = NSAppearance(named: .aqua)
        } else {
            window.appearance = nil
            dark = window.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        }
        window.backgroundColor = dark
            ? NSColor(srgbRed: 0.071, green: 0.071, blue: 0.078, alpha: 1)
            : NSColor(srgbRed: 0.980, green: 0.980, blue: 0.976, alpha: 1)
    }

    func pickApp() {
        let panel = NSOpenPanel()
        panel.title = "Выбери приложение"
        panel.prompt = "Добавить"
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowedFileTypes = ["app"]
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self = self, response == .OK, let url = panel.url else { return }
            let bundle = Bundle(url: url)
            var names: [String] = []
            func add(_ s: String?) {
                if let s = s, !s.isEmpty, !names.contains(s) { names.append(s) }
            }
            // the name macOS reports for the frontmost app can be any of these
            add(bundle?.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
            add(bundle?.object(forInfoDictionaryKey: "CFBundleName") as? String)
            let fileName = url.deletingPathExtension().lastPathComponent
            add(fileName)
            var payload: [String: String] = ["label": fileName, "match": names.joined(separator: "~")]
            if let info = self.iconInfo(for: url, key: fileName) {
                payload["icon"] = info.path
                payload["color"] = info.color
            }
            if let data = try? JSONSerialization.data(withJSONObject: payload),
               let json = String(data: data, encoding: .utf8) {
                self.web.evaluateJavaScript("window.wtPicked && window.wtPicked(\(json))", completionHandler: nil)
            }
        }
    }

    // MARK: icons

    // same normalisation as norm() in build.sh and index.html: no case, years, versions or "beta"
    func norm(_ s: String) -> String {
        var t = s.lowercased()
        t = t.replacingOccurrences(of: "\\([^)]*\\)", with: " ", options: .regularExpression)
        t = t.replacingOccurrences(of: "beta|prerelease|pre-release", with: " ", options: .regularExpression)
        t = t.replacingOccurrences(of: "[0-9]+([._-][0-9]+)*", with: " ", options: .regularExpression)
        t = t.replacingOccurrences(of: "[ \\t]+", with: " ", options: .regularExpression)
        return t.trimmingCharacters(in: .whitespaces)
    }

    func stableHash(_ s: String) -> UInt32 {
        var h: UInt32 = 5381
        for u in s.unicodeScalars {
            h = (h &* 33) &+ u.value
        }
        return h
    }

    // draws the app's icon into a 64x64 bitmap
    func iconBitmap(for url: URL) -> NSBitmapImageRep? {
        return bitmap(of: NSWorkspace.shared.icon(forFile: url.path))
    }

    func bitmap(of image: NSImage) -> NSBitmapImageRep? {
        let px = 64
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px,
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        rep.size = NSSize(width: px, height: px)
        guard let ctx = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = ctx
        ctx.imageInterpolation = .high
        image.draw(in: NSRect(x: 0, y: 0, width: px, height: px), from: .zero, operation: .copy, fraction: 1.0)
        NSGraphicsContext.restoreGraphicsState()
        return rep
    }

    // the most vivid color of the icon, as #rrggbb
    func dominantColor(_ rep: NSBitmapImageRep) -> String {
        guard let data = rep.bitmapData else { return "" }
        let w = rep.pixelsWide, h = rep.pixelsHigh, bpr = rep.bytesPerRow, spp = rep.samplesPerPixel
        var sr = 0.0, sg = 0.0, sb = 0.0, sw = 0.0
        for y in 0..<h {
            for x in 0..<w {
                let i = y * bpr + x * spp
                let a = Double(data[i + 3]) / 255.0
                if a < 0.5 { continue }
                let r = min(1.0, Double(data[i]) / 255.0 / a)
                let g = min(1.0, Double(data[i + 1]) / 255.0 / a)
                let b = min(1.0, Double(data[i + 2]) / 255.0 / a)
                let mx = max(r, max(g, b)), mn = min(r, min(g, b))
                let sat = mx == 0 ? 0.0 : (mx - mn) / mx
                let wgt = sat * sat * mx
                sr += r * wgt; sg += g * wgt; sb += b * wgt; sw += wgt
            }
        }
        if sw < 1.0 { return "" }
        func hex(_ v: Double) -> String { return String(format: "%02x", Int(max(0, min(255, (v / sw) * 255)))) }
        return "#" + hex(sr) + hex(sg) + hex(sb)
    }

    // saves the icon as ~/.worktracker/icons/ic-<hash>.png, returns its relative path and main color
    func iconInfo(for url: URL, key: String) -> (path: String, color: String)? {
        guard let rep = iconBitmap(for: url) else { return nil }
        return saveBitmap(rep, key: key)
    }

    func saveBitmap(_ rep: NSBitmapImageRep, key: String) -> (path: String, color: String)? {
        guard let png = rep.representation(using: .png, properties: [:]) else { return nil }
        let name = "ic-" + String(format: "%08x", stableHash(key)) + ".png"
        let folder = dir.appendingPathComponent("icons")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        do {
            try png.write(to: folder.appendingPathComponent(name), options: .atomic)
        } catch {
            return nil
        }
        return ("icons/" + name, dominantColor(rep))
    }

    // every .app in /Applications and ~/Applications, up to one folder deep (Adobe keeps its apps in folders)
    func installedApps() -> [(url: URL, names: [String])] {
        var out: [(url: URL, names: [String])] = []
        let roots = [URL(fileURLWithPath: "/Applications"),
                     FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications")]
        for root in roots {
            guard let en = FileManager.default.enumerator(at: root,
                                                          includingPropertiesForKeys: nil,
                                                          options: [.skipsPackageDescendants, .skipsHiddenFiles]) else { continue }
            for case let url as URL in en {
                if url.pathExtension == "app" {
                    var names = [norm(url.deletingPathExtension().lastPathComponent)]
                    if let b = Bundle(url: url) {
                        for k in ["CFBundleDisplayName", "CFBundleName"] {
                            if let s = b.object(forInfoDictionaryKey: k) as? String { names.append(norm(s)) }
                        }
                    }
                    out.append((url: url, names: names.filter { $0.count >= 3 }))
                } else if en.level >= 2 {
                    en.skipDescendants()
                }
            }
        }
        return out
    }

    func findIcons(_ requests: [[String: Any]]) {
        DispatchQueue.global().async {
            let candidates = self.installedApps()
            var result: [String: [String: String]] = [:]
            for r in requests {
                guard let id = r["id"] as? String, let names = r["names"] as? [String] else { continue }
                let wanted = names.map { self.norm($0) }.filter { $0.count >= 3 }
                var bestURL: URL? = nil
                var bestLen = Int.max
                for c in candidates {
                    var hit = false
                    for w in wanted {
                        for n in c.names {
                            if n.contains(w) || w.contains(n) { hit = true }
                        }
                    }
                    let len = c.url.deletingPathExtension().lastPathComponent.count
                    if hit && len < bestLen {
                        bestURL = c.url
                        bestLen = len
                    }
                }
                if let u = bestURL,
                   let info = self.iconInfo(for: u, key: u.deletingPathExtension().lastPathComponent) {
                    result[id] = ["icon": info.path, "color": info.color]
                }
            }
            if let data = try? JSONSerialization.data(withJSONObject: result),
               let json = String(data: data, encoding: .utf8) {
                DispatchQueue.main.async {
                    self.web.evaluateJavaScript("window.wtIcons && window.wtIcons(\(json))", completionHandler: nil)
                }
            }
        }
    }

    // MARK: website icons

    func fetchSync(_ url: URL) -> Data? {
        guard url.scheme == "https" else { return nil }
        var req = URLRequest(url: url, timeoutInterval: 6)
        req.setValue("Mozilla/5.0 (Macintosh) WorkTracker", forHTTPHeaderField: "User-Agent")
        let sem = DispatchSemaphore(value: 0)
        var out: Data? = nil
        URLSession.shared.dataTask(with: req) { data, resp, _ in
            if let h = resp as? HTTPURLResponse, h.statusCode < 400 { out = data }
            sem.signal()
        }.resume()
        _ = sem.wait(timeout: .now() + 8)
        return out
    }

    func attr(_ name: String, in tag: String) -> String? {
        guard let re = try? NSRegularExpression(pattern: name + "\\s*=\\s*[\"']([^\"']+)[\"']", options: [.caseInsensitive]) else { return nil }
        let ns = tag as NSString
        guard let m = re.firstMatch(in: tag, range: NSRange(location: 0, length: ns.length)), m.numberOfRanges > 1 else { return nil }
        return ns.substring(with: m.range(at: 1))
    }

    // icons a page declares in <link rel="...icon...">, touch icons first (they are bigger)
    func declaredIcons(html: String, base: URL) -> [URL] {
        guard let tagRe = try? NSRegularExpression(pattern: "<link\\b[^>]*>", options: [.caseInsensitive]) else { return [] }
        let ns = html as NSString
        var touch: [URL] = [], plain: [URL] = []
        for m in tagRe.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
            let tag = ns.substring(with: m.range)
            guard let rel = attr("rel", in: tag)?.lowercased(),
                  let href = attr("href", in: tag),
                  let u = URL(string: href, relativeTo: base)?.absoluteURL else { continue }
            if rel.contains("apple-touch-icon") { touch.append(u) } else if rel.contains("icon") { plain.append(u) }
        }
        return touch + plain
    }

    func faviconImage(domain: String) -> NSImage? {
        guard let home = URL(string: "https://" + domain + "/") else { return nil }
        var candidates: [URL] = []
        if let page = fetchSync(home) {
            let head = page.prefix(200_000)
            let html = String(data: head, encoding: .utf8) ?? String(data: head, encoding: .isoLatin1) ?? ""
            candidates += declaredIcons(html: html, base: home)
        }
        if let u = URL(string: "https://" + domain + "/favicon.ico") { candidates.append(u) }
        for u in candidates.prefix(5) {
            if let d = fetchSync(u), let img = NSImage(data: d), img.size.width > 0 { return img }
        }
        return nil
    }

    func siteIcons(_ requests: [[String: Any]]) {
        DispatchQueue.global().async {
            var result: [String: [String: String]] = [:]
            for r in requests {
                guard let id = r["id"] as? String, let domain = r["domain"] as? String,
                      domain.range(of: "^[a-z0-9.-]+$", options: .regularExpression) != nil else { continue }
                if let img = self.faviconImage(domain: domain),
                   let rep = self.bitmap(of: img),
                   let info = self.saveBitmap(rep, key: "site:" + domain) {
                    result[id] = ["icon": info.path, "color": info.color]
                }
            }
            if let data = try? JSONSerialization.data(withJSONObject: result),
               let json = String(data: data, encoding: .utf8) {
                DispatchQueue.main.async {
                    self.web.evaluateJavaScript("window.wtIcons && window.wtIcons(\(json))", completionHandler: nil)
                }
            }
        }
    }

    func saveConf(_ text: String) {
        let conf = dir.appendingPathComponent("apps.conf")
        do {
            try text.write(to: conf, atomically: true, encoding: .utf8)
        } catch {
            return
        }
        let script = dir.appendingPathComponent("build.sh").path
        DispatchQueue.global().async {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/bin/bash")
            p.arguments = [script, "--wait"]
            try? p.run()
            p.waitUntilExit()
            DispatchQueue.main.async {
                self.web.evaluateJavaScript("window.wtReload && window.wtReload()", completionHandler: nil)
            }
        }
    }

    // MARK: window and menu

    @objc func reloadPage() {
        web.reload()
    }

    func buildMenu() {
        let main = NSMenu()

        let appItem = NSMenuItem()
        main.addItem(appItem)
        let appMenu = NSMenu()
        appItem.submenu = appMenu
        appMenu.addItem(withTitle: "Hide Work Tracker", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(NSMenuItem.separator())
        appMenu.addItem(withTitle: "Quit Work Tracker", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")

        let viewItem = NSMenuItem()
        main.addItem(viewItem)
        let viewMenu = NSMenu(title: "View")
        viewItem.submenu = viewMenu
        viewMenu.addItem(withTitle: "Reload", action: #selector(reloadPage), keyEquivalent: "r")

        let winItem = NSMenuItem()
        main.addItem(winItem)
        let winMenu = NSMenu(title: "Window")
        winItem.submenu = winMenu
        winMenu.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        winMenu.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")

        NSApp.mainMenu = main
        NSApp.windowsMenu = winMenu
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        return true
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        window.makeKeyAndOrderFront(nil)
        return true
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()

