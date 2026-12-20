import AppKit
import WebKit

/// Vlastné prihlasovacie okno – nezávisí od vykreslenia stránky vimeo.com/log_in.
/// Prihlásenie prebehne požiadavkou z pozadia (rovnaká relácia/cookies ako zvyšok aplikácie).
final class LoginWindowController: NSWindowController, WKScriptMessageHandler, WKNavigationDelegate, WKUIDelegate, NSWindowDelegate {
    var onLoggedIn: (() -> Void)?
    var onOpenWebLogin: (() -> Void)?

    private let emailField = NSTextField()
    private let passField = NSSecureTextField()
    private let otpField = NSTextField()
    private var otpExtra: [String: Any] = [:]
    private let statusLabel = UI.wrappingLabel("", size: 12)
    private let accountLabel = UI.label("Zisťujem stav prihlásenia…", size: 12, color: .secondaryLabelColor)
    private let spinner = NSProgressIndicator()
    private var loginButton: NSButton!
    private var logoutButton: NSButton!
    private var helper: WKWebView!
    private var formViews: [NSView] = []
    private var titleLabel: NSTextField!
    private var helperReady = false
    private var pending: [() -> Void] = []

    init() {
        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 440, height: 420),
                           styleMask: [.titled, .closable], backing: .buffered, defer: false)
        win.isReleasedWhenClosed = false
        win.title = "Prihlásenie do Vimea"
        super.init(window: win)
        win.delegate = self
        build()
        win.center()

        let cfg = WebKitFactory.configuration()
        cfg.userContentController.add(WeakScriptHandler(self), name: "login")
        helper = WKWebView(frame: NSRect(x: 0, y: 0, width: 10, height: 10), configuration: cfg)
        helper.navigationDelegate = self
        helper.loadHTMLString(LoginWindowController.html, baseURL: URL(string: "https://vimeo.com/"))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    private func build() {
        let title = UI.label("Prihláste sa svojím Vimeo účtom", size: 15, weight: .semibold)
        titleLabel = title
        emailField.placeholderString = "E-mail"
        passField.placeholderString = "Heslo"
        otpField.placeholderString = "Overovací kód z e-mailu (6 číslic)"
        otpField.target = self
        otpField.action = #selector(login)
        otpField.isHidden = true
        passField.target = self
        passField.action = #selector(login)
        loginButton = UI.button("Prihlásiť sa", target: self, action: #selector(login))
        loginButton.keyEquivalent = "\r"
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        let row = NSStackView(views: [loginButton, spinner, NSView()])
        row.orientation = .horizontal

        logoutButton = UI.button("Odhlásiť sa", symbol: "rectangle.portrait.and.arrow.right", target: self, action: #selector(logout))
        logoutButton.isHidden = true
        let accountRow = NSStackView(views: [accountLabel, NSView(), logoutButton])
        accountRow.orientation = .horizontal

        let hint = UI.wrappingLabel("Ak Vimeo pošle overovací kód na e-mail, objaví sa pole na jeho zadanie. Účet cez Google/Apple: prihláste sa v Safari (nižšie).", size: 11)
        let web = UI.button("Otvoriť Vimeo v Safari", symbol: "globe", target: self, action: #selector(openWeb))
        web.controlSize = .small

        let webkit = Bundle(identifier: "com.apple.WebKit")?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let version = UI.label("Safari \(WebKitFactory.safariVersion) · WebKit \(webkit)", size: 10, color: .tertiaryLabelColor)

        let sep = UI.separator()
        formViews = [emailField, passField, row, sep, hint, web]
        for v in formViews { v.isHidden = true }
        let stack = UI.vstack([title, accountRow, emailField, passField, otpField, row, statusLabel, sep, hint, web, version],
                              spacing: 9, insets: NSEdgeInsets(top: 20, left: 22, bottom: 16, right: 22))
        let root = NSView()
        root.addSubview(stack)
        UI.pin(stack, to: root)
        root.widthAnchor.constraint(equalToConstant: 440).isActive = true
        window?.contentView = root
        window?.initialFirstResponder = emailField
    }

    // MARK: Pomocná stránka (pôvod vimeo.com)

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if webView === webLoginView {
            let path = webView.url?.path ?? ""
            if (webView.url?.host ?? "").hasSuffix("vimeo.com"), !path.contains("log_in"), !path.contains("join"), !path.contains("login") {
                webLoginWindow?.close()
                refreshStatus()
                onLoggedIn?()
            }
            return
        }
        helperReady = true
        let p = pending
        pending = []
        p.forEach { $0() }
        refreshStatus()
    }

    private func run(_ script: String) {
        let work = { [weak self] in self?.helper.evaluateJavaScript(script, completionHandler: nil); return }
        if helperReady { work() } else { pending.append(work) }
    }

    func refreshStatus() { run("window.vvCheck()") }

    func userContentController(_ ucc: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any], let type = body["type"] as? String else { return }
        switch type {
        case "status":
            setAccount(body["user"] as? String)
            Diagnostics.shared.log("Prihlásenie", "stav: \(body["user"] as? String ?? "neprihlásený") (\(body["info"] as? String ?? ""))")
        case "login":
            if body["ok"] as? Bool != true { Diagnostics.shared.log("Prihlásenie (odpoveď)", String((body["raw"] as? String ?? "").prefix(600))) }
            Diagnostics.shared.log("Prihlásenie", "pokus: ok=\(body["ok"] as? Bool ?? false) HTTP \((body["status"] as? NSNumber)?.intValue ?? 0) \(body["error"] as? String ?? "") \(body["info"] as? String ?? "") | \(body["snippet"] as? String ?? "")")
            spinner.stopAnimation(nil)
            loginButton.isEnabled = true
            if body["ok"] as? Bool == true {
                setAccount(body["user"] as? String)
                statusLabel.textColor = .systemGreen
                statusLabel.stringValue = "✓ Prihlásenie úspešné."
                passField.stringValue = ""
                otpField.stringValue = ""
                otpField.isHidden = true
                otpExtra = [:]
                onLoggedIn?()
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in self?.window?.close() }
            } else {
                statusLabel.textColor = .systemRed
                var msg = "Prihlásenie sa nepodarilo."
                if let e = body["error"] as? String, !e.isEmpty { msg += " (\(e))" }
                else if let s = body["status"] as? NSNumber { msg += " (HTTP \(s.intValue))" }
                if let sn = body["snippet"] as? String, !sn.isEmpty { msg += "\nVimeo: „\(sn.prefix(160))“" }
                let sn = (body["snippet"] as? String ?? "").lowercased()
                if (body["status"] as? NSNumber)?.intValue == 418 || sn.contains("passcode") || sn.contains("otp") {
                    let invalid = sn.contains("invalid") && !otpField.isHidden && !otpField.stringValue.isEmpty
                    if let ex = body["extra"] as? [String: Any], !ex.isEmpty { otpExtra = ex }
                    Diagnostics.shared.log("Prihlásenie (2FA)", "odpoveď: \(body["raw"] as? String ?? "") | extra: \(otpExtra.keys.sorted().joined(separator: ","))")
                    otpField.isHidden = false
                    window?.makeFirstResponder(otpField)
                    statusLabel.textColor = .systemOrange
                    statusLabel.stringValue = invalid ? "Kód nesedí alebo vypršal. Skontrolujte e-mail a zadajte ho znova."
                                                      : "Vimeo poslalo na váš e-mail 6-ciferný kód. Zadajte ho vyššie a kliknite Prihlásiť sa."
                    return
                } else {
                    msg += "\nPodrobnosti: Pomoc → Diagnostika."
                }
                statusLabel.stringValue = msg
            }
        default:
            break
        }
    }

    private func setAccount(_ user: String?) {
        let logged = !(user ?? "").isEmpty
        if logged, let u = user {
            titleLabel.stringValue = "Ste prihlásený do Vimea"
            accountLabel.stringValue = "✓ Prihlásený ako \(u)"
            accountLabel.textColor = .systemGreen
            accountLabel.font = .systemFont(ofSize: 13, weight: .semibold)
            logoutButton.isHidden = false
        } else {
            titleLabel.stringValue = "Prihláste sa svojím Vimeo účtom"
            accountLabel.stringValue = "Nie ste prihlásený."
            accountLabel.textColor = .secondaryLabelColor
            accountLabel.font = .systemFont(ofSize: 12)
            logoutButton.isHidden = true
        }
        // Prihlásený → žiadne polia na vypĺňanie, len stav a Odhlásiť. Pre iný účet sa najprv odhláste.
        for v in formViews { v.isHidden = logged }
        if !logged { window?.makeFirstResponder(emailField) } else { statusLabel.stringValue = "Ak sa chcete prihlásiť iným účtom, kliknite „Odhlásiť sa“." ; statusLabel.textColor = .secondaryLabelColor }
    }

    // MARK: Akcie

    @objc private func login() {
        let email = emailField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let pass = passField.stringValue
        guard !email.isEmpty, !pass.isEmpty else { NSSound.beep(); return }
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.stringValue = "Prihlasujem…"
        loginButton.isEnabled = false
        spinner.startAnimation(nil)
        let otp = otpField.isHidden ? "" : otpField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        var extraJS = "{}"
        if !otp.isEmpty, JSONSerialization.isValidJSONObject(otpExtra), let d = try? JSONSerialization.data(withJSONObject: otpExtra), let t = String(data: d, encoding: .utf8) { extraJS = t }
        run("window.vvLogin(\(PlayerViewController.jsString(email)), \(PlayerViewController.jsString(pass)), \(PlayerViewController.jsString(otp)), \(extraJS))")
    }

    @objc private func logout() {
        let store = WKWebsiteDataStore.default().httpCookieStore
        store.getAllCookies { [weak self] cookies in
            let group = DispatchGroup()
            for c in cookies where c.domain.lowercased().contains("vimeo") {
                group.enter()
                store.delete(c) { group.leave() }
            }
            group.notify(queue: .main) {
                self?.refreshStatus()
                self?.onLoggedIn?()
            }
        }
    }

    private var webLoginWindow: NSWindow?
    private var webLoginView: WKWebView?
    private var webTitleObs: NSKeyValueObservation?

    /// Prihlásenie priamo na vimeo.com/log_in (podporuje overovací kód, Google, Apple…). Rovnaké cookies ako zvyšok appky.
    @objc private func openWeb() {
        BrowserForwarder.openInSafari(URL(string: "https://vimeo.com/log_in")!)
    }

    // Vyskakovacie okná (Google/Apple prihlásenie) otvoríme v tom istom okne.
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if webView === webLoginView, navigationAction.targetFrame == nil, let u = navigationAction.request.url { webView.load(URLRequest(url: u)) }
        return nil
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        guard webView === webLoginView else { return }
        Diagnostics.shared.log("Prihlásenie (web)", "zlyhalo načítanie \(webView.url?.absoluteString ?? "?"): \(error.localizedDescription)")
        webLoginWindow?.title = "Vimeo – chyba: \(error.localizedDescription)"
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        guard webView === webLoginView else { return }
        Diagnostics.shared.log("Prihlásenie (web)", "chyba stránky \(webView.url?.absoluteString ?? "?"): \(error.localizedDescription)")
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse,
                 decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        if webView === webLoginView, let r = navigationResponse.response as? HTTPURLResponse, navigationResponse.isForMainFrame {
            Diagnostics.shared.log("Prihlásenie (web)", "HTTP \(r.statusCode) \(r.url?.absoluteString ?? "")")
            if r.statusCode >= 400 { webLoginWindow?.title = "Vimeo – chyba HTTP \(r.statusCode)" }
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        decisionHandler(.allow)
    }

    func windowDidBecomeKey(_ notification: Notification) { refreshStatus() }

    // MARK: JavaScript

    static let html = """
    <!doctype html><html><head><meta charset="utf-8"></head><body>
    <script>
    function post(m){ try { window.webkit.messageHandlers.login.postMessage(m); } catch(e){} }
    function getJSON(path){
      return fetch(path, { credentials: 'include', headers: { 'Accept': 'application/json', 'X-Requested-With': 'XMLHttpRequest' } })
        .then(function(r){ if (!r.ok) throw new Error(path + ' HTTP ' + r.status); return r.json(); });
    }
    function viewerNext(){ return getJSON('/_next/viewer'); }
    function viewerRv(){ return getJSON('/_rv/viewer'); }
    function anyViewer(){ return viewerNext().catch(function(){ return viewerRv(); }); }
    function keys(v){ try { return Object.keys(v || {}).slice(0, 25).join(','); } catch(e) { return ''; } }
    // Kto som? Spoľahlivo cez Vimeo API /me s webovým JWT.
    function whoAmI(){
      return anyViewer().then(function(v){
        if (!v || !v.jwt) return { user: null, info: 'viewer bez jwt: ' + keys(v) };
        return fetch('https://api.vimeo.com/me?fields=name,uri', { headers: { 'Authorization': 'jwt ' + v.jwt, 'Accept': 'application/vnd.vimeo.*+json;version=3.4' } })
          .then(function(r){
            if (!r.ok) return { user: null, info: '/me HTTP ' + r.status };
            return r.json().then(function(j){ return { user: (j && j.name) || null, info: '/me OK' }; });
          });
      });
    }
    window.vvCheck = function(){
      whoAmI().then(function(w){ post({ type: 'status', user: w.user, info: w.info }); })
              .catch(function(e){ post({ type: 'status', user: null, info: String((e && e.message) || e) }); });
    };
    function xsrfToken(){
      return viewerRv().then(function(v){ return v.xsrft || v.xsrf || v.token; }, function(){ return null; })
        .then(function(t){ if (t) return t; return viewerNext().then(function(v){ return v.xsrft || v.xsrf || v.token; }); });
    }
    window.vvLogin = function(email, pass, otp, extraIn){
      var status = 0, snippet = '', raw = '', extra = {};
      xsrfToken().then(function(token){
        if (!token) throw new Error('Vimeo nevrátilo bezpečnostný kľúč (xsrft)');
        var fields = { action: 'login', email: email, password: pass, service: 'vimeo', token: token };
        if (otp) { fields.otp = otp; for (var k in (extraIn || {})) fields[k] = extraIn[k]; }
        var body = new URLSearchParams(fields);
        return fetch('/log_in', { method: 'POST', credentials: 'include',
          headers: { 'Content-Type': 'application/x-www-form-urlencoded', 'X-Requested-With': 'XMLHttpRequest' },
          body: body.toString() }).then(function(r){
            status = r.status;
            return r.text().then(function(t){
              raw = t.slice(0, 1500);
              snippet = t.replace(/<script[\\s\\S]*?<\\/script>/gi, ' ').replace(/<[^>]+>/g, ' ').replace(/\\s+/g, ' ').trim().slice(0, 240);
              try { var j = JSON.parse(t); for (var k in j) if (/otp/i.test(k) && !/^has_error/i.test(k) && typeof j[k] !== 'boolean' && typeof j[k] !== 'object') extra[k] = j[k]; } catch (e) {}
            });
          });
      }).then(function(){
        return whoAmI().then(function(w){
          post({ type: 'login', ok: !!w.user, user: w.user, status: status, info: w.info, snippet: snippet, raw: raw, extra: extra });
        });
      }).catch(function(e){ post({ type: 'login', ok: false, error: String((e && e.message) || e), status: status, snippet: snippet }); });
    };
    </script></body></html>
    """
}
