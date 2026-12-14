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

    private var pages: [NSView] = []
    private var tabButtons: [NSButton] = []
    private let pageHost = NSView()

    /// Riadok „popis vľavo, ovládací prvok vpravo“ (štýl TC Logger / Rundown Companion).
    private func field(_ title: String, _ control: NSView) -> NSStackView {
        let row = NSStackView(views: [UI.label(title, size: 13), NSView(), control])
        row.orientation = .horizontal
        row.spacing = 10
        row.alignment = .centerY
        return row
    }

    private func sectionTitle(_ s: String) -> NSTextField {
        let l = UI.label(s.uppercased(), size: 11, weight: .semibold, color: .secondaryLabelColor)
        l.attributedStringValue = NSAttributedString(string: s.uppercased(), attributes: [
            .font: NSFont.systemFont(ofSize: 11, weight: .semibold),
            .foregroundColor: NSColor.secondaryLabelColor,
            .kern: 0.6])
        return l
    }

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
        let browserRow = field("Ostatné odkazy otvárať v:", browserPopup)

        // Preklad prepisu
        let trInfo = UI.wrappingLabel("Prepis sa dá v paneli Prepis zobraziť v origináli alebo preložiť (voľba Jazyk). Preklad je úplne zadarmo a bez nastavovania – Google Prekladač, pri výpadku open-source Lingva Translate.")

        // Obraz v obraze
        let themePopup = NSPopUpButton(frame: .zero, pullsDown: false)
        themePopup.addItems(withTitles: ["Automatický (podľa systému)", "Svetlý", "Tmavý"])
        let themeKeys = ["auto", "light", "dark"]
        themePopup.selectItem(at: themeKeys.firstIndex(of: UserDefaults.standard.string(forKey: "appearance") ?? "auto") ?? 0)
        themePopup.target = self
        themePopup.action = #selector(themeChanged(_:))
        themePopup.identifier = NSUserInterfaceItemIdentifier("themePopup")
        let themeRow = field("Vzhľad:", themePopup)
        let uiInfo = UI.wrappingLabel("Nové rozhranie (rovnaké ako vo Windows) je predvolené. Ak ho chcete vypnúť a používať pôvodné natívne okno, zapnite túto voľbu. Zmena sa prejaví pri ďalšom otvorení okna.")
        let nativeCheck = NSButton(checkboxWithTitle: "Používať pôvodné (natívne) rozhranie", target: self, action: #selector(nativeUIChanged(_:)))
        nativeCheck.state = AppDelegate.useNativeUI ? .on : .off

        let pipInfo = UI.wrappingLabel("Tlačidlo obrazu v obraze je v lište pod videom. Video sa otvorí v malom okne navrchu. Ak je táto voľba zapnutá, vedľa neho zostane aj prepis, ktorý sledujete (Automatický alebo AI prepis), a aktuálny riadok sa zvýrazňuje. Kliknutím na riadok sa video presunie na daný čas.")
        let pipCheck = NSButton(checkboxWithTitle: "Pri obraze v obraze zobrazovať aj prepis", target: self, action: #selector(pipCheckChanged(_:)))
        pipCheck.state = PiPTranscriptPanel.enabled ? .on : .off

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

        // Vimeo účet / token
        let tokenInfo = UI.wrappingLabel("Nie je potrebný – knižnica aj komentáre fungujú s prihlásením do Vimea v aplikácii. Ak ho predsa chcete použiť: developer.vimeo.com/apps → vytvorte aplikáciu → „Generate an access token“ (Public, Private, Interact).")
        tokenRow = SavedValueRow(placeholder: "Vimeo osobný prístupový token",
                                 savedText: { VimeoAPI.shared.token.map { "✓ Token je uložený (…\($0.suffix(4)))" } },
                                 emptyText: "Token nie je nastavený (netreba).", editTitle: "Zadať token…",
                                 extra: UI.button("developer.vimeo.com", symbol: "safari", target: self, action: #selector(openDeveloper)),
                                 save: { VimeoAPI.shared.token = $0 }, remove: { VimeoAPI.shared.token = nil })

        func page(_ views: [NSView]) -> NSView {
            let v = UI.vstack(views, spacing: 10, insets: NSEdgeInsets(top: 16, left: 22, bottom: 18, right: 22))
            return v
        }
        pages = [
            page([sectionTitle("Vzhľad"), themeRow,
                  UI.separator(),
                  sectionTitle("Rozhranie"), uiInfo, nativeCheck,
                  UI.separator(),
                  sectionTitle("Odkazy na Vimeo"), linksInfo, defaultRow, browserRow,
                  UI.separator(),
                  sectionTitle("Preklad prepisu"), trInfo]),
            page([sectionTitle("Obraz v obraze (PiP)"), pipInfo, pipCheck]),
            page([sectionTitle("AI prepis a zhrnutie (Groq)"), groqInfo, groqRow]),
            page([sectionTitle("Vimeo účet (nepovinné)"), tokenInfo, tokenRow]),
        ]

        // Záložky – rovnaký štýl ako v TC Logger (zvýraznená pilulka)
        let titles = ["Všeobecné", "Obraz v obraze", "AI prepis", "Vimeo účet"]
        tabButtons = titles.enumerated().map { i, t in
            let b = NSButton(title: t, target: self, action: #selector(tabTapped(_:)))
            b.isBordered = false
            b.font = .systemFont(ofSize: 12)
            b.tag = i
            b.wantsLayer = true
            b.layer?.cornerRadius = 6
            b.layer?.borderWidth = 1
            return b
        }
        var tabViews: [NSView] = tabButtons
        tabViews.append(NSView())
        let tabs = NSStackView(views: tabViews)
        tabs.orientation = .horizontal
        tabs.spacing = 4
        tabs.edgeInsets = NSEdgeInsets(top: 10, left: 16, bottom: 10, right: 16)
        let tabBar = NSView()
        tabBar.addSubview(tabs)
        UI.pin(tabs, to: tabBar)

        pageHost.translatesAutoresizingMaskIntoConstraints = false
        for pg in pages {
            pageHost.addSubview(pg)
            UI.pin(pg, to: pageHost)
            pg.isHidden = true
        }

        let root = NSView()
        let sep = UI.separator()
        let column = UI.vstack([tabBar, sep, pageHost], spacing: 0, insets: NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0))
        root.addSubview(column)
        UI.pin(column, to: root)
        root.widthAnchor.constraint(equalToConstant: 600).isActive = true
        root.heightAnchor.constraint(equalToConstant: 470).isActive = true
        window?.contentView = root
        window?.setContentSize(NSSize(width: 600, height: 470))
        selectPage(0)
        refresh()
    }

    @objc private func tabTapped(_ sender: NSButton) { selectPage(sender.tag) }

    private func selectPage(_ i: Int) {
        for (j, pg) in pages.enumerated() { pg.isHidden = j != i }
        for (j, b) in tabButtons.enumerated() {
            let on = j == i
            b.contentTintColor = on ? .labelColor : .secondaryLabelColor
            b.layer?.backgroundColor = on ? NSColor.controlBackgroundColor.cgColor : NSColor.clear.cgColor
            b.layer?.borderColor = (on ? NSColor.separatorColor : NSColor.clear).cgColor
        }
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

    @objc private func themeChanged(_ sender: NSPopUpButton) {
        let keys = ["auto", "light", "dark"]
        let i = sender.indexOfSelectedItem
        guard i >= 0, i < keys.count else { return }
        UserDefaults.standard.set(keys[i], forKey: "appearance")
        UI.applyAppearance()
    }

    @objc private func nativeUIChanged(_ sender: NSButton) {
        UserDefaults.standard.set(sender.state == .on, forKey: "nativeUI")
    }

    @objc private func pipCheckChanged(_ sender: NSButton) {
        PiPTranscriptPanel.enabled = sender.state == .on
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
