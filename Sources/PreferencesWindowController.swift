import AppKit

final class PreferencesWindowController: NSWindowController, NSWindowDelegate {
    private let browserPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let defaultStatus = UI.label("", size: 12)
    private let defaultButton = NSButton(title: "", target: nil, action: nil)
    private let tokenField = NSSecureTextField()
    private let tokenStatus = UI.label("", size: 11, color: .secondaryLabelColor)
    private let deeplField = NSSecureTextField()
    private let groqField = NSSecureTextField()
    private var browsers: [(id: String, name: String)] = []

    init() {
        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 420),
                           styleMask: [.titled, .closable], backing: .buffered, defer: false)
        win.isReleasedWhenClosed = false
        win.title = "Nastavenia"
        super.init(window: win)
        win.delegate = self
        build()
        win.center()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    private func section(_ s: String) -> NSTextField { UI.label(s, size: 13, weight: .semibold) }

    private func build() {
        // Odkazy
        let linksInfo = UI.wrappingLabel("Aby sa odkazy na Vimeo z Keynote, PowerPointu, PDF, Mailu či iných aplikácií otvárali v tejto aplikácii, nastavte ju ako predvolený webový prehliadač. Všetky ostatné odkazy aplikácia okamžite pošle do prehliadača vybraného nižšie.")
        defaultButton.bezelStyle = .rounded
        defaultButton.target = self
        defaultButton.action = #selector(toggleDefault)
        let defaultRow = NSStackView(views: [defaultStatus, NSView(), defaultButton])
        defaultRow.orientation = .horizontal

        browserPopup.target = self
        browserPopup.action = #selector(browserChanged)
        let browserRow = NSStackView(views: [UI.label("Ostatné odkazy otvárať v:"), browserPopup, NSView()])
        browserRow.orientation = .horizontal

        // Token
        let tokenInfo = UI.wrappingLabel("Nie je potrebný – komentáre fungujú s prihlásením do Vimea priamo v aplikácii. Ak ho predsa chcete použiť: Na developer.vimeo.com/apps vytvorte aplikáciu → „Generate an access token“ → Authenticated (you), s oprávneniami Public, Private a Interact. Token sa uloží do Kľúčenky.")
        tokenField.placeholderString = "Vimeo osobný prístupový token"
        let save = UI.button("Uložiť", target: self, action: #selector(saveToken))
        let remove = UI.button("Odstrániť", target: self, action: #selector(removeToken))
        let tokenRow = NSStackView(views: [tokenField, save, remove])
        tokenRow.orientation = .horizontal
        save.setContentHuggingPriority(.required, for: .horizontal)
        remove.setContentHuggingPriority(.required, for: .horizontal)
        let getToken = UI.button("Otvoriť developer.vimeo.com", symbol: "safari", target: self, action: #selector(openDeveloper))
        let tokenBottom = NSStackView(views: [getToken, NSView(), tokenStatus])
        tokenBottom.orientation = .horizontal

        // Preklad prepisu
        let trInfo = UI.wrappingLabel("Prepis sa dá v paneli Prepis zobraziť v origináli alebo preložiť (voľba Jazyk). Predvolene prekladá Google Prekladač. Pre kvalitnejší preklad zadajte kľúč DeepL (bezplatný účet na deepl.com/pro-api).")
        deeplField.placeholderString = "DeepL API kľúč (nepovinné)"
        deeplField.stringValue = Translator.deeplKey ?? ""
        let deeplSave = UI.button("Uložiť", target: self, action: #selector(saveDeepL))
        deeplSave.setContentHuggingPriority(.required, for: .horizontal)
        let deeplRow = NSStackView(views: [deeplField, deeplSave])
        deeplRow.orientation = .horizontal

        let groqInfo = UI.wrappingLabel("AI prepis a AI zhrnutie (karty v paneli Prepis) používajú službu Groq. Kľúč je zadarmo: console.groq.com → API Keys → Create API Key.")
        groqField.placeholderString = "Groq API kľúč (gsk_…)"
        groqField.stringValue = AITranscriber.groqKey ?? ""
        let groqSave = UI.button("Uložiť", target: self, action: #selector(saveGroq))
        groqSave.setContentHuggingPriority(.required, for: .horizontal)
        let groqGet = UI.button("Získať kľúč", symbol: "safari", target: self, action: #selector(openGroq))
        groqGet.setContentHuggingPriority(.required, for: .horizontal)
        let groqHelp = NSButton(title: "", target: AppDelegate.shared, action: #selector(AppDelegate.showGroqHelp(_:)))
        groqHelp.bezelStyle = .helpButton
        groqHelp.toolTip = "Návod krok za krokom"
        let groqRow = NSStackView(views: [groqField, groqSave, groqGet, groqHelp])
        groqRow.orientation = .horizontal

        let stack = UI.vstack([section("Odkazy na Vimeo"), linksInfo, defaultRow, browserRow,
                               UI.separator(),
                               section("Preklad prepisu"), trInfo, deeplRow,
                               UI.separator(),
                               section("AI prepis (Groq)"), groqInfo, groqRow,
                               UI.separator(),
                               section("Vimeo API token (nepovinné)"), tokenInfo, tokenRow, tokenBottom],
                              spacing: 10, insets: NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20))
        let root = NSView()
        root.addSubview(stack)
        UI.pin(stack, to: root)
        root.widthAnchor.constraint(equalToConstant: 560).isActive = true
        window?.contentView = root
        refresh()
    }

    func refresh() {
        let fw = BrowserForwarder.shared
        if fw.isDefaultBrowser {
            defaultStatus.stringValue = "✓ Vimeo Viewer je predvolený prehliadač"
            defaultStatus.textColor = .systemGreen
            defaultButton.title = "Vrátiť \(fw.fallbackBrowserName)"
        } else {
            defaultStatus.stringValue = "Vimeo odkazy sa zatiaľ otvárajú v inom prehliadači"
            defaultStatus.textColor = .secondaryLabelColor
            defaultButton.title = "Nastaviť ako predvolený prehliadač"
        }
        browsers = fw.installedBrowsers()
        if !browsers.contains(where: { $0.id.lowercased() == "com.apple.safari" }) {
            browsers.insert((id: "com.apple.Safari", name: "Safari"), at: 0)
        }
        browserPopup.removeAllItems()
        browserPopup.addItems(withTitles: browsers.map { $0.name })
        let cur = fw.fallbackBundleID.lowercased()
        if let i = browsers.firstIndex(where: { $0.id.lowercased() == cur }) { browserPopup.selectItem(at: i) }
        tokenStatus.stringValue = VimeoAPI.shared.token == nil ? "Token nie je nastavený" : "✓ Token je uložený"
    }

    @objc private func toggleDefault() {
        let fw = BrowserForwarder.shared
        if fw.isDefaultBrowser { fw.restoreDefaultBrowser() } else { fw.makeDefaultBrowser() }
        // macOS sa pýta cez systémový dialóg – stav overíme o chvíľu.
        for delay in [1.0, 3.0, 6.0] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.refresh() }
        }
    }

    @objc private func browserChanged() {
        let i = browserPopup.indexOfSelectedItem
        guard i >= 0, i < browsers.count else { return }
        BrowserForwarder.shared.fallbackBundleID = browsers[i].id
    }

    @objc private func saveToken() {
        VimeoAPI.shared.token = tokenField.stringValue
        tokenField.stringValue = ""
        refresh()
    }

    @objc private func saveGroq() {
        AITranscriber.groqKey = groqField.stringValue
        groqField.window?.makeFirstResponder(nil)
    }

    @objc private func openGroq() {
        BrowserForwarder.shared.open([URL(string: "https://console.groq.com/keys")!])
    }

    @objc private func saveDeepL() {
        Translator.deeplKey = deeplField.stringValue
        deeplField.window?.makeFirstResponder(nil)
    }

    @objc private func removeToken() {
        VimeoAPI.shared.token = nil
        refresh()
    }

    @objc private func openDeveloper() {
        BrowserForwarder.shared.open([URL(string: "https://developer.vimeo.com/apps")!])
    }

    func windowDidBecomeKey(_ notification: Notification) { refresh() }
}
