import AppKit

/// Aktualizácie z GitHub Releases priamo v aplikácii.
/// Súbor sa sťahuje bez karantény, takže nová verzia sa otvorí aj na najnovšom macOS bez Terminálu.
final class Updater: NSObject {
    static let shared = Updater()
    private let latestAPI = URL(string: "https://api.github.com/repos/s6f8ws6nmf-wq/VimeoViewer/releases/latest")!
    private let lastCheckKey = "lastUpdateCheck"

    var currentVersion: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0" }

    private var pendingDMG: String?
    private var pendingVersion: String?
    private var busy = false
    private var timer: Timer?

    /// Automatická kontrola: pri spustení a potom každých 6 hodín. Nová verzia sa stiahne sama na pozadí.
    func checkInBackground() {
        check(userInitiated: false)
        if timer == nil {
            timer = Timer.scheduledTimer(withTimeInterval: 6 * 3600, repeats: true) { [weak self] _ in self?.check(userInitiated: false) }
        }
    }

    @objc func checkNow(_ sender: Any?) { check(userInitiated: true) }

    private func check(userInitiated: Bool) {
        if let v = pendingVersion { askRestart(version: v); return }
        guard !busy else { return }
        busy = true
        var req = URLRequest(url: latestAPI)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("VimeoViewer", forHTTPHeaderField: "User-Agent")
        URLSession.shared.dataTask(with: req) { data, _, error in
            DispatchQueue.main.async {
                UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: self.lastCheckKey)
                guard let d = data, let j = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any],
                      let tag = j["tag_name"] as? String else {
                    self.busy = false
                    if userInitiated { self.alert("Aktualizácie sa nepodarilo overiť", error?.localizedDescription ?? "Skúste to neskôr.") }
                    return
                }
                let latest = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
                let assets = j["assets"] as? [[String: Any]] ?? []
                let dmg = assets.first(where: { ($0["name"] as? String) == "VimeoViewer.dmg" })?["browser_download_url"] as? String
                if Updater.isNewer(latest, than: self.currentVersion), let s = dmg, let url = URL(string: s) {
                    self.download(url, version: latest, showProgress: userInitiated)
                } else {
                    self.busy = false
                    if userInitiated { self.alert("Máte najnovšiu verziu", "Vimeo Viewer \(self.currentVersion) je aktuálny.") }
                }
            }
        }.resume()
    }

    /// Nová verzia je stiahnutá – reštartovať hneď, alebo ju nainštalovať pri zatvorení aplikácie.
    private func askRestart(version: String) {
        let a = NSAlert()
        a.messageText = "Nová verzia \(version) je pripravená"
        a.informativeText = "Aktualizácia sa stiahla na pozadí. Reštartovať aplikáciu teraz? Ak nie, nainštaluje sa sama pri zatvorení aplikácie."
        a.addButton(withTitle: "Reštartovať teraz")
        a.addButton(withTitle: "Pri zatvorení")
        let handle: (NSApplication.ModalResponse) -> Void = { [weak self] r in
            if r == .alertFirstButtonReturn, let dmg = self?.pendingDMG { self?.install(dmg: dmg, relaunch: true) }
        }
        if let w = NSApp.mainWindow ?? NSApp.windows.first(where: { $0.isVisible }) { a.beginSheetModal(for: w, completionHandler: handle) }
        else { NSApp.activate(ignoringOtherApps: true); handle(a.runModal()) }
    }

    /// Volá sa pri ukončení aplikácie – nainštaluje stiahnutú aktualizáciu bez opätovného spustenia.
    func installOnQuit() {
        guard let dmg = pendingDMG else { return }
        pendingDMG = nil
        install(dmg: dmg, relaunch: false)
    }

    static func isNewer(_ a: String, than b: String) -> Bool {
        let pa = a.split(separator: ".").map { Int($0) ?? 0 }
        let pb = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(pa.count, pb.count) {
            let x = i < pa.count ? pa[i] : 0, y = i < pb.count ? pb[i] : 0
            if x != y { return x > y }
        }
        return false
    }

    private var progressWindow: NSWindow?

    private func download(_ url: URL, version: String, showProgress: Bool) {
        let bar = NSProgressIndicator()
        bar.isIndeterminate = true
        bar.style = .bar
        bar.startAnimation(nil)
        let label = NSTextField(labelWithString: "Sťahujem Vimeo Viewer \(version)…")
        let stack = NSStackView(views: [label, bar])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.edgeInsets = NSEdgeInsets(top: 18, left: 20, bottom: 18, right: 20)
        bar.widthAnchor.constraint(equalToConstant: 320).isActive = true
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 360, height: 90), styleMask: [.titled], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.title = "Aktualizácia"
        w.contentView = stack
        w.center()
        if showProgress { w.makeKeyAndOrderFront(nil) }
        progressWindow = w

        URLSession.shared.downloadTask(with: url) { tmp, resp, error in
            var dmgPath: String?
            if let t = tmp, (resp as? HTTPURLResponse)?.statusCode ?? 0 < 400 {
                let dest = FileManager.default.temporaryDirectory.appendingPathComponent("VimeoViewer-update.dmg")
                try? FileManager.default.removeItem(at: dest)
                if (try? FileManager.default.moveItem(at: t, to: dest)) != nil { dmgPath = dest.path }
            }
            DispatchQueue.main.async {
                self.progressWindow?.close()
                self.busy = false
                guard let dmg = dmgPath else {
                    Diagnostics.shared.log("Aktualizácie", error?.localizedDescription ?? "sťahovanie zlyhalo")
                    if showProgress { self.alert("Aktualizácia zlyhala", error?.localizedDescription ?? "Súbor sa nepodarilo stiahnuť.") }
                    return
                }
                self.pendingDMG = dmg
                self.pendingVersion = version
                self.askRestart(version: version)
            }
        }.resume()
    }

    /// Po ukončení aplikácie pomocný skript nahradí aplikáciu novou verziou a znova ju spustí.
    /// Spustí príkaz a vráti (kód, výstup).
    @discardableResult
    private func sh(_ args: [String]) -> (Int32, String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: args[0])
        p.arguments = Array(args.dropFirst())
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        do { try p.run() } catch { return (-1, error.localizedDescription) }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// Nainštaluje novú verziu ešte počas behu aplikácie (krok po kroku, s kontrolou),
    /// potom ju prípadne znova spustí. Pri chybe ukáže presný dôvod.
    private func install(dmg: String, relaunch: Bool) {
        let fm = FileManager.default
        let appURL = Bundle.main.bundleURL
        let dir = appURL.deletingLastPathComponent()
        func fail(_ msg: String) {
            Diagnostics.shared.log("Aktualizácie", "inštalácia zlyhala: \(msg)")
            if relaunch {
                alert("Aktualizácia sa nepodarila", msg + "\n\nNovú verziu môžete nainštalovať ručne: https://github.com/s6f8ws6nmf-wq/VimeoViewer/releases/latest")
            }
        }
        if appURL.path.contains("/AppTranslocation/") {
            fail("macOS spustil aplikáciu z dočasného umiestnenia (ochrana pre aplikácie stiahnuté z internetu). Presuňte Vimeo Viewer do priečinka Aplikácie, v Termináli spustite: xattr -cr \"/Applications/Vimeo Viewer.app\" a otvorte ju odtiaľ.")
            return
        }
        guard fm.isWritableFile(atPath: dir.path) else {
            fail("Nemám oprávnenie zapisovať do priečinka \(dir.path).")
            return
        }
        let mnt = fm.temporaryDirectory.appendingPathComponent("vv-update-\(UUID().uuidString)").path
        try? fm.createDirectory(atPath: mnt, withIntermediateDirectories: true)
        let att = sh(["/usr/bin/hdiutil", "attach", "-nobrowse", "-noautoopen", "-noverify", "-mountpoint", mnt, dmg])
        guard att.0 == 0 else { fail("DMG sa nepodarilo otvoriť: \(att.1)"); return }
        defer {
            sh(["/usr/bin/hdiutil", "detach", "-force", mnt])
            try? fm.removeItem(atPath: dmg)
        }
        let newApp = URL(fileURLWithPath: mnt).appendingPathComponent("Vimeo Viewer.app")
        guard fm.fileExists(atPath: newApp.appendingPathComponent("Contents/MacOS/VimeoViewer").path) else {
            fail("Stiahnutý balík je neúplný."); return
        }
        let staging = dir.appendingPathComponent(".Vimeo Viewer.update.app")
        let old = dir.appendingPathComponent(".Vimeo Viewer.old.app")
        try? fm.removeItem(at: staging)
        try? fm.removeItem(at: old)
        let cp = sh(["/usr/bin/ditto", newApp.path, staging.path])
        guard cp.0 == 0 else { fail("Kopírovanie novej verzie zlyhalo: \(cp.1)"); return }
        sh(["/usr/bin/xattr", "-cr", staging.path])
        do {
            try fm.moveItem(at: appURL, to: old)
            do {
                try fm.moveItem(at: staging, to: appURL)
            } catch {
                try? fm.moveItem(at: old, to: appURL)   // vrátiť pôvodnú verziu
                throw error
            }
            try? fm.removeItem(at: old)
        } catch {
            try? fm.removeItem(at: staging)
            fail("Novú verziu sa nepodarilo vložiť: \(error.localizedDescription)")
            return
        }
        pendingDMG = nil
        pendingVersion = nil
        Diagnostics.shared.log("Aktualizácie", "nainštalovaná nová verzia do \(appURL.path)")
        if relaunch {
            let q = "'" + appURL.path.replacingOccurrences(of: "'", with: "'\\''") + "'"
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/bin/sh")
            p.arguments = ["-c", "sleep 1; /usr/bin/open \(q)"]
            try? p.run()
            NSApp.terminate(nil)
        }
    }

    private func alert(_ title: String, _ text: String) {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        a.runModal()
    }
}
