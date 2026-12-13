import AppKit
import WebKit

/// Nové rozhranie (beta): rovnaký HTML/CSS/JS ako vo Windows (windows/renderer), zobrazený vo WKWebView.
/// Most `window.vv` posiela volania do Swiftu (správa "vv") a odpovede sa vracajú cez `window.__vvReply`.
/// 1. etapa: knižnica, prehrávanie, nastavenia, kopírovanie, odkazy, diagnostika.
final class WebShellWindowController: NSWindowController, WKScriptMessageHandler, NSWindowDelegate {
    static let shared = WebShellWindowController()
    private var webView: WKWebView!
    private var selectedMenuID: String?

    private static let shim = """
    (function () {
      var n = 0, pending = {}, listeners = {};
      window.__vvReply = function (id, ok, val) {
        var p = pending[id]; if (!p) return; delete pending[id];
        if (ok) p.res(val); else p.rej(new Error(String(val)));
      };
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
        'defaultBrowserStatus','makeDefaultBrowser','appInfo','menu','aiTranscribe','aiSummarize','updateRestart'];
      var vv = {};
      names.forEach(function (k) { vv[k] = function () { return call.apply(null, [k].concat(Array.prototype.slice.call(arguments))); }; });
      vv.on = function (ch, cb) { (listeners[ch] = listeners[ch] || []).push(cb); };
      window.vv = vv;
    })();
    """

    init() {
        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1200, height: 800),
                           styleMask: [.titled, .closable, .miniaturizable, .resizable],
                           backing: .buffered, defer: false)
        win.title = "Vimeo Viewer (beta – nové rozhranie)"
        win.isReleasedWhenClosed = false
        win.setFrameAutosaveName("WebShellBeta")
        super.init(window: win)
        win.delegate = self

        let cfg = WKWebViewConfiguration()
        cfg.userContentController.addUserScript(WKUserScript(source: Self.shim, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        cfg.userContentController.add(self, name: "vv")
        cfg.mediaTypesRequiringUserActionForPlayback = []
        cfg.allowsAirPlayForMediaPlayback = true
        webView = WKWebView(frame: .zero, configuration: cfg)
        webView.autoresizingMask = [.width, .height]
        win.contentView = webView

        if let dir = Bundle.main.resourceURL?.appendingPathComponent("web") {
            webView.loadFileURL(dir.appendingPathComponent("index.html"), allowingReadAccessTo: dir)
        }
        win.center()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    func show() {
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
    }

    // MARK: Most

    func userContentController(_ ucc: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any], let id = body["id"] as? Int, let m = body["m"] as? String else { return }
        let a = body["a"] as? [Any] ?? []
        handle(m, a) { [weak self] ok, value in
            self?.reply(id, ok: ok, value: value)
        }
    }

    private func reply(_ id: Int, ok: Bool, value: Any?) {
        let payload: Any = value ?? NSNull()
        guard JSONSerialization.isValidJSONObject([payload]),
              let data = try? JSONSerialization.data(withJSONObject: [payload]),
              var s = String(data: data, encoding: .utf8) else {
            webView.evaluateJavaScript("window.__vvReply(\(id), false, 'Nepodporovaná hodnota')")
            return
        }
        s.removeFirst(); s.removeLast()   // odstránime hranaté zátvorky pola
        webView.evaluateJavaScript("window.__vvReply(\(id), \(ok), \(s))")
    }

    private func result(_ r: Result<[String: Any], Error>) -> [String: Any] {
        switch r {
        case .success(let j): return ["ok": true, "status": 200, "json": j, "error": NSNull()]
        case .failure(let e): return ["ok": false, "status": 0, "json": [String: Any](), "error": e.localizedDescription]
        }
    }

    private func handle(_ m: String, _ a: [Any], done: @escaping (Bool, Any?) -> Void) {
        switch m {
        case "api":
            let method = a.count > 0 ? (a[0] as? String ?? "GET") : "GET"
            let path = a.count > 1 ? (a[1] as? String ?? "/me") : "/me"
            let body = a.count > 2 ? a[2] as? [String: Any] : nil
            VimeoAPI.shared.apiRequest(path, method: method, body: body) { [weak self] r in
                done(true, self?.result(r) ?? [:])
            }

        case "copy":
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(a.first as? String ?? "", forType: .string)
            done(true, true)

        case "openExternal", "openBrowse":
            if let s = a.first as? String, let u = URL(string: s) { NSWorkspace.shared.open(u) }
            done(true, true)

        case "route":
            if let s = a.first as? String, let u = URL(string: s) { AppDelegate.shared.route(u) }
            done(true, true)

        case "settingsGet":
            done(true, ["hasBuiltinGroq": true, "fallbackBrowser": NSNull()])

        case "settingsSet":
            done(true, ["hasBuiltinGroq": true, "fallbackBrowser": NSNull()])

        case "appInfo":
            let v = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
            done(true, ["version": v, "platform": "darwin", "electron": NSNull()])

        case "defaultBrowserStatus":
            done(true, ["isDefault": BrowserForwarder.shared.isDefaultBrowser, "fallback": NSNull()])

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

        case "diag":
            done(true, Diagnostics.shared.report)

        case "diagLog":
            if a.count >= 2, let src = a[0] as? String, let msg = a[1] as? String { Diagnostics.shared.log(src, msg) }
            done(true, true)

        case "diagClear":
            Diagnostics.shared.clear()
            done(true, true)

        case "menu":
            done(true, showMenu(a.first as? [Any] ?? []))

        case "playerTracks":
            done(true, [])

        case "lastTrackURL":
            done(true, NSNull())

        default:
            // Ostatné funkcie zatiaľ nie sú v 1. etape – vrátime prázdnu odpoveď, aby rozhranie nespadlo.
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
            let pt = w.convertPoint(fromScreen: p)
            let local = webView.convert(pt, from: nil)
            menu.popUp(positioning: nil, at: local, in: webView)
        }
        return selectedMenuID ?? NSNull()
    }

    @objc private func menuPicked(_ sender: NSMenuItem) { selectedMenuID = sender.representedObject as? String }
}
