import AppKit

final class PreferencesWindowController: NSWindowController, NSWindowDelegate {
    private let browserPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private let defaultStatus = UI.label("", size: 12)
    private let defaultButton = NSButton(title: "", target: nil, action: nil)
    private var groqRow: SavedValueRow!
    private var tokenRow: SavedValueRow!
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
        let tokenInfo = UI.wrappingLabel("Nie je potrebný – knižnica aj komentáre fungujú s prihlásením do Vimea v aplikácii. Ak ho predsa chcete použiť: developer.vimeo.com/apps → vytvorte aplikáciu → „Generate an access token“ (Public, Private, Interact).")
        tokenRow = SavedValueRow(placeholder: "Vimeo osobný prístupový token",
                                 savedText: { VimeoAPI.shared.token.map { "✓ Token je uložený (…\($0.suffix(4)))" } },
                                 emptyText: "Token nie je nastavený (netreba).", editTitle: "Zadať token…",
                                 extra: UI.button("developer.vimeo.com", symbol: "safari", target: self, action: #selector(openDeveloper)),
                                 save: { VimeoAPI.shared.token = $0 }, remove: { VimeoAPI.shared.token = nil })

        // Preklad prepisu
        let trInfo = UI.wrappingLabel("Prepis sa dá v paneli Prepis zobraziť v origináli alebo preložiť (voľba Jazyk). Preklad je úplne zadarmo a bez nastavovania – Google Prekladač, pri výpadku open-source Lingva Translate.")

        // Groq
        let groqInfo = UI.wrappingLabel("AI prepis a AI zhrnutie (karty v paneli Prepis) používajú službu Groq. Aplikácia má zabudovaný kľúč, takže funguje hneď. Vlastný kľúč (zadarmo na console.groq.com) zadajte len ak chcete používať svoj účet.")
        let groqHelp = NSButton(title: "", target: AppDelegate.shared, action: #selector(AppDelegate.showGroqHelp(_:)))
        groqHelp.bezelStyle = .helpButton
        groqHelp.toolTip = "Návod krok za krokom"
        groqRow = SavedValueRow(placeholder: "Váš Groq API kľúč (gsk_…)",
                                savedText: { AITranscriber.customGroqKey.map { "✓ Používa sa váš kľúč (…\($0.suffix(4)))" } },
                                emptyText: "✓ Používa sa zabudovaný kľúč aplikácie – netreba nič nastavovať.", editTitle: "Použiť vlastný kľúč…",
                                extra: groqHelp,
                                save: { AITranscriber.customGroqKey = $0 }, remove: { AITranscriber.customGroqKey = nil })

        let stack = UI.vstack([section("Odkazy na Vimeo"), linksInfo, defaultRow, browserRow,
                               UI.separator(),
                               section("Preklad prepisu"), trInfo,
                               UI.separator(),
                               section("AI prepis a AI zhrnutie (Groq)"), groqInfo, groqRow,
                               UI.separator(),
                               section("Vimeo API token (nepovinné)"), tokenInfo, tokenRow],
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
        groqRow?.refresh()
        tokenRow?.refresh()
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

    @objc private func openDeveloper() {
        BrowserForwarder.shared.open([URL(string: "https://developer.vimeo.com/apps")!])
    }

    func windowDidBecomeKey(_ notification: Notification) { refresh() }
}

/// Uložená hodnota (kľúč, token): ak je uložená, ukáže sa len stav + Zmeniť/Odstrániť; pole sa zobrazí až pri úprave.
final class SavedValueRow: NSStackView {
    private let statusLabel = UI.label("", size: 12)
    private let field = NSSecureTextField()
    private var editButton: NSButton!
    private var removeButton: NSButton!
    private var saveButton: NSButton!
    private var cancelButton: NSButton!
    private let displayRow = NSStackView()
    private let editRow = NSStackView()
    private let savedText: () -> String?
    private let emptyText: String
    private let editTitle: String
    private let save: (String) -> Void
    private let remove: () -> Void

    init(placeholder: String, savedText: @escaping () -> String?, emptyText: String, editTitle: String,
         extra: NSView?, save: @escaping (String) -> Void, remove: @escaping () -> Void) {
        self.savedText = savedText
        self.emptyText = emptyText
        self.editTitle = editTitle
        self.save = save
        self.remove = remove
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 6
        editButton = UI.button(editTitle, target: self, action: #selector(beginEdit))
        removeButton = UI.button("Odstrániť", target: self, action: #selector(doRemove))
        saveButton = UI.button("Uložiť", target: self, action: #selector(doSave))
        saveButton.keyEquivalent = "\r"
        cancelButton = UI.button("Zrušiť", target: self, action: #selector(cancelEdit))
        field.placeholderString = placeholder
        field.target = self
        field.action = #selector(doSave)
        for v in [editButton!, removeButton!, saveButton!, cancelButton!] as [NSView] { v.setContentHuggingPriority(.required, for: .horizontal) }
        statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        displayRow.orientation = .horizontal
        displayRow.spacing = 8
        for v in [statusLabel, NSView(), editButton!, removeButton!] as [NSView] { displayRow.addArrangedSubview(v) }
        if let e = extra { e.setContentHuggingPriority(.required, for: .horizontal); displayRow.addArrangedSubview(e) }
        editRow.orientation = .horizontal
        editRow.spacing = 8
        for v in [field, saveButton!, cancelButton!] as [NSView] { editRow.addArrangedSubview(v) }
        for r in [displayRow, editRow] {
            addArrangedSubview(r)
            r.translatesAutoresizingMaskIntoConstraints = false
            r.leadingAnchor.constraint(equalTo: leadingAnchor).isActive = true
            r.trailingAnchor.constraint(equalTo: trailingAnchor).isActive = true
        }
        refresh()
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    func refresh() {
        let saved = savedText()
        statusLabel.stringValue = saved ?? emptyText
        statusLabel.textColor = (saved != nil || emptyText.hasPrefix("✓")) ? .systemGreen : .secondaryLabelColor
        editButton.title = saved != nil ? "Zmeniť…" : editTitle
        removeButton.isHidden = saved == nil
        editRow.isHidden = true
        displayRow.isHidden = false
    }

    @objc private func beginEdit() {
        field.stringValue = ""
        displayRow.isHidden = true
        editRow.isHidden = false
        window?.makeFirstResponder(field)
    }

    @objc private func cancelEdit() { refresh() }

    @objc private func doSave() {
        let v = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !v.isEmpty else { NSSound.beep(); return }
        save(v)
        field.stringValue = ""
        refresh()
    }

    @objc private func doRemove() {
        remove()
        refresh()
    }
}
