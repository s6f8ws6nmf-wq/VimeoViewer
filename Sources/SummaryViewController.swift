import AppKit

/// Panel Prepis s prepínačom: Automatický prepis (Vimeo) | AI prepis (Groq) | AI zhrnutie.
final class TranscriptHostViewController: NSViewController {
    enum Tab: Int { case auto = 0, ai = 1, summary = 2 }
    let auto: TranscriptViewController
    let ai: TranscriptViewController
    let summary = SummaryViewController()
    private let segmented = NSSegmentedControl(labels: ["Automatický", "AI prepis", "AI zhrnutie"],
                                               trackingMode: .selectOne, target: nil, action: nil)
    private let tabKey = "transcriptTab"
    var onTabChanged: (() -> Void)?

    init(auto: TranscriptViewController, ai: TranscriptViewController) {
        self.auto = auto
        self.ai = ai
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    var tab: Tab { Tab(rawValue: segmented.selectedSegment) ?? .auto }
    /// Riadky prepisu, ktorý je práve vybraný (Automatický / AI prepis; zhrnutie nemá časy).
    var activeCues: [Cue] { tab == .ai ? ai.currentCues : auto.currentCues }

    override func loadView() {
        let root = UI.vibrant(.sidebar)
        segmented.target = self
        segmented.action = #selector(tabChanged)
        segmented.controlSize = .small
        segmented.font = .systemFont(ofSize: 11, weight: .medium)
        segmented.segmentDistribution = .fillEqually
        segmented.selectedSegmentBezelColor = UI.brand
        segmented.setToolTip("Prepis z Vimea (titulky videa)", forSegment: 0)
        segmented.setToolTip("Presnejší prepis zvuku umelou inteligenciou (Groq Whisper)", forSegment: 1)
        segmented.setToolTip("AI zhrnutie videa: obsah, kľúčové momenty a kapitoly s časmi", forSegment: 2)
        segmented.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(240), for: .horizontal)
        segmented.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(segmented)

        let body = NSView()
        body.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(body)
        NSLayoutConstraint.activate([
            segmented.topAnchor.constraint(equalTo: root.topAnchor, constant: 8),
            segmented.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 10),
            segmented.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -10),
            body.topAnchor.constraint(equalTo: segmented.bottomAnchor, constant: 2),
            body.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            body.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            body.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])
        for vc in [auto, ai, summary] as [NSViewController] {
            addChild(vc)
            body.addSubview(vc.view)
            UI.pin(vc.view, to: body)
        }
        summary.cueSource = { [weak self] in
            guard let self = self else { return nil }
            if !self.ai.sourceCues.isEmpty { return (self.ai.sourceCues, "AI prepisu") }
            if !self.auto.sourceCues.isEmpty { return (self.auto.sourceCues, "automatického prepisu") }
            return nil
        }
        view = root
        select(Tab(rawValue: UserDefaults.standard.integer(forKey: tabKey)) ?? .auto)
    }

    func select(_ t: Tab) {
        _ = view
        segmented.selectedSegment = t.rawValue
        auto.view.isHidden = t != .auto
        ai.view.isHidden = t != .ai
        summary.view.isHidden = t != .summary
        UserDefaults.standard.set(t.rawValue, forKey: tabKey)
        onTabChanged?()
    }

    @objc private func tabChanged() { select(tab) }
}

/// AI zhrnutie videa (Groq Llama) – zhrnutie, kľúčové momenty a kapitoly s klikateľnými časmi.
final class SummaryViewController: NSViewController, NSTextViewDelegate {
    var onSeek: ((Double) -> Void)?
    var onOpenSettings: (() -> Void)?
    var titleProvider: (() -> String?)?
    var cueSource: (() -> ([Cue], String)?)?

    private let langPopup = NSPopUpButton(frame: .zero, pullsDown: false)
    private var button: NSButton!
    private let spinner = NSProgressIndicator()
    private let statusLabel = UI.label("", size: 11, color: .secondaryLabelColor)
    private var textView: NSTextView!
    private var ref: VimeoVideoRef?
    private var text = ""
    private var running = false
    private var runID = UUID()

    static let langs: [(String, String)] = [("Slovenčina", "slovenčina"), ("Čeština", "čeština"), ("English", "English"),
                                            ("Deutsch", "Deutsch"), ("Magyar", "magyar"), ("Polski", "polski")]
    private let langKey = "summaryLang"

    private var cacheKey: String? {
        guard let r = ref else { return nil }
        return "\(r.id)-\(SummaryViewController.langs[max(0, langPopup.indexOfSelectedItem)].1)"
    }

    override func loadView() {
        let root = NSView()
        let actions = NSPopUpButton(frame: .zero, pullsDown: true)
        actions.isBordered = false
        actions.setContentHuggingPriority(.required, for: .horizontal)
        let menu = NSMenu()
        let icon = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        icon.image = NSImage(systemSymbolName: "ellipsis.circle", accessibilityDescription: "Akcie")
        menu.addItem(icon)
        menu.addItem(withTitle: "Kopírovať zhrnutie", action: #selector(copyText), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Uložiť zhrnutie ako .txt…", action: #selector(saveText), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Zmazať uložené zhrnutie", action: #selector(deleteCached), keyEquivalent: "").target = self
        actions.menu = menu
        let help = NSButton(title: "", target: AppDelegate.shared, action: #selector(AppDelegate.showGroqHelp(_:)))
        help.bezelStyle = .helpButton
        help.controlSize = .small
        help.toolTip = "Ako získať a vložiť bezplatný Groq API kľúč – návod krok za krokom"
        help.setContentHuggingPriority(.required, for: .horizontal)
        let header = UI.header("AI zhrnutie", symbol: "sparkles", accessories: [help, actions])

        langPopup.addItems(withTitles: SummaryViewController.langs.map { $0.0 })
        langPopup.controlSize = .small
        langPopup.font = .systemFont(ofSize: 11)
        langPopup.toolTip = "Jazyk zhrnutia"
        if let s = UserDefaults.standard.string(forKey: langKey), let i = SummaryViewController.langs.firstIndex(where: { $0.1 == s }) {
            langPopup.selectItem(at: i)
        }
        langPopup.target = self
        langPopup.action = #selector(langChanged)
        button = NSButton(title: "Zhrnúť video", image: NSImage(systemSymbolName: "sparkles", accessibilityDescription: nil) ?? NSImage(),
                          target: self, action: #selector(generate))
        button.imagePosition = .imageLeading
        button.bezelStyle = .rounded
        button.bezelColor = UI.brand
        button.controlSize = .small
        button.font = .systemFont(ofSize: 11, weight: .semibold)
        button.setContentHuggingPriority(.required, for: .horizontal)
        for c in [langPopup, button!] as [NSView] {
            c.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(240), for: .horizontal)
        }
        let row = NSStackView(views: [langPopup, button])
        row.orientation = .horizontal
        row.spacing = 6

        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        let status = NSStackView(views: [spinner, statusLabel])
        status.orientation = .horizontal
        status.spacing = 6

        let (sv, tv) = UI.scrollingTextView()
        textView = tv
        sv.drawsBackground = false
        tv.drawsBackground = false
        tv.delegate = self

        let stack = UI.vstack([header, row, status, UI.separator(), sv], spacing: 6)
        root.addSubview(stack)
        UI.pin(stack, to: root)
        view = root
        showMessage("AI zhrnutie vytvoríte po otvorení videa.")
    }

    // MARK: Načítanie

    func load(_ r: VimeoVideoRef) {
        _ = view
        ref = r
        runID = UUID()
        running = false
        spinner.stopAnimation(nil)
        button.isEnabled = true
        statusLabel.stringValue = ""
        showCachedOrHint()
    }

    private func showCachedOrHint() {
        if let k = cacheKey, let c = AISummarizer.cached(k) {
            button.title = "Zhrnúť znova"
            show(c)
        } else {
            text = ""
            button.title = "Zhrnúť video"
            showMessage("Kliknite „Zhrnúť video“ – umelá inteligencia prečíta prepis a napíše:\n\n• o čom video je\n• kľúčové momenty s časmi\n• kapitoly a postavy\n\nPoužije sa AI prepis (ak existuje), inak automatický prepis z Vimea. Časy v zhrnutí sú klikateľné.")
        }
    }

    @objc private func langChanged() {
        UserDefaults.standard.set(SummaryViewController.langs[langPopup.indexOfSelectedItem].1, forKey: langKey)
        if !running && ref != nil { showCachedOrHint() }
    }

    @objc private func generate() {
        guard let r = ref, !running else { return }
        guard AITranscriber.groqKey != nil else {
            let a = NSAlert()
            a.messageText = "Chýba Groq API kľúč"
            a.informativeText = "AI zhrnutie používa bezplatný Groq API kľúč (rovnaký ako AI prepis). Vytvoríte ho za 2 minúty – pozrite si podrobný návod krok za krokom."
            a.addButton(withTitle: "Otvoriť Nastavenia")
            a.addButton(withTitle: "Zobraziť návod")
            a.addButton(withTitle: "Zrušiť")
            let r = a.runModal()
            if r == .alertFirstButtonReturn { onOpenSettings?() }
            if r == .alertSecondButtonReturn { AppDelegate.shared.showGroqHelp(nil) }
            return
        }
        guard let src = cueSource?(), !src.0.isEmpty else {
            showMessage("Zatiaľ nie je k dispozícii žiadny prepis.\n\nPočkajte, kým sa načíta automatický prepis, alebo v karte „AI prepis“ vytvorte AI prepis – potom kliknite „Zhrnúť video“.")
            return
        }
        let (cues, source) = src
        let lang = SummaryViewController.langs[langPopup.indexOfSelectedItem].1
        let key = cacheKey
        let id = UUID()
        runID = id
        running = true
        button.isEnabled = false
        spinner.startAnimation(nil)
        statusLabel.stringValue = "Pripravujem…"
        showMessage("AI analyzuje video z \(source)…")
        AISummarizer.run(cues: cues, title: titleProvider?() ?? "Video \(r.id)", language: lang, progress: { [weak self] s in
            guard let self = self, self.runID == id else { return }
            self.statusLabel.stringValue = s
        }) { [weak self] result in
            guard let self = self, self.runID == id else { return }
            self.running = false
            self.button.isEnabled = true
            self.spinner.stopAnimation(nil)
            switch result {
            case .success(let t):
                if let k = key { AISummarizer.store(k, t) }
                self.button.title = "Zhrnúť znova"
                self.statusLabel.stringValue = "Hotovo – zhrnutie z \(source)"
                self.show(t)
            case .failure(let e):
                self.statusLabel.stringValue = ""
                self.showMessage(e.localizedDescription)
            }
        }
    }

    // MARK: Vykreslenie

    private func showMessage(_ s: String) {
        let p = NSMutableParagraphStyle()
        p.alignment = .center
        p.lineSpacing = 2
        textView.textStorage?.setAttributedString(NSAttributedString(string: "\n" + s, attributes: [
            .font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: p]))
    }

    private static let timeRegex = try! NSRegularExpression(pattern: "\\[?((?:\\d{1,2}:)?\\d{1,2}:\\d{2})\\]?")

    private static func seconds(_ s: String) -> Double {
        s.split(separator: ":").reduce(0) { $0 * 60 + (Double($1) ?? 0) }
    }

    private func show(_ t: String) {
        text = t
        let out = NSMutableAttributedString()
        let body = NSMutableParagraphStyle()
        body.lineSpacing = 2
        body.paragraphSpacing = 6
        let bullet = NSMutableParagraphStyle()
        bullet.lineSpacing = 2
        bullet.paragraphSpacing = 5
        bullet.headIndent = 12
        let headStyle = NSMutableParagraphStyle()
        headStyle.paragraphSpacingBefore = 10
        headStyle.paragraphSpacing = 4
        for raw in t.components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            let letters = line.filter { $0.isLetter }
            let isHeading = !letters.isEmpty && letters == letters.uppercased() && line.count < 40 && !line.hasPrefix("-")
            if isHeading {
                out.append(NSAttributedString(string: line.capitalized(with: Locale(identifier: "sk")) + "\n", attributes: [
                    .font: NSFont.systemFont(ofSize: 12, weight: .bold), .foregroundColor: UI.brand, .paragraphStyle: headStyle]))
                continue
            }
            var l = line
            let isBullet = l.hasPrefix("- ") || l.hasPrefix("• ") || l.hasPrefix("* ")
            if isBullet { l = "•  " + l.dropFirst(2) }
            let a = NSMutableAttributedString(string: l + "\n", attributes: [
                .font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.labelColor,
                .paragraphStyle: isBullet ? bullet : body])
            let ns = l as NSString
            for m in SummaryViewController.timeRegex.matches(in: l, range: NSRange(location: 0, length: ns.length)) {
                let t = SummaryViewController.seconds(ns.substring(with: m.range(at: 1)))
                a.addAttributes([.link: "seek:\(t)", .foregroundColor: UI.brandLight,
                                 .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold)], range: m.range)
            }
            out.append(a)
        }
        textView.textStorage?.setAttributedString(out)
        textView.scrollToBeginningOfDocument(nil)
    }

    func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
        let s = (link as? URL)?.absoluteString ?? (link as? String) ?? ""
        if s.hasPrefix("seek:"), let t = Double(s.dropFirst(5)) { onSeek?(t); return true }
        return false
    }

    // MARK: Akcie

    @objc private func copyText() {
        guard !text.isEmpty else { NSSound.beep(); return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    @objc private func saveText() {
        guard !text.isEmpty, let w = view.window else { NSSound.beep(); return }
        let p = NSSavePanel()
        p.allowedFileTypes = ["txt"]
        p.nameFieldStringValue = "\(titleProvider?() ?? "video") – AI zhrnutie.txt"
        p.beginSheetModal(for: w) { [weak self] r in
            guard r == .OK, let u = p.url, let t = self?.text else { return }
            try? t.write(to: u, atomically: true, encoding: .utf8)
        }
    }

    @objc private func deleteCached() {
        guard let k = cacheKey else { return }
        AISummarizer.remove(k)
        if !running { showCachedOrHint() }
    }
}
