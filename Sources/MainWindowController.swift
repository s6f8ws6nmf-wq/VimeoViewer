import AppKit
import WebKit

/// Hlavné okno: režim „Prehliadať“ (vimeo.com) a režim „Video“ so štyrmi panelmi
/// – Prepis | Video | Komentáre / Zdieľanie.
final class MainWindowController: NSWindowController, NSWindowDelegate, NSToolbarDelegate,
                                  WKNavigationDelegate, WKUIDelegate, PlayerDelegate {
    enum Mode: Int { case browse = 0, video = 1, library = 2 }
    /// Poradie segmentov v lište: Knižnica | Prehliadať | Video
    private static let segmentModes: [Mode] = [.library, .video]
    let library = LibraryViewController()
    let aiTranscript: TranscriptViewController = {
        let t = TranscriptViewController()
        t.isAI = true
        return t
    }()
    private(set) lazy var transcriptHost = TranscriptHostViewController(auto: transcript, ai: aiTranscript)
    var summary: SummaryViewController { transcriptHost.summary }
    let timeline = CommentTimelineView()
    private var controls: PlayerControlsView!
    private var lastNonVideoMode: Mode = .library

    static let defaultHomeURL = URL(string: "https://vimeo.com/")!
    private static let homeKey = "homeURL"

    /// Úvodná stránka – dá sa nastaviť (napr. na Team library).
    static var homeURL: URL {
        get {
            if let s = UserDefaults.standard.string(forKey: homeKey), let u = URL(string: s) { return u }
            return defaultHomeURL
        }
        set { UserDefaults.standard.set(newValue.absoluteString, forKey: homeKey) }
    }

    /// Nastaví práve zobrazenú stránku vimeo.com ako úvodnú.
    func setCurrentPageAsHome() {
        if mode == .library {
            MainWindowController.startsInLibrary = true
            let a = NSAlert()
            a.messageText = "Úvodná obrazovka: Knižnica"
            a.informativeText = "Po spustení sa zobrazí Knižnica s naposledy vybraným priečinkom."
            if let w = window { a.beginSheetModal(for: w, completionHandler: nil) } else { a.runModal() }
            return
        }
        guard let u = browseView.url, VimeoLinks.isVimeoSiteHost(u.host) else {
            let a = NSAlert()
            a.messageText = "Najprv otvorte stránku na vimeo.com"
            a.informativeText = "V režime Prehliadať prejdite na stránku, ktorá sa má zobrazovať po spustení (napr. Team library), a potom zvoľte túto položku znova."
            if let w = window { a.beginSheetModal(for: w, completionHandler: nil) } else { a.runModal() }
            return
        }
        MainWindowController.homeURL = u
        MainWindowController.startsInLibrary = false
        let a = NSAlert()
        a.messageText = "Úvodná stránka nastavená"
        a.informativeText = "Po spustení a pri tlačidle Domov sa otvorí:\n\(u.absoluteString)"
        if let w = window { a.beginSheetModal(for: w, completionHandler: nil) } else { a.runModal() }
    }

    func resetHome() {
        UserDefaults.standard.removeObject(forKey: MainWindowController.homeKey)
        MainWindowController.startsInLibrary = true
    }

    private(set) var mode: Mode = .browse
    private var browseView: WKWebView!
    let player = PlayerViewController()
    let transcript = TranscriptViewController()
    let comments = CommentsViewController()
    let share = ShareViewController()
    private let videoSplit = NSSplitViewController()
    private let rightSplit = NSSplitViewController()
    private var transcriptItem: NSSplitViewItem!
    private var rightItem: NSSplitViewItem!
    private var commentsItem: NSSplitViewItem!
    private weak var shareDivider: NSView?

    private let modeControl = NSSegmentedControl(labels: ["Knižnica", "Video"], trackingMode: .selectOne,
                                                 target: nil, action: nil)
    private let addressField = NSTextField()
    private var urlObservation: NSKeyValueObservation?
    private var titleObservation: NSKeyValueObservation?
    private var popups: [PopupWindowController] = []
    /// ID videa, ktorého stránku chceme zámerne ukázať na vimeo.com (napr. komentáre na webe).
    private var allowedBrowserVideoID: String?
    private var didSetInitialSplit = false
    private var videoTitle: String?
    private var videoAuthor: String?

    private enum ToolbarID {
        static let back = NSToolbarItem.Identifier("back")
        static let forward = NSToolbarItem.Identifier("forward")
        static let mode = NSToolbarItem.Identifier("mode")
        static let address = NSToolbarItem.Identifier("address")
        static let home = NSToolbarItem.Identifier("home")
        static let browse = NSToolbarItem.Identifier("browse")
        static let reload = NSToolbarItem.Identifier("reload")
        static let login = NSToolbarItem.Identifier("login")
    }

    init() {
        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1400, height: 860),
                           styleMask: [.titled, .closable, .miniaturizable, .resizable],
                           backing: .buffered, defer: false)
        win.isReleasedWhenClosed = false
        win.minSize = NSSize(width: 480, height: 360)
        win.title = "Vimeo Viewer"
        win.toolbarStyle = .unified
        win.tabbingMode = .disallowed
        super.init(window: win)
        win.delegate = self
        buildContent()
        buildToolbar()
        win.center()
        win.setFrameAutosaveName("MainWindow")
        setMode(.browse, loadHome: false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    // MARK: Obsah

    private func buildContent() {
        let config = WebKitFactory.configuration()
        // Prihlasovanie cez passkey (WebAuthn) v aplikácii, ktorá nie je prehliadač, nikdy neodpovie
        // a stránka Vimea by čakala donekonečna – vypneme ho, aby sa ukázal bežný formulár.
        config.userContentController.addUserScript(WKUserScript(source: """
        (function(){
          if (!/(^|\\.)vimeo\\.com$/.test(location.hostname)) return;
          try { Object.defineProperty(window, 'PublicKeyCredential', { value: undefined, configurable: true }); } catch(e) {}
          try {
            Object.defineProperty(navigator, 'credentials', { configurable: true, value: {
              get: function(){ return Promise.resolve(null); },
              create: function(){ return Promise.reject(new DOMException('Not supported', 'NotSupportedError')); },
              store: function(){ return Promise.resolve(); },
              preventSilentAccess: function(){ return Promise.resolve(); }
            }});
          } catch(e) {}
        })();
        """, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        browseView = WKWebView(frame: .zero, configuration: config)
        browseView.navigationDelegate = self
        browseView.uiDelegate = self
        browseView.allowsBackForwardNavigationGestures = true
        browseView.allowsMagnification = true

        player.delegate = self
        VimeoAPI.shared.webBridge = WebSession.shared
        library.onOpenVideo = { [weak self] ref in self?.openVideo(ref) }
        library.onLogin = { AppDelegate.shared.showLoginWindow(nil) }
        transcript.onSeek = { [weak self] t in self?.player.seek(to: t) }
        aiTranscript.onSeek = { [weak self] t in self?.player.seek(to: t) }
        aiTranscript.onOpenSettings = { AppDelegate.shared.showPreferences(nil) }
        summary.onSeek = { [weak self] t in self?.player.seek(to: t) }
        summary.onOpenSettings = { AppDelegate.shared.showPreferences(nil) }
        summary.titleProvider = { [weak self] in self?.videoTitle }
        comments.onSeek = { [weak self] t in self?.player.seek(to: t) }
        comments.onOpenURL = { url in AppDelegate.shared.route(url) }
        comments.onOpenSettings = { [weak self] in self?.showLogin(nil) }
        comments.onOpenOnWeb = { [weak self] in self?.showCurrentVideoOnWeb() }
        share.currentTime = { [weak self] in self?.player.currentTime ?? 0 }
        share.onOpenInBrowser = { url in BrowserForwarder.shared.open([url]) }

        player.onTracks = { [weak self] list, err in self?.transcript.playerTracks(list, error: err) }
        player.onVTT = { [weak self] url, text, err in self?.transcript.playerVTT(url: url, text: text, error: err) }
        transcript.requestPlayerTrack = { [weak self] t in self?.player.loadTrack(url: t.url) }
        transcript.requestPlayerTrackList = { [weak self] in self?.player.listPlayerTracks() }
        transcript.requestCapture = { [weak self] t in
            self?.player.captureTrack(lang: t.captureLang ?? t.lang, kind: t.captureKind)
        }
        player.onPlayerTrackList = { [weak self] list, err in self?.transcript.playerAPITracks(list, error: err) }
        player.onCaptured = { [weak self] cues in self?.transcript.playerCaptured(cues) }
        player.onCaptureError = { [weak self] msg in self?.transcript.playerCaptureFailed(msg) }

        // Ľavý (hlavný) stĺpec: veľké video + kompaktná lišta zdieľania pod ním
        let videoColumn = NSViewController()
        let column = NSStackView()
        column.orientation = .vertical
        column.spacing = 0
        column.distribution = .fill
        column.alignment = .leading
        videoColumn.view = column
        videoColumn.addChild(player)
        videoColumn.addChild(share)
        let divider = UI.separator()
        timeline.onSeek = { [weak self] t in self?.player.seek(to: t) }
        comments.onMarkers = { [weak self] m in self?.timeline.markers = m }
        comments.currentTime = { [weak self] in self?.player.currentTime ?? 0 }
        comments.onPause = { [weak self] in self?.player.pause() }
        share.onAddComment = { [weak self] in self?.addTimedComment() }
        controls = PlayerControlsView(timeline: timeline)
        controls.onPlayPause = { [weak self] in self?.player.togglePlay() }
        controls.onSkip = { [weak self] d in self?.player.skip(d) }
        controls.onVolume = { [weak self] v in self?.player.setVolume(v) }
        controls.onRate = { [weak self] r in self?.player.setRate(r) }
        controls.onTrack = { [weak self] l, k in self?.player.setCaptions(lang: l, kind: k) }
        controls.onQuality = { [weak self] q in self?.player.setQuality(q) }
        controls.onPiP = { [weak self] in self?.enterPiP() }
        PiPTranscriptPanel.shared.onSeek = { [weak self] t in self?.player.seek(to: t) }
        controls.onFullscreen = { [weak self] in self?.player.enterFullscreen() }
        controls.onAddComment = { [weak self] in self?.addTimedComment() }
        player.onPlayState = { [weak self] p, v, r, m in
            self?.controls.update(paused: p, volume: v, rate: r, muted: m)
            self?.timeline.setPlaying(!p, rate: r)
        }
        player.onOptions = { [weak self] t, q in self?.controls.setOptions(tracks: t, qualities: q) }
        player.onFullscreenFailed = { [weak self] in self?.window?.toggleFullScreen(nil) }
        share.onReplace = { [weak self] in self?.replaceVideo() }
        share.onUploadSubtitles = { [weak self] in self?.transcript.uploadSubtitles() }
        for v in [player.view, controls!, divider, share.view] as [NSView] {
            column.addArrangedSubview(v)
            v.translatesAutoresizingMaskIntoConstraints = false
            v.leadingAnchor.constraint(equalTo: column.leadingAnchor).isActive = true
            v.trailingAnchor.constraint(equalTo: column.trailingAnchor).isActive = true
        }
        player.view.setContentHuggingPriority(NSLayoutConstraint.Priority(1), for: .vertical)
        player.view.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(1), for: .vertical)
        shareDivider = divider

        // Pravý bočný panel: Prepis nad Komentármi
        rightSplit.splitView.isVertical = false
        rightSplit.splitView.dividerStyle = .thin
        transcriptItem = NSSplitViewItem(viewController: transcriptHost)
        transcriptItem.minimumThickness = 90
        transcriptItem.canCollapse = true
        transcriptItem.holdingPriority = NSLayoutConstraint.Priority(250)
        commentsItem = NSSplitViewItem(viewController: comments)
        commentsItem.minimumThickness = 90
        commentsItem.canCollapse = true
        commentsItem.holdingPriority = NSLayoutConstraint.Priority(250)
        rightSplit.addSplitViewItem(transcriptItem)
        rightSplit.addSplitViewItem(commentsItem)
        rightSplit.splitView.autosaveName = "VimeoViewer.Sidebar3"

        // Hlavné rozdelenie: Video (dominantné) | bočný panel
        videoSplit.splitView.isVertical = true
        videoSplit.splitView.dividerStyle = .thin
        let videoItem = NSSplitViewItem(viewController: videoColumn)
        videoItem.minimumThickness = 260
        videoItem.holdingPriority = NSLayoutConstraint.Priority(240)
        rightItem = NSSplitViewItem(viewController: rightSplit)
        rightItem.minimumThickness = 200
        rightItem.maximumThickness = 640
        rightItem.canCollapse = true
        rightItem.holdingPriority = NSLayoutConstraint.Priority(260)
        videoSplit.addSplitViewItem(videoItem)
        videoSplit.addSplitViewItem(rightItem)
        videoSplit.splitView.autosaveName = "VimeoViewer.Main2"

        // Panely vpravo a videá sa oddelia medzerami a dostanú karty ako v Rundown Companion.
        videoSplit.splitView.dividerStyle = .paneSplitter
        rightSplit.splitView.dividerStyle = .paneSplitter
        transcriptHost.loadViewIfNeeded()
        comments.loadViewIfNeeded()
        UI.card(transcriptHost.view, radius: 14)
        UI.card(comments.view, radius: 14)

        let container = NSViewController()
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 1400, height: 860))
        container.view = root
        container.addChild(videoSplit)
        root.addSubview(browseView)
        root.addSubview(videoSplit.view)
        UI.pin(browseView, to: root)
        UI.pin(videoSplit.view, to: root)
        container.addChild(library)
        root.addSubview(library.view)
        UI.pin(library.view, to: root)
        setupBrowseFeedback(in: root)
        window?.contentViewController = container

        urlObservation = browseView.observe(\.url, options: [.new]) { [weak self] wv, _ in
            guard let self = self, let url = wv.url else { return }
            self.browseURLChanged(url)
        }
        titleObservation = browseView.observe(\.title, options: [.new]) { [weak self] _, _ in
            self?.updateWindowTitle()
        }
    }

    private func setInitialSplitIfNeeded() {
        guard !didSetInitialSplit else { return }
        didSetInitialSplit = true
        let defaults = UserDefaults.standard
        if defaults.object(forKey: "NSSplitView Subview Frames VimeoViewer.Main2") == nil {
            let w = videoSplit.splitView.bounds.width
            // Video zaberie približne 72 % šírky okna.
            videoSplit.splitView.setPosition(max(520, (w * 0.72).rounded()), ofDividerAt: 0)
        }
        if defaults.object(forKey: "NSSplitView Subview Frames VimeoViewer.Sidebar2") == nil {
            let h = rightSplit.splitView.bounds.height
            rightSplit.splitView.setPosition((h * 0.55).rounded(), ofDividerAt: 0)
        }
    }

    // MARK: Panel nástrojov

    private func buildToolbar() {
        let tb = NSToolbar(identifier: "VimeoViewer.Toolbar")
        tb.delegate = self
        tb.displayMode = .iconOnly
        tb.allowsUserCustomization = false
        window?.toolbar = tb

        modeControl.target = self
        modeControl.action = #selector(modeChanged)
        modeControl.selectedSegment = 0

        addressField.placeholderString = "Odkaz na Vimeo, číslo videa alebo hľadaný výraz"
        addressField.bezelStyle = .roundedBezel
        addressField.lineBreakMode = .byTruncatingTail
        addressField.usesSingleLineMode = true
        addressField.target = self
        addressField.action = #selector(addressEntered)
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        return [ToolbarID.back, ToolbarID.forward, ToolbarID.mode, .flexibleSpace,
                ToolbarID.address, .flexibleSpace, ToolbarID.reload, ToolbarID.home, ToolbarID.browse, ToolbarID.login]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        return toolbarDefaultItemIdentifiers(toolbar)
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        let item = NSToolbarItem(itemIdentifier: id)
        switch id {
        case ToolbarID.back:
            configure(item, symbol: "chevron.left", label: "Späť", action: #selector(goBack(_:)))
            item.isNavigational = true
        case ToolbarID.forward:
            configure(item, symbol: "chevron.right", label: "Dopredu", action: #selector(goForward(_:)))
            item.isNavigational = true
        case ToolbarID.browse:
            configure(item, symbol: "globe", label: "Prehliadať vimeo.com", action: #selector(showBrowse(_:)))
        case ToolbarID.home:
            configure(item, symbol: "house", label: "Domov", action: #selector(goHome(_:)))
        case ToolbarID.reload:
            configure(item, symbol: "arrow.clockwise", label: "Obnoviť", action: #selector(reloadPage(_:)))
        case ToolbarID.login:
            configure(item, symbol: "person.crop.circle", label: "Prihlásiť sa do Vimea", action: #selector(showLogin(_:)))
        case ToolbarID.mode:
            item.label = "Režim"
            item.view = modeControl
        case ToolbarID.address:
            item.label = "Adresa"
            item.view = addressField
            item.minSize = NSSize(width: 100, height: 24)
            item.maxSize = NSSize(width: 720, height: 24)
        default:
            return nil
        }
        return item
    }

    private func configure(_ item: NSToolbarItem, symbol: String, label: String, action: Selector) {
        item.label = label
        item.toolTip = label
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        item.target = self
        item.action = action
        item.isBordered = true
    }

    // MARK: Režimy

    @objc private func modeChanged() {
        let i = modeControl.selectedSegment
        setMode(i >= 0 && i < MainWindowController.segmentModes.count ? MainWindowController.segmentModes[i] : .library)
    }

    /// Ak okno presahuje obrazovku, zmenší ho a posunie späť na obrazovku.
    func fitToScreen() {
        guard let w = window, let vf = w.screen?.visibleFrame ?? NSScreen.main?.visibleFrame else { return }
        var f = w.frame
        f.size.width = min(f.width, vf.width)
        f.size.height = min(f.height, vf.height)
        f.origin.x = min(max(f.origin.x, vf.minX), vf.maxX - f.width)
        f.origin.y = min(max(f.origin.y, vf.minY), vf.maxY - f.height)
        if f != w.frame { w.setFrame(f, display: true, animate: true) }
    }

    func windowDidResize(_ notification: Notification) {
        guard let w = window, let vf = w.screen?.visibleFrame, !w.styleMask.contains(.fullScreen) else { return }
        if w.frame.width > vf.width + 1 || w.frame.height > vf.height + 1 { DispatchQueue.main.async { [weak self] in self?.fitToScreen() } }
    }

    func setMode(_ m: Mode, loadHome: Bool = true) {
        mode = m
        browseView.isHidden = (m != .browse) || hasLoadError
        errorBox?.isHidden = (m != .browse) || !hasLoadError
        progressBar.isHidden = (m != .browse) || !browseView.isLoading
        videoSplit.view.isHidden = (m != .video)
        library.view.isHidden = (m != .library)
        modeControl.selectedSegment = MainWindowController.segmentModes.firstIndex(of: m) ?? -1
        if m != .video { lastNonVideoMode = m }
        if m == .library {
            player.pause()
            addressField.stringValue = ""
            library.showIfNeeded()
        } else if m == .browse {
            player.pause()
            addressField.stringValue = browseView.url?.absoluteString ?? ""
            if loadHome && browseView.url == nil { browseView.load(URLRequest(url: MainWindowController.homeURL)) }
        } else {
            addressField.stringValue = player.currentRef?.pageURL.absoluteString ?? ""
            comments.reloadIfNeedsLogin()
            DispatchQueue.main.async { [weak self] in self?.setInitialSplitIfNeeded() }
        }
        updateWindowTitle()
        DispatchQueue.main.async { [weak self] in self?.fitToScreen() }
    }

    private func updateWindowTitle() {
        guard let w = window else { return }
        if mode == .library {
            w.title = "Knižnica"
            w.subtitle = ""
        } else if mode == .browse {
            let t = browseView.title ?? ""
            w.title = t.isEmpty ? "Vimeo" : t
            w.subtitle = ""
        } else {
            w.title = videoTitle ?? (player.currentRef == nil ? "Video" : "Načítavam…")
            w.subtitle = videoAuthor ?? ""
        }
    }

    // MARK: Otváranie obsahu

    func openVideo(_ ref: VimeoVideoRef) {
        if player.currentRef != nil, ref.isSameVideo(player.currentRef) {
            setMode(.video)
            if let t = ref.startTime { player.seek(to: t) }
            return
        }
        videoTitle = nil
        videoAuthor = nil
        player.load(ref)
        transcript.load(ref)
        aiTranscript.load(ref)
        summary.load(ref)
        comments.load(ref)
        share.load(ref, info: nil)
        setMode(.video)
        VimeoAPI.shared.videoInfoNative(ref) { [weak self] r in
            guard let self = self, ref.isSameVideo(self.player.currentRef) else { return }
            switch r {
            case .success(let info):
                self.videoTitle = info.title
                self.videoAuthor = info.author
                self.player.setInfo(info)
                self.share.setInfo(info)
            case .failure:
                self.videoTitle = "vimeo.com/\(ref.id)"
                self.player.setInfo(VideoInfo(title: "vimeo.com/\(ref.id)", author: "", authorURL: nil,
                                              description: "", duration: 0, thumbnailURL: nil))
            }
            self.updateWindowTitle()
        }
    }

    func openBrowse(_ url: URL, allowVideoPage videoID: String? = nil) {
        allowedBrowserVideoID = videoID
        hideLoadError()
        browseView.load(URLRequest(url: url))
        setMode(.browse, loadHome: false)
    }

    // MARK: Načítavanie a chyby v režime Prehliadať

    private let progressBar = NSProgressIndicator()
    private var progressObservation: NSKeyValueObservation?
    private var errorBox: NSStackView?
    private let errorText = UI.wrappingLabel("", size: 13, color: .secondaryLabelColor)
    private var failedURL: URL?
    private var hasLoadError = false

    private func setupBrowseFeedback(in root: NSView) {
        progressBar.style = .bar
        progressBar.isIndeterminate = false
        progressBar.minValue = 0
        progressBar.maxValue = 1
        progressBar.controlSize = .small
        progressBar.isHidden = true
        progressBar.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(progressBar)
        NSLayoutConstraint.activate([
            progressBar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            progressBar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            progressBar.topAnchor.constraint(equalTo: root.topAnchor),
            progressBar.heightAnchor.constraint(equalToConstant: 3),
        ])
        progressObservation = browseView.observe(\.estimatedProgress, options: [.new]) { [weak self] wv, _ in
            guard let self = self else { return }
            self.progressBar.doubleValue = wv.estimatedProgress
            self.progressBar.isHidden = !wv.isLoading || self.mode != .browse
        }

        let title = UI.label("Stránku sa nepodarilo načítať", size: 17, weight: .semibold)
        errorText.alignment = .center
        let retry = UI.button("Skúsiť znova", symbol: "arrow.clockwise", target: self, action: #selector(retryLoad))
        let safari = UI.button("Otvoriť v prehliadači", symbol: "safari", target: self, action: #selector(openFailedInBrowser))
        retry.keyEquivalent = "\r"
        let buttons = NSStackView(views: [retry, safari])
        buttons.orientation = .horizontal
        let box = NSStackView(views: [title, errorText, buttons])
        box.orientation = .vertical
        box.alignment = .centerX
        box.spacing = 12
        box.translatesAutoresizingMaskIntoConstraints = false
        box.isHidden = true
        root.addSubview(box)
        NSLayoutConstraint.activate([
            box.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            box.centerYAnchor.constraint(equalTo: root.centerYAnchor),
            box.widthAnchor.constraint(lessThanOrEqualToConstant: 520),
            errorText.widthAnchor.constraint(lessThanOrEqualToConstant: 520),
        ])
        errorBox = box
    }

    private func showLoadError(_ error: Error, url: URL?) {
        let ns = error as NSError
        // Zrušené načítanie (napr. nová stránka) alebo prerušenie kvôli presmerovaniu do prehrávača nie je chyba.
        if ns.domain == NSURLErrorDomain && ns.code == NSURLErrorCancelled { return }
        if ns.domain == "WebKitErrorDomain" && (ns.code == 102 || ns.code == 204) { return }
        failedURL = url ?? failedURL
        errorText.stringValue = "\(ns.localizedDescription)\n\n\(failedURL?.absoluteString ?? "")\n(\(ns.domain) \(ns.code))"
        hasLoadError = true
        errorBox?.isHidden = mode != .browse
        browseView.isHidden = true
        progressBar.isHidden = true
    }

    private func hideLoadError() {
        hasLoadError = false
        errorBox?.isHidden = true
        browseView.isHidden = mode != .browse
    }

    @objc private func retryLoad() {
        let u = failedURL ?? MainWindowController.homeURL
        openBrowse(u)
    }

    @objc private func openFailedInBrowser() {
        BrowserForwarder.shared.open([failedURL ?? MainWindowController.homeURL])
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        guard webView === browseView else { return }
        let url = (error as NSError).userInfo[NSURLErrorFailingURLErrorKey] as? URL
        showLoadError(error, url: url)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        guard webView === browseView else { return }
        showLoadError(error, url: webView.url)
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        guard webView === browseView else { return }
        hideLoadError()
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        // Ak WebKit spadne, stránku jednoducho načítame znova.
        webView.reload()
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse,
                 decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        if navigationResponse.isForMainFrame && !navigationResponse.canShowMIMEType {
            decisionHandler(.cancel)
            if let u = navigationResponse.response.url { BrowserForwarder.shared.open([u]) }
            return
        }
        decisionHandler(.allow)
    }

    private func showCurrentVideoOnWeb() {
        guard let ref = player.currentRef else { return }
        openBrowse(ref.pageURL, allowVideoPage: ref.id)
    }

    /// Aktuálne zobrazená adresa (video s časom alebo stránka v prehliadaní).
    var currentURL: URL? {
        if mode == .video, let r = player.currentRef { return r.pageURL(at: player.currentTime) }
        return browseView.url
    }

    // MARK: Akcie (toolbar + menu)

    @objc func goBack(_ sender: Any?) {
        if mode == .video { setMode(lastNonVideoMode); return }
        if mode == .library { _ = library.goUp(); return }
        if browseView.canGoBack { browseView.goBack() }
    }

    @objc func goForward(_ sender: Any?) {
        if mode == .browse, browseView.canGoForward { browseView.goForward() }
        else if mode == .browse, player.currentRef != nil { setMode(.video) }
    }

    static let loginURL = URL(string: "https://vimeo.com/log_in")!

    @objc func showLogin(_ sender: Any?) { AppDelegate.shared.showLoginWindow(nil) }

    func openWebLogin() { openBrowse(MainWindowController.loginURL) }

    /// Po prihlásení/odhlásení obnov obsah, ktorý závisí od účtu.
    func accountChanged() {
        WebSession.shared.resetSession()
        if browseView.url != nil { browseView.reload() }
        if player.currentRef != nil { comments.reload() }
        library.reloadAll()
    }

    @objc func showBrowse(_ sender: Any?) { setMode(.browse) }

    @objc func goHome(_ sender: Any?) {
        if MainWindowController.startsInLibrary { setMode(.library) } else { openBrowse(MainWindowController.homeURL) }
    }

    /// Úvodná obrazovka po spustení: Knižnica (predvolené) alebo nastavená stránka.
    static var startsInLibrary: Bool {
        get { UserDefaults.standard.object(forKey: "startInLibrary") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "startInLibrary") }
    }

    func showStart() {
        if MainWindowController.startsInLibrary { setMode(.library) } else { openBrowse(MainWindowController.homeURL) }
    }

    @objc func reloadPage(_ sender: Any?) {
        if mode == .library { library.reloadAll(); return }
        if mode == .browse {
            if hasLoadError, let f = failedURL { openBrowse(f) } else { browseView.reload() }
        }
        else if let r = player.currentRef {
            var ref = r
            ref.startTime = player.currentTime
            player.load(ref)
            transcript.load(r)
            aiTranscript.load(r)
            summary.load(r)
            comments.load(r)
        }
    }

    func focusAddress() {
        window?.makeFirstResponder(addressField)
        addressField.currentEditor()?.selectAll(nil)
    }

    func focusTranscriptSearch() {
        if mode != .video { setMode(.video) }
        if rightItem.isCollapsed { rightItem.animator().isCollapsed = false }
        if transcriptItem.isCollapsed { transcriptItem.animator().isCollapsed = false }
        if transcriptHost.tab != .auto && transcriptHost.tab != .ai { transcriptHost.select(.auto) }
        (transcriptHost.tab == .ai ? aiTranscript : transcript).focusSearch()
    }

    @objc private func addressEntered() {
        let s = addressField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return }
        if VimeoLinks.isNumeric(s) {
            openVideo(VimeoVideoRef(id: s, hash: nil, startTime: nil))
            return
        }
        if let u = URL(string: s), let scheme = u.scheme?.lowercased(), ["http", "https", "vimeoviewer"].contains(scheme) {
            AppDelegate.shared.route(u)
            return
        }
        if !s.contains(" "), s.contains("."), let u = URL(string: "https://" + s), u.host != nil {
            AppDelegate.shared.route(u)
            return
        }
        // Text → hľadanie vo vašej knižnici (vlastnej aj tímovej).
        setMode(.library)
        library.search(text: s)
    }

    // MARK: Panely

    enum Panel { case transcript, ai, summary, comments, share }

    private func tab(for p: Panel) -> TranscriptHostViewController.Tab? {
        switch p {
        case .transcript: return .auto
        case .ai: return .ai
        case .summary: return .summary
        default: return nil
        }
    }

    func togglePanel(_ p: Panel) {
        if mode != .video { setMode(.video) }
        switch p {
        case .share:
            let hide = !share.view.isHidden
            share.view.isHidden = hide
            shareDivider?.isHidden = hide
        case .transcript, .ai, .summary, .comments:
            let all: [NSSplitViewItem] = [transcriptItem, commentsItem]
            let item = p == .comments ? commentsItem! : transcriptItem!
            if let t = tab(for: p), transcriptHost.tab != t {
                // Iná karta panelu Prepis – len ju prepni a zobraz panel.
                transcriptHost.select(t)
                if rightItem.isCollapsed { rightItem.animator().isCollapsed = false }
                if item.isCollapsed { item.animator().isCollapsed = false }
                return
            }
            if rightItem.isCollapsed {
                // Bočný panel je skrytý – zobraz ho len s vybraným panelom.
                for i in all { i.isCollapsed = i !== item }
                rightItem.animator().isCollapsed = false
            } else if item.isCollapsed {
                item.animator().isCollapsed = false
            } else if all.filter({ !$0.isCollapsed }).count <= 1 {
                rightItem.animator().isCollapsed = true
            } else {
                item.animator().isCollapsed = true
            }
        }
    }

    /// Nahradí súbor aktuálneho videa novou verziou (Replace video).
    func replaceVideo() {
        guard let ref = player.currentRef, let w = window else { NSSound.beep(); return }
        let title = videoTitle ?? "Video \(ref.id)"
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.allowedFileTypes = ["public.movie", "mp4", "mov", "m4v", "avi", "mkv", "mxf", "webm"]
        panel.message = "Vyberte nový súbor pre video „\(title)“"
        panel.prompt = "Pokračovať"
        panel.beginSheetModal(for: w) { [weak self] resp in
            guard resp == .OK, let file = panel.url, let self = self else { return }
            DispatchQueue.main.async {
                let a = NSAlert()
                a.messageText = "Nahradiť video „\(title)“?"
                a.informativeText = "Nový súbor: \(file.lastPathComponent)\n\nNahrá sa ako nová verzia toho istého videa – odkaz, review link aj komentáre zostanú. Pôvodná verzia zostane v histórii verzií na Vimeu."
                a.addButton(withTitle: "Nahradiť")
                a.addButton(withTitle: "Zrušiť")
                a.beginSheetModal(for: w) { r in
                    guard r == .alertFirstButtonReturn else { return }
                    TransferManager.shared.replace(ref: ref, file: file, title: title) { }
                }
            }
        }
    }

    /// Komentár k presnému času: zobrazí panel Komentáre, zastaví video a pripraví pole na písanie.
    func addTimedComment() {
        if mode != .video { setMode(.video) }
        if rightItem.isCollapsed { rightItem.animator().isCollapsed = false }
        if commentsItem.isCollapsed { commentsItem.animator().isCollapsed = false }
        comments.beginComment()
    }

    func isPanelVisible(_ p: Panel) -> Bool {
        switch p {
        case .transcript, .ai, .summary:
            return !rightItem.isCollapsed && !transcriptItem.isCollapsed && transcriptHost.tab == tab(for: p)
        case .comments: return !rightItem.isCollapsed && !commentsItem.isCollapsed
        case .share: return !share.view.isHidden
        }
    }

    /// Obraz v obraze: video ide do natívneho PiP okna a (podľa Nastavení) vedľa neho ostane prepis.
    func enterPiP() {
        player.pictureInPicture()
        guard PiPTranscriptPanel.enabled else { return }
        PiPTranscriptPanel.shared.present(cues: transcriptHost.activeCues)
    }

    // MARK: PlayerDelegate

    func player(_ player: PlayerViewController, didUpdateTime time: Double, duration: Double) {
        timeline.duration = duration
        timeline.sync(time: time)
        controls.update(time: time, duration: duration)
        transcript.update(time: time)
        aiTranscript.update(time: time)
        if PiPTranscriptPanel.shared.isVisible {
            PiPTranscriptPanel.shared.setCues(transcriptHost.activeCues)
            PiPTranscriptPanel.shared.update(time: time)
        }
        comments.update(time: time)
        share.update(time: time)
    }

    func player(_ player: PlayerViewController, requestsOpen url: URL) {
        AppDelegate.shared.route(url)
    }

    // MARK: Prehliadanie vimeo.com

    private func browseURLChanged(_ url: URL) {
        if mode == .browse { addressField.stringValue = url.absoluteString }
        // Vimeo je single-page aplikácia – prechod na video často nevyvolá navigáciu, iba zmenu URL.
        if let ref = VimeoLinks.videoRef(from: url), ref.id != allowedBrowserVideoID {
            browseView.evaluateJavaScript("document.querySelectorAll('video').forEach(function(v){v.pause()})",
                                          completionHandler: nil)
            if browseView.canGoBack { browseView.goBack() }
            openVideo(ref)
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = navigationAction.request.url, let scheme = url.scheme?.lowercased() else {
            decisionHandler(.allow); return
        }
        if ["mailto", "tel", "sms", "facetime"].contains(scheme) {
            decisionHandler(.cancel)
            NSWorkspace.shared.open(url)
            return
        }
        guard scheme == "http" || scheme == "https" else { decisionHandler(.allow); return }

        let isMain = navigationAction.targetFrame?.isMainFrame ?? true
        if isMain {
            if let ref = VimeoLinks.videoRef(from: url) {
                if ref.id != allowedBrowserVideoID {
                    decisionHandler(.cancel)
                    openVideo(ref)
                    return
                }
            } else if VimeoLinks.isVimeoSiteHost(url.host) {
                allowedBrowserVideoID = nil
            }
            if navigationAction.navigationType == .linkActivated && !VimeoLinks.isInAppHost(url.host) {
                decisionHandler(.cancel)
                BrowserForwarder.shared.open([url])
                return
            }
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = navigationAction.request.url, url.scheme?.hasPrefix("http") == true {
            if let ref = VimeoLinks.videoRef(from: url) { openVideo(ref); return nil }
            if VimeoLinks.isVimeoSiteHost(url.host) { browseView.load(URLRequest(url: url)); return nil }
            if !VimeoLinks.isAuthHost(url.host) { BrowserForwarder.shared.open([url]); return nil }
        }
        // Prihlasovacie okná (Google, Apple…) alebo about:blank
        let popup = PopupWindowController(configuration: configuration, features: windowFeatures)
        popup.onClose = { [weak self] p in self?.popups.removeAll { $0 === p } }
        popups.append(popup)
        popup.showWindow(nil)
        return popup.webView
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) {
        let a = NSAlert()
        a.messageText = message
        a.runModal()
        completionHandler()
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
        let a = NSAlert()
        a.messageText = message
        a.addButton(withTitle: "OK")
        a.addButton(withTitle: "Zrušiť")
        completionHandler(a.runModal() == .alertFirstButtonReturn)
    }

    // MARK: NSWindowDelegate

    func windowWillClose(_ notification: Notification) {
        player.pause()
    }
}
