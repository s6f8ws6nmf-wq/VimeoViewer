import AppKit
import WebKit

/// Hlavné rozhranie (nové): rovnaký HTML/CSS/JS ako vo Windows (windows/renderer), zobrazený vo WKWebView.
/// Most `window.vv` (preload.js) posiela volania do Swiftu cez správu "vv"; odpovede sa vracajú cez
/// `window.__vvReply`, udalosti z Macu sa posielajú cez `window.__vvEmit`.
final class WebShellWindowController: NSWindowController, WKScriptMessageHandler, NSWindowDelegate {
    static let shared = WebShellWindowController()
    private var webView: WKWebView!
    private var selectedMenuID: String?
    private var loaded = false
    private var playerFrame: WKFrameInfo?
    private var pendingRefs: [[String: Any]] = []

    private static let shim = """
    (function () {
      var n = 0, pending = {}, listeners = {};
      window.__vvReply = function (id, ok, val) {
        var p = pending[id]; if (!p) return; delete pending[id];
        if (ok) p.res(val); else p.rej(new Error(String(val)));
      };
      window.__vvThumb = function (u) { return u ? 'vvimg://i/?u=' + encodeURIComponent(u) : ''; };
      window.__vvEmit = function (ch, args) { (listeners[ch] || []).forEach(function (cb) { cb.apply(null, args || []); }); };
      function call(m) {
        var a = Array.prototype.slice.call(arguments, 1);
        return new Promise(function (res, rej) {
          var id = ++n; pending[id] = { res: res, rej: rej };
          window.webkit.messageHandlers.vv.postMessage({ id: id, m: m, a: a });
        });
      }
      var names = ['api','resetSession','login','logout','playerTracks','fetchText','lastTrackURL','openExternal','openBrowse','route',
        'copy','chooseFiles','readFile','writeTemp','saveText','upload','download','transferCancel','transferShow','transfersClear',
        'uploadSubtitles','translate','settingsGet','settingsSet','diag','diagLog','diagClear','emailDeveloper','checkUpdates',
        'defaultBrowserStatus','makeDefaultBrowser','appInfo','menu','aiTranscribe','aiSummarize','updateRestart','pip','fullscreen','accountsList','accountSave','accountSwitch','accountAdd','accountRemove','accountApi'];
      var vv = {};
      names.forEach(function (k) { vv[k] = function () { return call.apply(null, [k].concat(Array.prototype.slice.call(arguments))); }; });
      vv.on = function (ch, cb) { (listeners[ch] = listeners[ch] || []).push(cb); };
      window.vv = vv;
      try { if (window.top !== window && /(^|\\.)vimeo\\.com$/.test(location.hostname)) window.webkit.messageHandlers.vv.postMessage({ id: -1, m: 'playerFrame', a: [] }); } catch (e) {}
    })();
    """

    init() {
        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1280, height: 820),
                           styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                           backing: .buffered, defer: false)
        win.title = "Vimeo Viewer"
        win.titlebarAppearsTransparent = false
        win.isReleasedWhenClosed = false
        win.collectionBehavior.insert(.fullScreenPrimary)
        win.minSize = NSSize(width: 720, height: 480)
        super.init(window: win)
        win.delegate = self

        let cfg = WKWebViewConfiguration()
        cfg.userContentController.addUserScript(WKUserScript(source: Self.shim, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        cfg.userContentController.add(self, name: "vv")
        cfg.setURLSchemeHandler(ImageProxyHandler(), forURLScheme: "vvimg")
        cfg.mediaTypesRequiringUserActionForPlayback = []
        cfg.allowsAirPlayForMediaPlayback = true
        webView = WKWebView(frame: .zero, configuration: cfg)
        webView.autoresizingMask = [.width, .height]
        win.contentView = webView

        NotificationCenter.default.addObserver(self, selector: #selector(transfersChanged),
                                               name: .transfersChanged, object: nil)
        if let dir = Bundle.main.resourceURL?.appendingPathComponent("web") {
            webView.loadFileURL(dir.appendingPathComponent("index.html"), allowingReadAccessTo: dir)
        }
        restoreFrame(win)
        frameReady = true
    }

    private var frameReady = false
    private static let frameKey = "webShellFrame"

    /// Okno si pamätá veľkosť aj polohu z posledného zatvorenia (ak je ešte na niektorej obrazovke).
    private func restoreFrame(_ win: NSWindow) {
        if let str = UserDefaults.standard.string(forKey: Self.frameKey) {
            let r = NSRectFromString(str)
            let visible = NSScreen.screens.contains { $0.visibleFrame.intersection(r).width > 120 && $0.visibleFrame.intersection(r).height > 80 }
            if r.width >= 720, r.height >= 480, visible {
                win.setFrame(r, display: false)
                return
            }
        }
        win.center()
    }

    private func saveFrame() {
        guard frameReady, let f = window?.frame, !(window?.styleMask.contains(.fullScreen) ?? false) else { return }
        UserDefaults.standard.set(NSStringFromRect(f), forKey: Self.frameKey)
    }

    func windowDidEnterFullScreen(_ notification: Notification) { emit("fullscreen", [true]) }
    func windowDidExitFullScreen(_ notification: Notification) { emit("fullscreen", [false]); saveFrame() }
    func windowDidResize(_ notification: Notification) { saveFrame() }
    func windowDidMove(_ notification: Notification) { saveFrame() }
    func windowWillClose(_ notification: Notification) { saveFrame() }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    func show() {
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }

    /// Odkaz na Vimeo otvorený v aplikácii (Súbor → Otvoriť odkaz, vimeo.com v prehliadači Vimeo Viewer…).
    /// Vráti false, ak odkaz nie je video.
    func openVideoLink(_ url: URL) -> Bool {
        guard let ref = VimeoLinks.videoRef(from: url) else { return false }
        show()
        emitOpenVideo(ref)
        return true
    }

    private var pendingOpen: [String: Any]?

    private func emitOpenVideo(_ ref: VimeoVideoRef) {
        var d: [String: Any] = ["id": ref.id]
        if let h = ref.hash { d["hash"] = h }
        if let t = ref.startTime { d["startTime"] = t }
        // Ak stránka ešte nenaštartovala (appInfo), odkaz sa pošle pri jej štarte.
        if !pageReady { pendingOpen = d; return }
        emit("open-video", [d])
    }

    private var pageReady = false

    // MARK: Udalosti do rozhrania

    func accountChanged() {
        WebSession.shared.resetSession()
        emit("account-changed", [])
    }

    private func emit(_ ch: String, _ args: [Any]) {
        guard JSONSerialization.isValidJSONObject(args), let data = try? JSONSerialization.data(withJSONObject: args),
              let s = String(data: data, encoding: .utf8) else { return }
        webView?.evaluateJavaScript("window.__vvEmit('\(ch)', \(s))", completionHandler: nil)
    }

    @objc private func transfersChanged() {
        emit("transfers", [transferList()])
    }

    private func transferList() -> [[String: Any]] {
        TransferManager.shared.transfers.map { t in
            var d: [String: Any] = [
                "id": transferID(t), "type": t.kind == .upload ? "upload" : "download", "name": t.name,
                "progress": t.progress, "status": t.status, "done": t.finished, "failed": t.failed,
            ]
            if let f = t.fileURL { d["file"] = f.path }
            return d
        }
    }

    private func transferID(_ t: Transfer) -> String { String(UInt(bitPattern: ObjectIdentifier(t).hashValue)) }

    // MARK: Most

    func userContentController(_ ucc: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any], let id = body["id"] as? Int, let m = body["m"] as? String else { return }
        if m == "playerFrame" { if !message.frameInfo.isMainFrame { playerFrame = message.frameInfo }; return }
        let a = body["a"] as? [Any] ?? []
        handle(m, a) { [weak self] ok, value in self?.reply(id, ok: ok, value: value) }
    }

    private func reply(_ id: Int, ok: Bool, value: Any?) {
        let payload: Any = value ?? NSNull()
        guard JSONSerialization.isValidJSONObject([payload]),
              let data = try? JSONSerialization.data(withJSONObject: [payload]),
              var s = String(data: data, encoding: .utf8) else {
            webView.evaluateJavaScript("window.__vvReply(\(id), false, 'Nepodporovaná hodnota')", completionHandler: nil)
            return
        }
        s.removeFirst(); s.removeLast()   // odstránime hranaté zátvorky z [hodnota]
        webView.evaluateJavaScript("window.__vvReply(\(id), \(ok), \(s))", completionHandler: nil)
    }

    private func apiResult(_ r: Result<[String: Any], Error>) -> [String: Any] {
        switch r {
        case .success(let j): return ["ok": true, "status": 200, "json": j, "error": NSNull()]
        case .failure(let e): return ["ok": false, "status": 0, "json": [String: Any](), "error": e.localizedDescription]
        }
    }

    private func cueDicts(_ cues: [Cue]) -> [[String: Any]] {
        cues.map { ["start": $0.start, "end": $0.end, "text": $0.text] }
    }

    private func str(_ a: [Any], _ i: Int) -> String? { a.count > i ? a[i] as? String : nil }

    private func handle(_ m: String, _ a: [Any], done: @escaping (Bool, Any?) -> Void) {
        switch m {
        // Vimeo API
        case "api":
            let method = str(a, 0) ?? "GET"
            let path = str(a, 1) ?? "/me"
            let body = a.count > 2 ? a[2] as? [String: Any] : nil
            VimeoAPI.shared.apiRequest(path, method: method, body: body) { [weak self] r in
                done(true, self?.apiResult(r) ?? [:])
            }

        case "accountsList":
            done(true, AccountStore.shared.list())

        case "accountSave":
            AccountStore.shared.saveCurrent(name: str(a, 0) ?? "") { err in
                var r = AccountStore.shared.list(); r["error"] = err ?? NSNull(); done(true, r)
            }

        case "accountSwitch":
            AccountStore.shared.switchTo(str(a, 0) ?? "") { ok in done(true, ok) }

        case "accountAdd":
            AccountStore.shared.beginAdd { err in done(true, err ?? NSNull()) }

        case "accountApi":
            let body = a.count > 3 ? a[3] as? [String: Any] : nil
            AccountStore.shared.api(str(a, 0) ?? "", method: str(a, 1) ?? "GET", path: str(a, 2) ?? "/me", body: body) { r in done(true, r) }

        case "accountRemove":
            AccountStore.shared.remove(str(a, 0) ?? "") { done(true, true) }

        case "fullscreen":
            window?.toggleFullScreen(nil)
            done(true, true)

        case "pip":
            // Obraz v obraze pre prehrávač Vimea (iframe): vyvolá sa priamo vo vnútri rámca prehrávača.
            guard let f = playerFrame else { done(true, false); return }
            let js = """
            (function () {
              var v = document.querySelector('video');
              if (!v || !v.webkitSetPresentationMode) return false;
              v.webkitSetPresentationMode(v.webkitPresentationMode === 'picture-in-picture' ? 'inline' : 'picture-in-picture');
              return true;
            })()
            """
            webView.evaluateJavaScript(js, in: f, in: .page) { r in
                if case .success(let v) = r, (v as? Bool) == true { done(true, true) } else { done(true, false) }
            }

        case "resetSession":
            WebSession.shared.resetSession()
            done(true, true)

        case "login":
            AppDelegate.shared.showLoginWindow(nil)
            done(true, true)

        case "logout":
            VimeoAPI.shared.token = nil
            let store = WKWebsiteDataStore.default()
            store.fetchDataRecords(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes()) { records in
                let vim = records.filter { $0.displayName.lowercased().contains("vimeo") }
                store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), for: vim) { done(true, true) }
            }

        case "playerTracks":
            guard let d = a.first as? [String: Any], let id = d["id"] as? String else { done(true, ["ok": false, "tracks": [Any]()]); return }
            let ref = VimeoVideoRef(id: id, hash: d["hash"] as? String, startTime: nil)
            VimeoAPI.shared.textTracks(ref) { r in
                switch r {
                case .success(let list):
                    let tracks = list.filter { !$0.viaPlayer }.map { ["label": $0.label, "lang": $0.lang, "url": $0.url.absoluteString, "kind": "captions"] }
                    done(true, ["ok": true, "tracks": tracks])
                case .failure(let e):
                    done(true, ["ok": false, "tracks": [Any](), "error": e.localizedDescription])
                }
            }

        case "lastTrackURL":
            done(true, NSNull())

        case "fetchText":
            guard let s = str(a, 0), let u = URL(string: s) else { done(true, ["ok": false, "error": "Neplatná adresa"]); return }
            URLSession.shared.dataTask(with: u) { data, resp, err in
                DispatchQueue.main.async {
                    let code = (resp as? HTTPURLResponse)?.statusCode ?? 200
                    if let d = data, let t = String(data: d, encoding: .utf8), code < 400 {
                        done(true, ["ok": true, "text": t])
                    } else {
                        done(true, ["ok": false, "error": err?.localizedDescription ?? "Nepodarilo sa načítať"])
                    }
                }
            }.resume()

        // Odkazy a schránka
        case "openExternal", "openBrowse":
            if let s = str(a, 0), let u = URL(string: s) {
                if u.scheme?.lowercased() == "mailto" { NSWorkspace.shared.open(u) }
                else if m == "openBrowse" { BrowserForwarder.openInSafari(u) }
                else { BrowserForwarder.shared.open([u]) }
            }
            done(true, true)

        case "route":
            if let s = str(a, 0), let u = URL(string: s) { AppDelegate.shared.route(u) }
            done(true, true)

        case "copy":
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(str(a, 0) ?? "", forType: .string)
            done(true, true)

        // Súbory
        case "chooseFiles":
            let opts = a.first as? [String: Any] ?? [:]
            let panel = NSOpenPanel()
            panel.title = (opts["title"] as? String) ?? ""
            panel.canChooseFiles = true
            panel.canChooseDirectories = false
            panel.allowsMultipleSelection = (opts["multiple"] as? Bool) ?? false
            let exts = ((opts["filters"] as? [[String: Any]]) ?? []).flatMap { ($0["extensions"] as? [String]) ?? [] }
            panel.allowedFileTypes = exts.isEmpty ? nil : exts
            let handle: (NSApplication.ModalResponse) -> Void = { r in
                done(true, r == .OK ? panel.urls.map { $0.path } : [String]())
            }
            if let w = window { panel.beginSheetModal(for: w, completionHandler: handle) } else { handle(panel.runModal()) }

        case "readFile":
            if let p = str(a, 0), let t = try? String(contentsOfFile: p, encoding: .utf8) { done(true, t) } else { done(true, NSNull()) }

        case "writeTemp":
            let name = (str(a, 0) ?? "soubor.txt").replacingOccurrences(of: "/", with: "-")
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
            try? (str(a, 1) ?? "").write(to: url, atomically: true, encoding: .utf8)
            done(true, url.path)

        case "saveText":
            let name = str(a, 0) ?? "text.txt"
            let text = str(a, 1) ?? ""
            let panel = NSSavePanel()
            panel.nameFieldStringValue = name
            let handle: (NSApplication.ModalResponse) -> Void = { r in
                guard r == .OK, let u = panel.url else { done(true, false); return }
                try? text.write(to: u, atomically: true, encoding: .utf8)
                done(true, true)
            }
            if let w = window { panel.beginSheetModal(for: w, completionHandler: handle) } else { handle(panel.runModal()) }

        // Nahrávanie a sťahovanie
        case "upload":
            guard let o = a.first as? [String: Any], let path = o["file"] as? String else { done(true, false); return }
            let file = URL(fileURLWithPath: path)
            if (o["kind"] as? String) == "replace", let r = o["ref"] as? [String: Any], let id = r["id"] as? String {
                let ref = VimeoVideoRef(id: id, hash: r["hash"] as? String, startTime: nil)
                TransferManager.shared.replace(ref: ref, file: file, title: (o["title"] as? String) ?? "video") { [weak self] in
                    self?.emit("upload-finished", [])
                }
            } else {
                TransferManager.shared.upload(file: file, name: o["name"] as? String, ownerPath: (o["owner"] as? String) ?? "/me",
                                              folderURI: o["folder"] as? String) { [weak self] in
                    self?.emit("upload-finished", [])
                }
            }
            done(true, true)

        case "download":
            if let s = str(a, 0), let u = URL(string: s) {
                TransferManager.shared.download(u, name: str(a, 1) ?? "video.mp4", window: window)
            }
            done(true, true)

        case "transferCancel":
            let id = str(a, 0) ?? ""
            TransferManager.shared.transfers.first { transferID($0) == id }?.cancel?()
            done(true, true)

        case "transferShow":
            if let p = str(a, 0) { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: p)]) }
            done(true, true)

        case "transfersClear":
            TransferManager.shared.clearFinished()
            done(true, true)

        case "uploadSubtitles":
            // Nahrávanie titulkov je zatiaľ len v pôvodnom rozhraní (Súbor → Nahrať titulky).
            done(true, ["ok": false, "error": "Nahrávanie titulkov je zatiaľ dostupné v pôvodnom rozhraní (Súbor → Nahrať titulky…)."])

        // Preklad, AI
        case "translate":
            let texts = (a.first as? [String]) ?? []
            let target = str(a, 1) ?? "sk"
            Translator.translate(texts, to: target, progress: { [weak self] p in
                self?.emit("translate-progress", [p])
            }, completion: { r in
                switch r {
                case .success(let out): done(true, ["ok": true, "texts": out])
                case .failure(let e): done(true, ["ok": false, "error": e.localizedDescription])
                }
            })

        case "aiTranscribe":
            guard let d = a.first as? [String: Any], let id = d["id"] as? String else { done(true, ["ok": false, "error": "Chýba video"]); return }
            let ref = VimeoVideoRef(id: id, hash: d["hash"] as? String, startTime: nil)
            let lang = a.count > 1 ? a[1] as? String : nil
            AITranscriber.run(ref: ref, language: lang, progress: { [weak self] text, p in
                self?.emit("ai-progress", [["text": text, "p": p]])
            }, completion: { [weak self] r in
                switch r {
                case .success(let cues): done(true, ["ok": true, "cues": self?.cueDicts(cues) ?? []])
                case .failure(let e): done(true, ["ok": false, "error": e.localizedDescription])
                }
            })

        case "aiSummarize":
            let raw: [[String: Any]] = (a.first as? [[String: Any]]) ?? []
            let cues: [Cue] = raw.compactMap { d in
                guard let s = d["start"] as? Double, let t = d["text"] as? String else { return nil }
                return Cue(start: s, end: s, text: t)
            }
            let title = str(a, 1) ?? "Video"
            let lang = str(a, 2) ?? "Slovenčina"
            AISummarizer.run(cues: cues, title: title, language: lang, progress: { [weak self] text in
                self?.emit("summary-progress", [text])
            }, completion: { r in
                switch r {
                case .success(let text): done(true, ["ok": true, "text": text])
                case .failure(let e): done(true, ["ok": false, "error": e.localizedDescription])
                }
            })

        // Nastavenia a diagnostika
        case "settingsGet":
            done(true, ["groqKey": AITranscriber.customGroqKey ?? "", "hasBuiltinGroq": true, "fallbackBrowser": NSNull()])

        case "settingsSet":
            if let patch = a.first as? [String: Any], let k = patch["groqKey"] as? String {
                AITranscriber.customGroqKey = k.isEmpty ? nil : k
            }
            done(true, ["groqKey": AITranscriber.customGroqKey ?? "", "hasBuiltinGroq": true, "fallbackBrowser": NSNull()])

        case "diag":
            done(true, Diagnostics.shared.report)

        case "diagLog":
            if let src = str(a, 0), let msg = str(a, 1) { Diagnostics.shared.log(src, msg) }
            done(true, true)

        case "diagClear":
            Diagnostics.shared.clear()
            done(true, true)

        case "emailDeveloper":
            let withLog = (a.first as? Bool) ?? false
            Diagnostics.sendToDeveloper(includeLog: withLog)
            done(true, ["ok": true])

        // Aplikácia
        case "appInfo":
            let v = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
            let b = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
            done(true, ["version": v, "build": b, "platform": "darwin", "electron": NSNull()])
            if !pageReady {
                pageReady = true
                if let p = pendingOpen { pendingOpen = nil; emit("open-video", [p]) }
            }

        case "checkUpdates":
            Updater.shared.checkNow(nil)
            done(true, true)

        case "updateRestart":
            Updater.shared.installOnQuit()
            done(true, true)
            NSApp.terminate(nil)

        case "defaultBrowserStatus":
            done(true, ["isDefault": BrowserForwarder.shared.isDefaultBrowser, "fallback": NSNull()])

        case "makeDefaultBrowser":
            BrowserForwarder.shared.makeDefaultBrowser()
            done(true, true)

        case "menu":
            done(true, showMenu(a.first as? [Any] ?? []))

        default:
            done(true, NSNull())
        }
    }

    /// Kontextové menu z rozhrania; vracia id vybranej položky alebo null.
    private func showMenu(_ items: [Any]) -> Any {
        let menu = NSMenu()
        selectedMenuID = nil
        for it in items {
            if let s = it as? String, s == "-" { menu.addItem(.separator()); continue }
            guard let d = it as? [String: Any], let id = d["id"] as? String, let label = d["label"] as? String else { continue }
            let mi = NSMenuItem(title: label, action: #selector(menuPicked(_:)), keyEquivalent: "")
            mi.target = self
            mi.representedObject = id
            menu.addItem(mi)
        }
        let p = NSEvent.mouseLocation
        if let w = window {
            let local = webView.convert(w.convertPoint(fromScreen: p), from: nil)
            menu.popUp(positioning: nil, at: local, in: webView)
        }
        return selectedMenuID ?? NSNull()
    }

    @objc private func menuPicked(_ sender: NSMenuItem) { selectedMenuID = sender.representedObject as? String }
}


/// Náhľady videí z vimeocdn.com chcú Referer z vimeo.com – stránka z file:// ho nemá, preto ich sťahuje appka.
final class ImageProxyHandler: NSObject, WKURLSchemeHandler {
    private var tasks: [ObjectIdentifier: URLSessionDataTask] = [:]

    func webView(_ webView: WKWebView, start urlSchemeTask: WKURLSchemeTask) {
        guard let comps = URLComponents(url: urlSchemeTask.request.url!, resolvingAgainstBaseURL: false),
              let raw = comps.queryItems?.first(where: { $0.name == "u" })?.value,
              let u = URL(string: raw), u.scheme == "https", (u.host ?? "").hasSuffix("vimeocdn.com") else {
            urlSchemeTask.didFailWithError(URLError(.badURL)); return
        }
        var req = URLRequest(url: u)
        req.setValue("https://vimeo.com/", forHTTPHeaderField: "Referer")
        req.setValue(VimeoAPI.userAgent, forHTTPHeaderField: "User-Agent")
        let key = ObjectIdentifier(urlSchemeTask as AnyObject)
        let t = URLSession.shared.dataTask(with: req) { [weak self] data, resp, err in
            DispatchQueue.main.async {
                guard self?.tasks.removeValue(forKey: key) != nil else { return }
                if let d = data, let r = resp as? HTTPURLResponse, r.statusCode < 400 {
                    let h = ["Content-Type": r.value(forHTTPHeaderField: "Content-Type") ?? "image/jpeg", "Content-Length": "\(d.count)"]
                    if let out = HTTPURLResponse(url: urlSchemeTask.request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: h) {
                        urlSchemeTask.didReceive(out)
                        urlSchemeTask.didReceive(d)
                        urlSchemeTask.didFinish()
                        return
                    }
                }
                urlSchemeTask.didFailWithError(err ?? URLError(.badServerResponse))
            }
        }
        tasks[key] = t
        t.resume()
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: WKURLSchemeTask) {
        let key = ObjectIdentifier(urlSchemeTask as AnyObject)
        tasks.removeValue(forKey: key)?.cancel()
    }
}
