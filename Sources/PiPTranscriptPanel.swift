import AppKit

/// Plávajúce okno s prepisom pri obraze v obraze. Zostáva navrchu a je zmenšené vedľa videa,
/// takže pri sledovaní videa vidno aj aktuálny riadok prepisu.
final class PiPTranscriptPanel: NSPanel, NSWindowDelegate {
    static let shared = PiPTranscriptPanel()
    static let enabledKey = "pipWithTranscript"

    /// Zapnuté = pri obraze v obraze sa ukáže aj prepis (predvolene zapnuté).
    static var enabled: Bool {
        get { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: enabledKey) }
    }

    /// Klik na riadok – presun videa na daný čas.
    var onSeek: ((Double) -> Void)?
    /// Zavrel ho používateľ.
    var onClose: (() -> Void)?

    private let textView = PiPTextView()
    private let scroll = NSScrollView()
    private var cues: [Cue] = []
    private var signature = ""
    private var ranges: [NSRange] = []
    private var highlighted: Int?

    private init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 330, height: 260),
                   styleMask: [.titled, .closable, .resizable, .utilityWindow, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        title = "Prepis"
        isFloatingPanel = true
        level = .floating
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = true
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        minSize = NSSize(width: 240, height: 120)
        alphaValue = 0.96
        delegate = self

        textView.isEditable = false
        textView.isSelectable = false
        textView.drawsBackground = false
        textView.textContainerInset = NSSize(width: 12, height: 10)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.onClickIndex = { [weak self] i in self?.seekToCue(i) }
        scroll.documentView = textView
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.autohidesScrollers = true
        contentView = scroll
        setFrameAutosaveName("PiPTranscript")
    }

    /// Ukáže panel pri pravom dolnom rohu, ak ešte nemá uloženú pozíciu.
    func present(cues newCues: [Cue]) {
        setCues(newCues)
        if !isVisible, !UserDefaults.standard.bool(forKey: "NSWindow Frame PiPTranscript") {
            let vf = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
            setFrameOrigin(NSPoint(x: vf.maxX - frame.width - 24, y: vf.minY + 24))
        }
        orderFrontRegardless()
    }

    /// Aktualizuje obsah len vtedy, keď sa zmenil prepis (napr. preklad alebo iný jazyk).
    func setCues(_ newCues: [Cue]) {
        let sig = "\(newCues.count)|\(newCues.first?.text ?? "")|\(newCues.last?.text ?? "")"
        guard sig != signature else { return }
        signature = sig
        cues = newCues
        highlighted = nil
        render()
    }

    func update(time: Double) {
        guard !cues.isEmpty else { return }
        var lo = 0, hi = cues.count - 1, found = -1
        while lo <= hi {
            let mid = (lo + hi) / 2
            if cues[mid].start <= time + 0.15 { found = mid; lo = mid + 1 } else { hi = mid - 1 }
        }
        let idx: Int? = found >= 0 ? found : nil
        guard idx != highlighted else { return }
        guard let lm = textView.layoutManager else { return }
        if let old = highlighted, old < ranges.count {
            lm.removeTemporaryAttribute(.backgroundColor, forCharacterRange: ranges[old])
        }
        highlighted = idx
        guard let i = idx, i < ranges.count else { return }
        lm.addTemporaryAttribute(.backgroundColor, value: UI.brand.withAlphaComponent(0.28), forCharacterRange: ranges[i])
        scrollTo(ranges[i])
    }

    private func seekToCue(_ i: Int) {
        guard i >= 0, i < cues.count else { return }
        onSeek?(cues[i].start)
    }

    private func render() {
        ranges = []
        guard !cues.isEmpty else {
            textView.textStorage?.setAttributedString(NSAttributedString(
                string: "Prepis sa zobrazí, keď je načítaný.",
                attributes: [.font: NSFont.systemFont(ofSize: 12), .foregroundColor: NSColor.secondaryLabelColor]))
            return
        }
        let out = NSMutableAttributedString()
        let body: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.labelColor]
        let stamp: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold),
                                                    .foregroundColor: UI.brand]
        let style = NSMutableParagraphStyle(); style.paragraphSpacing = 8
        for c in cues {
            let start = out.length
            out.append(NSAttributedString(string: VimeoLinks.formatTime(c.start) + "  ", attributes: stamp.merging([.paragraphStyle: style]) { $1 }))
            out.append(NSAttributedString(string: c.text + "\n", attributes: body.merging([.paragraphStyle: style]) { $1 }))
            ranges.append(NSRange(location: start, length: out.length - start))
        }
        textView.textStorage?.setAttributedString(out)
        textView.cueRanges = ranges
        textView.scroll(.zero)
    }

    private func scrollTo(_ range: NSRange) {
        guard let lm = textView.layoutManager, let tc = textView.textContainer else { return }
        let glyphs = lm.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        var rect = lm.boundingRect(forGlyphRange: glyphs, in: tc)
        rect.origin.y += textView.textContainerOrigin.y
        let visible = scroll.contentView.bounds
        if rect.minY < visible.minY + 20 || rect.maxY > visible.maxY - 20 {
            let maxY = max(0, textView.bounds.height - visible.height)
            let target = min(maxY, max(0, rect.midY - visible.height / 3))
            scroll.contentView.setBoundsOrigin(NSPoint(x: 0, y: target))
            scroll.reflectScrolledClipView(scroll.contentView)
        }
    }

    func windowWillClose(_ notification: Notification) { onClose?() }
}

/// Textové pole s klikaním na riadky (presun videa na čas riadku).
final class PiPTextView: NSTextView {
    var onClickIndex: ((Int) -> Void)?
    var cueRanges: [NSRange] = []

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        let idx = characterIndexForInsertion(at: p)
        if let i = cueRanges.firstIndex(where: { NSLocationInRange(idx, $0) }) { onClickIndex?(i) }
    }
}
