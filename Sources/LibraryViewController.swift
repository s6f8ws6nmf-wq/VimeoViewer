import AppKit

/// Uzol stromu v bočnom paneli: knižnica (vlastná / tímová) alebo priečinok.
final class FolderNode {
    let title: String
    let owner: String          // "/me" alebo "/users/123"
    let folderURI: String?     // nil = koreň knižnice
    weak var parent: FolderNode?
    var children: [FolderNode]?    // nil = ešte nenačítané
    var loading = false

    init(title: String, owner: String, folderURI: String?, parent: FolderNode?) {
        self.title = title
        self.owner = owner
        self.folderURI = folderURI
        self.parent = parent
    }

    var path: [FolderNode] {
        var p: [FolderNode] = [self]
        var n = parent
        while let x = n { p.insert(x, at: 0); n = x.parent }
        return p
    }
}

/// Hlavička skupiny v bočnom paneli.
final class SidebarHeader {
    let title: String
    init(_ t: String) { title = t }
}

/// Obľúbený priečinok – uložená celá cesta, aby sa dal otvoriť hneď po spustení.
struct FavoriteFolder: Codable, Equatable {
    let owner: String
    let path: [[String: String]]   // [{title, uri}], prvá položka = knižnica (uri "")
    var title: String { path.last?["title"] ?? "Priečinok" }
    var uri: String { path.last?["uri"] ?? "" }
}

/// Natívna knižnica: strom priečinkov v bočnom paneli + mriežka priečinkov a videí (ako na Vimeu).
final class LibraryViewController: NSViewController, NSOutlineViewDataSource, NSOutlineViewDelegate,
                                   NSCollectionViewDataSource, NSCollectionViewDelegate, NSMenuDelegate {
    var onOpenVideo: ((VimeoVideoRef) -> Void)?
    var onLogin: (() -> Void)?

    struct Level {
        let title: String
        let folderURI: String?
        var node: FolderNode?
    }

    enum Row {
        case folder(uri: String, name: String, date: Date?)
        case video(Item)
    }

    struct Item {
        let ref: VimeoVideoRef
        let title: String
        let duration: Double
        let date: Date?
        let thumb: URL?
        let privacy: String
    }

    private var roots: [FolderNode] = []
    private let favHeader = SidebarHeader("OBĽÚBENÉ")
    private let libHeader = SidebarHeader("KNIŽNICE")
    private var favorites: [FavoriteFolder] = []
    private let favoritesKey = "favoriteFolders"
    private var starButton: NSButton!

    /// Položky najvyššej úrovne bočného panela.
    private var topItems: [Any] {
        var items: [Any] = []
        if !favorites.isEmpty {
            items.append(favHeader)
            items.append(contentsOf: favorites.map { box(for: $0) })
            items.append(libHeader)
        }
        items.append(contentsOf: roots)
        return items
    }
    private var favBoxes: [String: FavoriteBox] = [:]

    private func box(for f: FavoriteFolder) -> FavoriteBox {
        let key = f.owner + "|" + f.uri
        if let b = favBoxes[key], b.fav == f { return b }
        let b = FavoriteBox(f)
        favBoxes[key] = b
        return b
    }

    private func loadFavorites() {
        if let d = UserDefaults.standard.data(forKey: favoritesKey),
           let f = try? JSONDecoder().decode([FavoriteFolder].self, from: d) { favorites = f }
    }

    private func saveFavorites() {
        if let d = try? JSONEncoder().encode(favorites) { UserDefaults.standard.set(d, forKey: favoritesKey) }
        outline.reloadData()
        syncOutlineSelection()
        updateStar()
    }

    private func isFavorite(owner: String, uri: String) -> Bool {
        favorites.contains { $0.owner == owner && $0.uri == uri }
    }

    /// Pridá/odoberie priečinok z obľúbených (cesta = aktuálna cesta + priečinok).
    private func toggleFavorite(owner: String, path: [[String: String]]) {
        guard let uri = path.last?["uri"], !uri.isEmpty else { return }
        if let i = favorites.firstIndex(where: { $0.owner == owner && $0.uri == uri }) {
            favorites.remove(at: i)
        } else {
            favorites.append(FavoriteFolder(owner: owner, path: path))
        }
        saveFavorites()
    }

    private var currentPath: [[String: String]] {
        stack.map { ["title": $0.title, "uri": $0.folderURI ?? ""] }
    }

    @objc private func toggleCurrentFavorite() {
        guard stack.count > 1, searchQuery == nil else { NSSound.beep(); return }
        toggleFavorite(owner: currentOwner, path: currentPath)
    }

    private func updateStar() {
        guard let b = starButton else { return }
        let canStar = stack.count > 1 && searchQuery == nil
        b.isHidden = !canStar
        let fav = canStar && isFavorite(owner: currentOwner, uri: stack.last?.folderURI ?? "")
        b.image = NSImage(systemSymbolName: fav ? "star.fill" : "star", accessibilityDescription: "Obľúbené")
        b.contentTintColor = fav ? .systemYellow : .secondaryLabelColor
        b.toolTip = fav ? "Odobrať z obľúbených" : "Pridať priečinok medzi obľúbené"
    }

    private func openFavorite(_ f: FavoriteFolder) {
        UserDefaults.standard.set(f.owner, forKey: lastOwnerKey)
        let rootNode = roots.first(where: { $0.owner == f.owner })
        stack = f.path.enumerated().map { (i, p) in
            Level(title: p["title"] ?? "", folderURI: (p["uri"] ?? "").isEmpty ? nil : p["uri"], node: i == 0 ? rootNode : nil)
        }
        searchQuery = nil
        searchField.stringValue = ""
        loadLevel()
    }

    /// Obal pre NSOutlineView (potrebuje stabilné objekty).
    final class FavoriteBox {
        let fav: FavoriteFolder
        init(_ f: FavoriteFolder) { fav = f }
    }
    private var stack: [Level] = []
    private var rows: [Row] = []
    private var nextPage: String?
    private var nextIsItems = true
    private var loading = false
    private var requestID = UUID()
    private var thumbCache: [URL: NSImage] = [:]
    private var loadedOnce = false
    private var searchQuery: String?
    private var programmaticSelection = false
    private let lastOwnerKey = "libraryOwner"
    private let lastFolderKey = "libraryFolderPath"

    private let outline = NSOutlineView()
    private var collection: NSCollectionView!
    private let searchField = NSSearchField()
    private let statusLabel = UI.wrappingLabel("", size: 13, color: .secondaryLabelColor)
    private var loginButton: NSButton!
    private let pathBar = NSStackView()
    private static let gridID = NSUserInterfaceItemIdentifier("GridItem")
    static let dragType = NSPasteboard.PasteboardType("sk.local.vimeoviewer.row")
    private var pendingOpen: Int?
    private var mouseUpMonitor: Any?

    private static let videoFields = "uri,name,duration,created_time,modified_time,link,pictures.sizes,privacy.view"
    private static let itemFields = "type,folder.uri,folder.name,folder.modified_time,video.uri,video.name,video.duration,video.created_time,video.modified_time,video.link,video.pictures.sizes,video.privacy.view"
    private static let folderOnlyFields = "type,folder.uri,folder.name"

    override func loadView() {
        let root = NSView()

        // Bočný panel – strom priečinkov
        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("tree"))
        outline.addTableColumn(col)
        outline.outlineTableColumn = col
        outline.headerView = nil
        outline.style = .sourceList
        outline.rowHeight = 24
        outline.indentationPerLevel = 14
        outline.dataSource = self
        outline.delegate = self
        let treeMenu = NSMenu()
        treeMenu.delegate = self
        outline.menu = treeMenu
        let treeScroll = NSScrollView()
        treeScroll.documentView = outline
        treeScroll.hasVerticalScroller = true
        treeScroll.drawsBackground = false

        // Mriežka
        let layout = NSCollectionViewFlowLayout()
        layout.itemSize = NSSize(width: 230, height: 190)
        layout.minimumInteritemSpacing = 18
        layout.minimumLineSpacing = 22
        layout.sectionInset = NSEdgeInsets(top: 18, left: 18, bottom: 18, right: 18)
        collection = NSCollectionView()
        collection.collectionViewLayout = layout
        collection.dataSource = self
        collection.delegate = self
        collection.isSelectable = true
        collection.backgroundColors = [.controlBackgroundColor]
        collection.register(GridItem.self, forItemWithIdentifier: LibraryViewController.gridID)
        collection.registerForDraggedTypes([LibraryViewController.dragType])
        collection.setDraggingSourceOperationMask(.move, forLocal: true)
        outline.registerForDraggedTypes([LibraryViewController.dragType])
        let gridScroll = NSScrollView()
        gridScroll.documentView = collection
        gridScroll.hasVerticalScroller = true
        gridScroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled),
                                               name: NSView.boundsDidChangeNotification, object: gridScroll.contentView)

        searchField.placeholderString = "Hľadať videá"
        searchField.target = self
        searchField.action = #selector(searchChanged)
        searchField.sendsWholeSearchString = false
        searchField.sendsSearchStringImmediately = false
        searchField.widthAnchor.constraint(greaterThanOrEqualToConstant: 120).isActive = true
        let sw = searchField.widthAnchor.constraint(equalToConstant: 240)
        sw.priority = .defaultHigh
        sw.isActive = true
        searchField.widthAnchor.constraint(lessThanOrEqualToConstant: 300).isActive = true
        searchField.placeholderString = "Hľadať videá a priečinky"
        let refresh = UI.iconButton(symbol: "arrow.clockwise", tooltip: "Obnoviť", target: self, action: #selector(refreshCurrent))
        let uploadButton = UI.button("Nahrať video…", symbol: "arrow.up.circle", target: self, action: #selector(uploadVideo))
        uploadButton.bezelColor = UI.brand
        uploadButton.bezelColor = UI.brand
        let newFolderButton = UI.button("Nový priečinok", symbol: "folder.badge.plus", target: self, action: #selector(newFolder))
        loginButton = UI.button("Prihlásiť sa", symbol: "person.crop.circle", target: self, action: #selector(login))
        loginButton.isHidden = true

        pathBar.orientation = .horizontal
        pathBar.spacing = 2
        pathBar.setContentHuggingPriority(.defaultLow, for: .horizontal)
        starButton = UI.iconButton(symbol: "star", tooltip: "Pridať priečinok medzi obľúbené", target: self, action: #selector(toggleCurrentFavorite))
        starButton.isHidden = true
        let top = NSStackView(views: [pathBar, starButton, NSView(), loginButton, newFolderButton, uploadButton, searchField, refresh])
        top.setVisibilityPriority(NSStackView.VisibilityPriority(rawValue: 500), for: newFolderButton)
        top.setClippingResistancePriority(NSLayoutConstraint.Priority(240), for: .horizontal)
        top.setVisibilityPriority(NSStackView.VisibilityPriority(rawValue: 400), for: searchField)
        top.setVisibilityPriority(NSStackView.VisibilityPriority(rawValue: 600), for: refresh)
        top.setVisibilityPriority(NSStackView.VisibilityPriority(rawValue: 700), for: uploadButton)
        top.orientation = .horizontal
        top.spacing = 10
        top.edgeInsets = NSEdgeInsets(top: 10, left: 14, bottom: 10, right: 14)

        statusLabel.alignment = .center
        statusLabel.isHidden = true
        let right = NSView()
        right.addSubview(gridScroll)
        right.addSubview(statusLabel)
        UI.pin(gridScroll, to: right)
        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            statusLabel.centerXAnchor.constraint(equalTo: right.centerXAnchor),
            statusLabel.topAnchor.constraint(equalTo: right.topAnchor, constant: 60),
            statusLabel.widthAnchor.constraint(lessThanOrEqualTo: right.widthAnchor, multiplier: 0.8),
        ])

        let split = NSSplitView()
        split.isVertical = true
        split.dividerStyle = .thin
        split.addArrangedSubview(treeScroll)
        split.addArrangedSubview(right)
        split.setHoldingPriority(NSLayoutConstraint.Priority(260), forSubviewAt: 0)
        treeScroll.widthAnchor.constraint(greaterThanOrEqualToConstant: 120).isActive = true
        treeScroll.widthAnchor.constraint(lessThanOrEqualToConstant: 420).isActive = true

        let outer = NSStackView()
        outer.orientation = .vertical
        outer.spacing = 0
        outer.alignment = .leading
        outer.distribution = .fill
        root.addSubview(outer)
        UI.pin(outer, to: root)
        for v in [top, UI.separator(), split] as [NSView] {
            outer.addArrangedSubview(v)
            v.translatesAutoresizingMaskIntoConstraints = false
            v.leadingAnchor.constraint(equalTo: outer.leadingAnchor).isActive = true
            v.trailingAnchor.constraint(equalTo: outer.trailingAnchor).isActive = true
        }
        split.setContentHuggingPriority(NSLayoutConstraint.Priority(1), for: .vertical)
        view = root
        DispatchQueue.main.async { split.setPosition(260, ofDividerAt: 0) }
    }

    deinit { NotificationCenter.default.removeObserver(self) }

    func showIfNeeded() {
        _ = view
        if !loadedOnce {
            loadFavorites()
            reloadAll()
        }
    }

    // MARK: Knižnice

    @objc func reloadAll() {
        loadedOnce = true
        roots = []
        outline.reloadData()
        rows = []
        collection.reloadData()
        showStatus("Načítavam knižnicu…")

        VimeoAPI.shared.apiRequest("/me?fields=name,uri") { [weak self] r in
            guard let self = self else { return }
            switch r {
            case .success(let j):
                self.loginButton.isHidden = true
                let me = FolderNode(title: j["name"] as? String ?? "Moja knižnica", owner: "/me", folderURI: nil, parent: nil)
                self.roots = [me]
                self.outline.reloadData()
                self.loadTeams(myURI: j["uri"] as? String ?? "/me")
            case .failure(let e):
                Diagnostics.shared.log("Knižnica", "/me → \(e.localizedDescription)")
                self.loginButton.isHidden = false
                self.showStatus("Na zobrazenie knižnice sa prihláste do Vimea.")
            }
        }
    }

    private func loadTeams(myURI: String) {
        VimeoAPI.shared.apiRequest("/me/teams?per_page=50") { [weak self] r in
            guard let self = self else { return }
            if case .success(let j) = r {
                var seen = Set<String>([myURI])
                for t in j["data"] as? [[String: Any]] ?? [] {
                    let owner = (t["owner"] as? [String: Any]) ?? (t["user"] as? [String: Any]) ?? t
                    guard let uri = owner["uri"] as? String, uri.hasPrefix("/users/"), !seen.contains(uri) else { continue }
                    seen.insert(uri)
                    let name = (owner["name"] as? String) ?? (t["name"] as? String) ?? "Tím"
                    self.roots.append(FolderNode(title: name, owner: uri, folderURI: nil, parent: nil))
                }
            } else if case .failure(let e) = r {
                Diagnostics.shared.log("Knižnica", "/me/teams → \(e.localizedDescription)")
            }
            self.outline.reloadData()
            let saved = UserDefaults.standard.string(forKey: self.lastOwnerKey)
            let rootNode = self.roots.first(where: { $0.owner == saved }) ?? self.roots[0]
            self.outline.expandItem(rootNode)
            self.openNode(rootNode, restoreSaved: true)
        }
    }

    // MARK: Strom priečinkov (bočný panel)

    private func loadChildren(_ node: FolderNode, completion: (() -> Void)? = nil) {
        guard node.children == nil, !node.loading else { completion?(); return }
        node.loading = true
        let path = node.folderURI.map { "\($0)/items" } ?? "\(node.owner)/folders/root"
        loadFolderPage("\(path)?per_page=100&fields=\(LibraryViewController.folderOnlyFields)", node: node, acc: [], completion: completion)
    }

    private func loadFolderPage(_ path: String, node: FolderNode, acc: [FolderNode], completion: (() -> Void)?) {
        VimeoAPI.shared.apiRequest(path) { [weak self] r in
            guard let self = self else { return }
            var all = acc
            var next: String?
            switch r {
            case .success(let j):
                for d in j["data"] as? [[String: Any]] ?? [] {
                    guard (d["type"] as? String) == "folder", let f = d["folder"] as? [String: Any],
                          let uri = f["uri"] as? String else { continue }
                    all.append(FolderNode(title: f["name"] as? String ?? "Priečinok", owner: node.owner, folderURI: uri, parent: node))
                }
                next = (j["paging"] as? [String: Any])?["next"] as? String
            case .failure(let e):
                Diagnostics.shared.log("Knižnica", "strom \(path) → \(e.localizedDescription)")
            }
            if let n = next {
                self.loadFolderPage(n, node: node, acc: all, completion: completion)
                return
            }
            node.children = all
            node.loading = false
            self.programmaticSelection = true
            self.outline.reloadItem(node, reloadChildren: true)
            self.programmaticSelection = false
            self.syncOutlineSelection()
            completion?()
        }
    }

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        if item == nil { return topItems.count }
        guard let n = item as? FolderNode else { return 0 }
        return n.children?.count ?? 0
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        guard let n = item as? FolderNode else { return topItems[index] }
        return n.children![index]
    }

    func outlineView(_ outlineView: NSOutlineView, isGroupItem item: Any) -> Bool { item is SidebarHeader }

    func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool { !(item is SidebarHeader) }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        guard let n = item as? FolderNode else { return false }
        return n.children == nil || !(n.children!.isEmpty)
    }

    func outlineViewItemWillExpand(_ notification: Notification) {
        if let n = notification.userInfo?["NSObject"] as? FolderNode { loadChildren(n) }
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        if let h = item as? SidebarHeader {
            let cell = NSTableCellView()
            let l = NSTextField(labelWithString: h.title)
            l.font = .systemFont(ofSize: 11, weight: .semibold)
            l.textColor = .secondaryLabelColor
            cell.addSubview(l)
            l.translatesAutoresizingMaskIntoConstraints = false
            l.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2).isActive = true
            l.centerYAnchor.constraint(equalTo: cell.centerYAnchor).isActive = true
            return cell
        }
        let n: FolderNode
        var favIcon = false
        if let fb = item as? FavoriteBox {
            n = FolderNode(title: fb.fav.title, owner: fb.fav.owner, folderURI: fb.fav.uri, parent: nil)
            favIcon = true
        } else if let fn = item as? FolderNode {
            n = fn
        } else {
            return nil
        }
        let cell = NSTableCellView()
        let symbol = favIcon ? "star.fill" : (n.folderURI == nil ? (n.owner == "/me" ? "film" : "person.3") : "folder")
        let iv = NSImageView(image: NSImage(systemSymbolName: symbol, accessibilityDescription: nil) ?? NSImage())
        iv.contentTintColor = favIcon ? .systemYellow : UI.brand
        iv.setContentHuggingPriority(.required, for: .horizontal)
        let label = NSTextField(labelWithString: n.title)
        label.lineBreakMode = .byTruncatingTail
        label.font = n.folderURI == nil ? .systemFont(ofSize: 13, weight: .semibold) : .systemFont(ofSize: 13)
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let st = NSStackView(views: [iv, label])
        st.orientation = .horizontal
        st.spacing = 6
        cell.addSubview(st)
        st.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            st.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
            st.trailingAnchor.constraint(lessThanOrEqualTo: cell.trailingAnchor, constant: -4),
            st.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        cell.toolTip = n.title
        return cell
    }

    func outlineViewSelectionDidChange(_ notification: Notification) {
        guard !programmaticSelection else { return }
        let item = outline.item(atRow: outline.selectedRow)
        if let fb = item as? FavoriteBox { openFavorite(fb.fav); return }
        guard let n = item as? FolderNode else { return }
        openNode(n, restoreSaved: false)
    }

    // Kontextové menu stromu (pridať/odobrať obľúbené)
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let item = outline.item(atRow: outline.clickedRow)
        if let fb = item as? FavoriteBox {
            let mi = NSMenuItem(title: "Odobrať z obľúbených", action: #selector(treeToggleFavorite(_:)), keyEquivalent: "")
            mi.target = self
            mi.representedObject = ["owner": fb.fav.owner, "uri": fb.fav.uri]
            menu.addItem(mi)
        } else if let n = item as? FolderNode, let uri = n.folderURI {
            let fav = isFavorite(owner: n.owner, uri: uri)
            let mi = NSMenuItem(title: fav ? "Odobrať z obľúbených" : "Pridať medzi obľúbené",
                                action: #selector(treeToggleFavorite(_:)), keyEquivalent: "")
            mi.target = self
            mi.representedObject = n
            menu.addItem(mi)
        }
    }

    @objc private func treeToggleFavorite(_ sender: NSMenuItem) {
        if let n = sender.representedObject as? FolderNode {
            toggleFavorite(owner: n.owner, path: n.path.map { ["title": $0.title, "uri": $0.folderURI ?? ""] })
        } else if let d = sender.representedObject as? [String: String], let owner = d["owner"], let uri = d["uri"] {
            favorites.removeAll { $0.owner == owner && $0.uri == uri }
            saveFavorites()
        }
    }

    /// Otvorí knižnicu alebo priečinok zo stromu.
    private func openNode(_ node: FolderNode, restoreSaved: Bool) {
        stack = node.path.map { Level(title: $0.title, folderURI: $0.folderURI, node: $0) }
        if restoreSaved, node.folderURI == nil, let data = UserDefaults.standard.data(forKey: lastFolderKey),
           let saved = (try? JSONSerialization.jsonObject(with: data)) as? [[String: String]],
           saved.first?["owner"] == node.owner {
            for l in saved.dropFirst() {
                if let uri = l["uri"], !uri.isEmpty, let t = l["title"] { stack.append(Level(title: t, folderURI: uri, node: nil)) }
            }
        }
        searchQuery = nil
        searchField.stringValue = ""
        loadLevel()
    }

    /// Označí v strome aktuálny priečinok (ak je už načítaný) a rozbalí cestu k nemu.
    private func syncOutlineSelection() {
        // Ak je otvorený obľúbený priečinok, označ ho v Obľúbených.
        if stack.count > 1, let uri = stack.last?.folderURI,
           let fav = favorites.first(where: { $0.owner == currentOwner && $0.uri == uri }) {
            let row = outline.row(forItem: box(for: fav))
            if row >= 0 && row != outline.selectedRow {
                programmaticSelection = true
                outline.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
                programmaticSelection = false
            }
            return
        }
        guard let rootNode = roots.first(where: { $0.owner == currentOwner }) else { return }
        var node = rootNode
        for level in stack.dropFirst() {
            guard let kids = node.children, let child = kids.first(where: { $0.folderURI == level.folderURI }) else { break }
            outline.expandItem(node)
            node = child
        }
        let row = outline.row(forItem: node)
        if row >= 0 && row != outline.selectedRow {
            programmaticSelection = true
            outline.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            outline.scrollRowToVisible(row)
            programmaticSelection = false
        }
    }

    private var currentOwner: String {
        return stack.first?.node?.owner ?? UserDefaults.standard.string(forKey: lastOwnerKey) ?? "/me"
    }

    private func saveStack() {
        let owner = currentOwner
        UserDefaults.standard.set(owner, forKey: lastOwnerKey)
        var arr: [[String: String]] = [["owner": owner]]
        for l in stack.dropFirst() { arr.append(["uri": l.folderURI ?? "", "title": l.title]) }
        if let d = try? JSONSerialization.data(withJSONObject: arr) { UserDefaults.standard.set(d, forKey: lastFolderKey) }
    }

    // MARK: Obsah (mriežka)

    private func loadLevel() {
        guard let level = stack.last else { return }
        let owner = currentOwner
        saveStack()
        updatePathBar()
        updateStar()
        syncOutlineSelection()
        let id = UUID()
        requestID = id
        rows = []
        nextPage = nil
        collection.reloadData()
        showStatus("Načítavam…")
        if let q = searchQuery {
            runSearch(q, owner: owner, id: id)
        } else if let folder = level.folderURI {
            fetch("\(folder)/items?per_page=100&fields=\(LibraryViewController.itemFields)", id: id, itemsFormat: true)
        } else {
            fetch("\(owner)/folders/root?per_page=100&fields=\(LibraryViewController.itemFields)", id: id, itemsFormat: true)
        }
    }

    private func fetch(_ path: String, id: UUID, itemsFormat: Bool) {
        loading = true
        nextIsItems = itemsFormat
        VimeoAPI.shared.apiRequest(path) { [weak self] r in
            guard let self = self, self.requestID == id else { return }
            self.loading = false
            switch r {
            case .success(let j):
                var newRows: [Row] = []
                for d in j["data"] as? [[String: Any]] ?? [] {
                    if itemsFormat {
                        if (d["type"] as? String) == "folder", let f = d["folder"] as? [String: Any], let uri = f["uri"] as? String {
                            let date = (f["modified_time"] as? String).flatMap { ISO8601DateFormatter().date(from: $0) }
                            newRows.append(.folder(uri: uri, name: f["name"] as? String ?? "Priečinok", date: date))
                        } else if let v = d["video"] as? [String: Any], let item = LibraryViewController.parse(v) {
                            newRows.append(.video(item))
                        }
                    } else if let item = LibraryViewController.parse(d) {
                        newRows.append(.video(item))
                    }
                }
                var folders: [Row] = []
                var videos: [Row] = []
                for row in self.rows + newRows {
                    if case .folder = row { folders.append(row) } else { videos.append(row) }
                }
                self.rows = folders + videos
                self.nextPage = (j["paging"] as? [String: Any])?["next"] as? String
                self.collection.reloadData()
                if self.rows.isEmpty { self.showStatus(self.searchQuery == nil ? "Prázdny priečinok." : "Nič sa nenašlo.") }
                else { self.statusLabel.isHidden = true }
            case .failure(let e):
                Diagnostics.shared.log("Knižnica", "\(path) → \(e.localizedDescription)")
                if self.rows.isEmpty {
                    if self.stack.count > 1 && self.searchQuery == nil && self.stack.last?.node == nil {
                        self.stack = [self.stack[0]]
                        self.loadLevel()
                    } else {
                        self.showStatus("Obsah sa nepodarilo načítať.\n\(e.localizedDescription)")
                    }
                }
            }
        }
    }

    static func parse(_ j: [String: Any]) -> Item? {
        var ref: VimeoVideoRef?
        if let link = j["link"] as? String, let url = URL(string: link) { ref = VimeoLinks.videoRef(from: url) }
        if ref == nil, let uri = j["uri"] as? String, let id = uri.split(separator: "/").last.map(String.init), VimeoLinks.isNumeric(id) {
            ref = VimeoVideoRef(id: id, hash: nil, startTime: nil)
        }
        guard var r = ref else { return nil }
        r.startTime = nil
        var thumb: URL?
        if let sizes = (j["pictures"] as? [String: Any])?["sizes"] as? [[String: Any]] {
            let pick = sizes.first(where: { (($0["width"] as? NSNumber)?.intValue ?? 0) >= 295 }) ?? sizes.last
            thumb = (pick?["link"] as? String).flatMap { URL(string: $0) }
        }
        let iso = ISO8601DateFormatter()
        let date = ((j["created_time"] as? String) ?? (j["modified_time"] as? String)).flatMap { iso.date(from: $0) }
        let privacy = ((j["privacy"] as? [String: Any])?["view"] as? String) ?? ""
        let name = (j["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "(bez názvu)"
        return Item(ref: r, title: name, duration: (j["duration"] as? NSNumber)?.doubleValue ?? 0,
                    date: date, thumb: thumb, privacy: privacy)
    }

    @objc private func scrolled() {
        guard let next = nextPage, !loading, let sv = collection.enclosingScrollView else { return }
        let visible = sv.contentView.bounds
        if visible.maxY > collection.frame.height - 500 {
            nextPage = nil
            fetch(next, id: requestID, itemsFormat: nextIsItems)
        }
    }

    // MARK: Mriežka – dáta

    func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int {
        return rows.count
    }

    func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
        let item = collectionView.makeItem(withIdentifier: LibraryViewController.gridID, for: indexPath)
        guard let g = item as? GridItem, indexPath.item < rows.count else { return item }
        let idx = indexPath.item
        let f = DateFormatter()
        f.dateStyle = .medium
        f.timeStyle = .none
        switch rows[idx] {
        case .folder(_, let name, let date):
            var meta = "Priečinok"
            if let d = date { meta += "  ·  " + f.string(from: d) }
            if case .folder(let uri, _, _) = rows[idx], isFavorite(owner: currentOwner, uri: uri) { meta = "★ " + meta }
            g.configure(title: name, meta: meta, image: nil, isFolder: true)
        case .video(let v):
            var meta: [String] = []
            if v.duration > 0 { meta.append(VimeoLinks.formatTime(v.duration)) }
            if let d = v.date { meta.append(f.string(from: d)) }
            switch v.privacy {
            case "anybody": meta.append("Verejné")
            case "unlisted": meta.append("Nezverejnené")
            case "nobody", "password", "disable", "users", "contacts", "team": meta.append("Súkromné")
            default: break
            }
            var img: NSImage?
            if let u = v.thumb {
                if let c = thumbCache[u] { img = c } else { loadThumb(u, index: idx) }
            }
            g.configure(title: v.title, meta: meta.joined(separator: "  ·  "), image: img, isFolder: false)
        }
        g.menuProvider = { [weak self] in self?.contextMenu(for: idx) }
        return g
    }

    func collectionView(_ collectionView: NSCollectionView, didSelectItemsAt indexPaths: Set<IndexPath>) {
        guard let ip = indexPaths.first, ip.item < rows.count else { return }
        collectionView.deselectAll(nil)
        // Otvorí sa až po pustení myši – inak by sa nedala dlaždica ťahať do priečinka.
        guard NSEvent.pressedMouseButtons & 1 != 0 else { open(rows[ip.item]); return }
        pendingOpen = ip.item
        if let m = mouseUpMonitor { NSEvent.removeMonitor(m) }
        mouseUpMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseUp) { [weak self] e in
            guard let self = self else { return e }
            if let m = self.mouseUpMonitor { NSEvent.removeMonitor(m); self.mouseUpMonitor = nil }
            if let i = self.pendingOpen, i < self.rows.count {
                self.pendingOpen = nil
                let row = self.rows[i]
                DispatchQueue.main.async { self.open(row) }
            }
            return e
        }
    }

    // MARK: Presúvanie ťahaním (dlaždica → priečinok v mriežke alebo v strome)

    func collectionView(_ collectionView: NSCollectionView, canDragItemsAt indexPaths: Set<IndexPath>, with event: NSEvent) -> Bool {
        return indexPaths.allSatisfy { $0.item < rows.count }
    }

    func collectionView(_ collectionView: NSCollectionView, pasteboardWriterForItemAt indexPath: IndexPath) -> NSPasteboardWriting? {
        let item = NSPasteboardItem()
        item.setString(String(indexPath.item), forType: LibraryViewController.dragType)
        return item
    }

    func collectionView(_ collectionView: NSCollectionView, draggingSession session: NSDraggingSession,
                        willBeginAt screenPoint: NSPoint, forItemsAt indexPaths: Set<IndexPath>) {
        pendingOpen = nil
    }

    private func draggedIndex(_ info: NSDraggingInfo) -> Int? {
        guard let s = info.draggingPasteboard.string(forType: LibraryViewController.dragType), let i = Int(s), i < rows.count else { return nil }
        return i
    }

    func collectionView(_ collectionView: NSCollectionView, validateDrop draggingInfo: NSDraggingInfo,
                        proposedIndexPath proposedDropIndexPath: AutoreleasingUnsafeMutablePointer<NSIndexPath>,
                        dropOperation proposedDropOperation: UnsafeMutablePointer<NSCollectionView.DropOperation>) -> NSDragOperation {
        let target = (proposedDropIndexPath.pointee as IndexPath).item
        guard proposedDropOperation.pointee == .on, let src = draggedIndex(draggingInfo), src != target,
              target < rows.count, case .folder = rows[target] else { return [] }
        return .move
    }

    func collectionView(_ collectionView: NSCollectionView, acceptDrop draggingInfo: NSDraggingInfo,
                        indexPath: IndexPath, dropOperation: NSCollectionView.DropOperation) -> Bool {
        guard let src = draggedIndex(draggingInfo), indexPath.item < rows.count,
              case .folder(let uri, let name, _) = rows[indexPath.item] else { return false }
        let path = (currentPath.map { $0["title"] ?? "" } + [name]).joined(separator: " › ")
        move(src, to: LibraryTarget(owner: currentOwner, folderURI: uri, path: path))
        return true
    }

    func outlineView(_ outlineView: NSOutlineView, validateDrop info: NSDraggingInfo, proposedItem item: Any?, proposedChildIndex index: Int) -> NSDragOperation {
        guard draggedIndex(info) != nil else { return [] }
        if let n = item as? FolderNode {
            outlineView.setDropItem(n, dropChildIndex: NSOutlineViewDropOnItemIndex)
            return .move
        }
        if let fb = item as? FavoriteBox {
            outlineView.setDropItem(fb, dropChildIndex: NSOutlineViewDropOnItemIndex)
            return .move
        }
        return []
    }

    func outlineView(_ outlineView: NSOutlineView, acceptDrop info: NSDraggingInfo, item: Any?, childIndex index: Int) -> Bool {
        guard let src = draggedIndex(info) else { return false }
        if let n = item as? FolderNode { move(src, to: n.target); return true }
        if let fb = item as? FavoriteBox {
            move(src, to: LibraryTarget(owner: fb.fav.owner, folderURI: fb.fav.uri.isEmpty ? nil : fb.fav.uri, path: fb.fav.path.map { $0["title"] ?? "" }.joined(separator: " › ")))
            return true
        }
        return false
    }

    private func loadThumb(_ url: URL, index: Int) {
        URLSession.shared.dataTask(with: url) { [weak self] data, _, _ in
            guard let d = data, let img = NSImage(data: d) else { return }
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.thumbCache[url] = img
                if index < self.rows.count, case .video(let v) = self.rows[index], v.thumb == url {
                    self.collection.reloadItems(at: [IndexPath(item: index, section: 0)])
                }
            }
        }.resume()
    }

    // MARK: Navigácia

    private func updatePathBar() {
        pathBar.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for (i, level) in stack.enumerated() {
            if i > 0 { pathBar.addArrangedSubview(UI.label("›", size: 15, color: .tertiaryLabelColor)) }
            let isLast = i == stack.count - 1 && searchQuery == nil
            let b = NSButton(title: level.title, target: self, action: #selector(pathClicked(_:)))
            b.isBordered = false
            b.tag = i
            b.font = .systemFont(ofSize: isLast ? 16 : 14, weight: isLast ? .semibold : .regular)
            b.contentTintColor = isLast ? .labelColor : .secondaryLabelColor
            b.lineBreakMode = .byTruncatingTail
            b.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            pathBar.addArrangedSubview(b)
        }
        if searchQuery != nil {
            pathBar.addArrangedSubview(UI.label("›  Výsledky hľadania", size: 16, weight: .semibold))
        }
    }

    @objc private func pathClicked(_ sender: NSButton) {
        guard sender.tag < stack.count else { return }
        stack = Array(stack.prefix(sender.tag + 1))
        searchQuery = nil
        searchField.stringValue = ""
        loadLevel()
    }

    func goUp() -> Bool {
        if searchQuery != nil {
            searchQuery = nil
            searchField.stringValue = ""
        } else if stack.count > 1 {
            stack.removeLast()
        } else {
            return false
        }
        loadLevel()
        return true
    }

    private func open(_ row: Row) {
        switch row {
        case .folder(let uri, let name, _):
            let node = stack.last?.node?.children?.first(where: { $0.folderURI == uri })
            stack.append(Level(title: name, folderURI: uri, node: node))
            searchQuery = nil
            searchField.stringValue = ""
            if let parent = stack[stack.count - 2].node, parent.children == nil {
                loadChildren(parent)   // načítaj strom, aby sa dal označiť
            }
            loadLevel()
        case .video(let item):
            onOpenVideo?(item.ref)
        }
    }

    /// Vyhľadávanie: aktuálny priečinok, celá knižnica, vlastné videá + priečinky podľa názvu.
    private func runSearch(_ q: String, owner: String, id: UUID) {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        let enc = q.addingPercentEncoding(withAllowedCharacters: allowed) ?? q
        let f = LibraryViewController.videoFields
        var sources: [String] = []
        if let folder = stack.last?.folderURI { sources.append("\(folder)/videos?per_page=100&query=\(enc)&fields=\(f)") }
        sources.append("\(owner)/videos?per_page=100&query=\(enc)&fields=\(f)")
        if owner != "/me" { sources.append("/me/videos?per_page=100&query=\(enc)&fields=\(f)") }
        let needle = q.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        func matches(_ s: String) -> Bool { s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).contains(needle) }

        var videos: [Row] = []
        var seen = Set<String>()
        var errors: [String] = []
        loading = true
        func finish() {
            guard requestID == id else { return }
            loading = false
            // Priečinky z už načítaného stromu, ktorých názov obsahuje hľadaný text.
            var folders: [Row] = []
            var seenF = Set<String>()
            func walk(_ n: FolderNode) {
                if let u = n.folderURI, matches(n.title), !seenF.contains(u) { seenF.insert(u); folders.append(.folder(uri: u, name: n.title, date: nil)) }
                n.children?.forEach(walk)
            }
            roots.forEach(walk)
            // Videá v aktuálnom zobrazení (ak ich Vimeo hľadanie nevrátilo).
            rows = folders + videos
            nextPage = nil
            collection.reloadData()
            if rows.isEmpty {
                showStatus(errors.count == sources.count ? "Vyhľadávanie zlyhalo.\n\(errors.first ?? "")" : "Nič sa nenašlo pre „\(q)“.")
            } else {
                statusLabel.isHidden = true
            }
        }
        func step(_ i: Int) {
            guard requestID == id else { return }
            guard i < sources.count else { finish(); return }
            VimeoAPI.shared.apiRequest(sources[i]) { [weak self] r in
                guard let self = self, self.requestID == id else { return }
                switch r {
                case .success(let j):
                    for d in j["data"] as? [[String: Any]] ?? [] {
                        if let item = LibraryViewController.parse(d), !seen.contains(item.ref.id) {
                            seen.insert(item.ref.id)
                            videos.append(.video(item))
                        }
                    }
                case .failure(let e):
                    errors.append(e.localizedDescription)
                    Diagnostics.shared.log("Hľadanie", "\(sources[i]) → \(e.localizedDescription)")
                }
                step(i + 1)
            }
        }
        step(0)
    }

    /// Hľadanie spustené z adresného riadku.
    func search(text: String) {
        _ = view
        searchField.stringValue = text
        if roots.isEmpty && !loadedOnce { showIfNeeded() }
        searchChanged()
    }

    @objc private func searchChanged() {
        let q = searchField.stringValue.trimmingCharacters(in: .whitespaces)
        searchQuery = q.isEmpty ? nil : q
        loadLevel()
    }

    @objc func refreshCurrent() {
        if roots.isEmpty { reloadAll(); return }
        if let n = stack.last?.node {
            n.children = nil
            outline.reloadItem(n, reloadChildren: true)
        }
        loadLevel()
    }

    @objc private func login() { onLogin?() }

    private func showStatus(_ s: String) {
        statusLabel.stringValue = s
        statusLabel.isHidden = false
    }

    // MARK: Kontextové menu, nahrávanie, sťahovanie

    private var menuIndex = -1

    private func contextMenu(for index: Int) -> NSMenu? {
        guard index < rows.count else { return nil }
        menuIndex = index
        let m = NSMenu()
        m.addItem(withTitle: "Otvoriť", action: #selector(contextOpen), keyEquivalent: "").target = self
        if case .folder(let uri, _, _) = rows[index] {
            let fav = isFavorite(owner: currentOwner, uri: uri)
            m.addItem(withTitle: fav ? "Odobrať z obľúbených" : "Pridať medzi obľúbené",
                      action: #selector(contextToggleFavorite), keyEquivalent: "").target = self
        }
        if case .video = rows[index] {
            m.addItem(withTitle: "Stiahnuť…", action: #selector(contextDownload), keyEquivalent: "").target = self
            m.addItem(withTitle: "Kopírovať odkaz", action: #selector(contextCopyLink), keyEquivalent: "").target = self
        }
        m.addItem(.separator())
        m.addItem(withTitle: "Presunúť do priečinka…", action: #selector(contextMove), keyEquivalent: "").target = self
        m.addItem(withTitle: "Premenovať…", action: #selector(contextRename), keyEquivalent: "").target = self
        return m
    }

    private var menuItem: Item? {
        guard menuIndex >= 0, menuIndex < rows.count, case .video(let item) = rows[menuIndex] else { return nil }
        return item
    }

    @objc private func contextOpen() {
        guard menuIndex >= 0, menuIndex < rows.count else { return }
        open(rows[menuIndex])
    }

    @objc private func contextToggleFavorite() {
        guard menuIndex >= 0, menuIndex < rows.count, case .folder(let uri, let name, _) = rows[menuIndex] else { return }
        toggleFavorite(owner: currentOwner, path: currentPath + [["title": name, "uri": uri]])
        collection.reloadData()
    }

    @objc private func contextDownload() {
        guard let i = menuItem else { NSSound.beep(); return }
        let anchor = collection.item(at: IndexPath(item: menuIndex, section: 0))?.view ?? collection!
        TransferManager.shared.chooseDownload(ref: i.ref, title: i.title, from: anchor)
    }

    @objc private func contextCopyLink() {
        guard let i = menuItem else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(i.ref.pageURL.absoluteString, forType: .string)
    }

    private var currentTarget: LibraryTarget {
        LibraryTarget(owner: currentOwner, folderURI: stack.last?.folderURI, path: stack.map { $0.title }.joined(separator: " › "))
    }

    /// Nahratie: výber súborov → názov každého videa + cieľový priečinok.
    @objc func uploadVideo() {
        guard let window = view.window else { return }
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.allowedFileTypes = ["public.movie", "mp4", "mov", "m4v", "avi", "mkv", "mxf", "webm"]
        panel.message = "Vyberte video (alebo viac videí) na nahratie"
        panel.prompt = "Pokračovať"
        panel.beginSheetModal(for: window) { [weak self] resp in
            guard resp == .OK, !panel.urls.isEmpty else { return }
            DispatchQueue.main.async { self?.showUploadSheet(files: panel.urls) }
        }
    }

    private func showUploadSheet(files: [URL]) {
        guard let window = view.window else { return }
        let a = NSAlert()
        a.messageText = files.count == 1 ? "Nahrať video na Vimeo" : "Nahrať \(files.count) videí na Vimeo"
        a.informativeText = "Zadajte názov videa a vyberte priečinok, kam sa nahrá."
        var fields: [NSTextField] = []
        let names = NSStackView()
        names.orientation = .vertical
        names.alignment = .leading
        names.spacing = 6
        for f in files {
            let label = UI.label(f.lastPathComponent, size: 11, color: .secondaryLabelColor)
            let field = NSTextField(string: f.deletingPathExtension().lastPathComponent)
            field.placeholderString = "Názov videa"
            field.translatesAutoresizingMaskIntoConstraints = false
            field.widthAnchor.constraint(equalToConstant: 456).isActive = true
            label.translatesAutoresizingMaskIntoConstraints = false
            label.widthAnchor.constraint(equalToConstant: 456).isActive = true
            names.addArrangedSubview(label)
            names.addArrangedSubview(field)
            fields.append(field)
        }
        let namesHeight = min(CGFloat(files.count) * 48, 200)
        let namesScroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 460, height: namesHeight))
        let flipped = FlippedView(frame: NSRect(x: 0, y: 0, width: 460, height: max(namesHeight, CGFloat(files.count) * 48)))
        flipped.addSubview(names)
        names.translatesAutoresizingMaskIntoConstraints = false
        names.leadingAnchor.constraint(equalTo: flipped.leadingAnchor).isActive = true
        names.topAnchor.constraint(equalTo: flipped.topAnchor).isActive = true
        namesScroll.documentView = flipped
        namesScroll.hasVerticalScroller = files.count > 4
        namesScroll.drawsBackground = false

        let picker = FolderPickerView(roots: roots, initial: currentTarget, height: 200)
        let folderTitle = UI.label("Kam nahrať (priečinok):", size: 12, weight: .semibold)
        let nameTitle = UI.label(files.count == 1 ? "Názov videa:" : "Názvy videí:", size: 12, weight: .semibold)
        let total = namesHeight + 20 + picker.frame.height + 28
        let acc = NSView(frame: NSRect(x: 0, y: 0, width: 460, height: total))
        nameTitle.frame = NSRect(x: 0, y: total - 18, width: 460, height: 18)
        namesScroll.frame = NSRect(x: 0, y: total - 20 - namesHeight, width: 460, height: namesHeight)
        folderTitle.frame = NSRect(x: 0, y: picker.frame.height + 4, width: 460, height: 18)
        picker.frame.origin = .zero
        acc.addSubview(nameTitle)
        acc.addSubview(namesScroll)
        acc.addSubview(folderTitle)
        acc.addSubview(picker)
        a.accessoryView = acc
        a.addButton(withTitle: "Nahrať")
        a.addButton(withTitle: "Zrušiť")
        a.window.initialFirstResponder = fields.first
        a.beginSheetModal(for: window) { [weak self] r in
            guard r == .alertFirstButtonReturn else { return }
            let dest = picker.selection
            for (i, f) in files.enumerated() {
                let name = fields[i].stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
                TransferManager.shared.upload(file: f, name: name, ownerPath: dest.owner, folderURI: dest.folderURI) { [weak self] in
                    self?.loadLevel()
                }
            }
            AppDelegate.shared.showTransfers(nil)
            _ = self
        }
    }

    // MARK: Presun, premenovanie, nový priečinok

    @objc private func contextMove() {
        guard menuIndex >= 0, menuIndex < rows.count, let window = view.window else { return }
        let idx = menuIndex
        let a = NSAlert()
        switch rows[idx] {
        case .video(let v): a.messageText = "Presunúť video „\(v.title)“"
        case .folder(_, let name, _): a.messageText = "Presunúť priečinok „\(name)“"
        }
        a.informativeText = "Vyberte cieľový priečinok."
        let picker = FolderPickerView(roots: roots, initial: currentTarget, height: 260)
        if case .folder(let uri, _, _) = rows[idx] { picker.excludedURI = uri }
        a.accessoryView = picker
        a.addButton(withTitle: "Presunúť")
        a.addButton(withTitle: "Zrušiť")
        a.beginSheetModal(for: window) { [weak self] r in
            guard r == .alertFirstButtonReturn else { return }
            self?.move(idx, to: picker.selection)
        }
    }

    /// Presunie video alebo priečinok z mriežky do cieľa.
    private func move(_ index: Int, to dest: LibraryTarget) {
        guard index < rows.count else { return }
        let row = rows[index]
        let window = view.window
        let done: (Result<[String: Any], Error>, String) -> Void = { [weak self] r, what in
            guard let self = self else { return }
            switch r {
            case .success:
                if let i = self.rows.firstIndex(where: { self.same($0, row) }), self.searchQuery == nil, dest != self.currentTarget {
                    self.rows.remove(at: i)
                    self.collection.reloadData()
                }
                self.invalidateTree(dest.folderURI)
                self.showToast("✓ \(what) presunuté do: \(dest.path)")
            case .failure(let e):
                Diagnostics.shared.log("Knižnica", "presun → \(e.localizedDescription)")
                Ask.error("Presun sa nepodaril", "\(e.localizedDescription)\n\nVideá a priečinky sa dajú presúvať len v rámci tej istej knižnice (vlastnej alebo tímovej) a musíte mať na to oprávnenie.", in: window)
            }
        }
        switch row {
        case .video(let v):
            if let folder = dest.folderURI {
                VimeoAPI.shared.apiRequest("\(folder)/videos/\(v.ref.id)", method: "PUT", body: nil) { r in done(r, "Video") }
            } else {
                // Do koreňa knižnice = vybrať z aktuálneho priečinka.
                VimeoAPI.shared.apiRequest("/videos/\(v.ref.id)?fields=parent_folder.uri") { r in
                    let parent = (try? r.get()).flatMap { ($0["parent_folder"] as? [String: Any])?["uri"] as? String } ?? self.stack.last?.folderURI
                    guard let p = parent else { done(.success([:]), "Video"); return }
                    VimeoAPI.shared.apiRequest("\(p)/videos/\(v.ref.id)", method: "DELETE", body: nil) { r in done(r, "Video") }
                }
            }
        case .folder(let uri, _, _):
            guard dest.folderURI != uri else { return }
            let body: [String: Any] = ["parent_folder_uri": dest.folderURI ?? NSNull()]
            VimeoAPI.shared.apiRequest(uri, method: "PATCH", body: body) { r in done(r, "Priečinok") }
        }
    }

    private func same(_ a: Row, _ b: Row) -> Bool {
        switch (a, b) {
        case (.video(let x), .video(let y)): return x.ref.id == y.ref.id
        case (.folder(let x, _, _), .folder(let y, _, _)): return x == y
        default: return false
        }
    }

    /// Strom sa pri ďalšom rozbalení načíta nanovo.
    private func invalidateTree(_ uri: String?) {
        func walk(_ n: FolderNode) {
            if n.folderURI == uri || n.folderURI == stack.last?.folderURI { n.children = nil }
            n.children?.forEach(walk)
        }
        roots.forEach(walk)
        outline.reloadData()
        syncOutlineSelection()
    }

    @objc private func contextRename() {
        guard menuIndex >= 0, menuIndex < rows.count else { return }
        let idx = menuIndex
        let (path, old): (String, String)
        switch rows[idx] {
        case .video(let v): (path, old) = ("/videos/\(v.ref.id)", v.title)
        case .folder(let uri, let name, _): (path, old) = (uri, name)
        }
        Ask.text("Premenovať", value: old, ok: "Premenovať", in: view.window) { [weak self] name in
            VimeoAPI.shared.apiRequest(path, method: "PATCH", body: ["name": name]) { r in
                guard let self = self else { return }
                switch r {
                case .success:
                    if idx < self.rows.count {
                        switch self.rows[idx] {
                        case .video(let v):
                            self.rows[idx] = .video(Item(ref: v.ref, title: name, duration: v.duration, date: v.date, thumb: v.thumb, privacy: v.privacy))
                        case .folder(let uri, _, let d):
                            self.rows[idx] = .folder(uri: uri, name: name, date: d)
                            self.invalidateTree(nil)
                        }
                        self.collection.reloadItems(at: [IndexPath(item: idx, section: 0)])
                    }
                case .failure(let e):
                    Ask.error("Premenovanie sa nepodarilo", e.localizedDescription, in: self.view.window)
                }
            }
        }
    }

    @objc private func newFolder() {
        guard !roots.isEmpty else { onLogin?(); return }
        let t = currentTarget
        Ask.text("Nový priečinok", info: "Vytvorí sa v: \(t.path)", ok: "Vytvoriť", in: view.window) { [weak self] name in
            var body: [String: Any] = ["name": name]
            if let p = t.folderURI { body["parent_folder_uri"] = p }
            let owner = t.owner == "/me" ? "/me" : t.owner
            VimeoAPI.shared.apiRequest("\(owner)/projects", method: "POST", body: body) { r in
                guard let self = self else { return }
                switch r {
                case .success:
                    self.refreshCurrent()
                    self.showToast("✓ Priečinok „\(name)“ vytvorený")
                case .failure(let e):
                    Ask.error("Priečinok sa nepodarilo vytvoriť", e.localizedDescription, in: self.view.window)
                }
            }
        }
    }

    private var toastLabel: NSTextField?

    private func showToast(_ text: String) {
        toastLabel?.removeFromSuperview()
        let l = NSTextField(labelWithString: text)
        l.font = .systemFont(ofSize: 12, weight: .semibold)
        l.textColor = .white
        l.backgroundColor = UI.brand
        l.drawsBackground = true
        l.alignment = .center
        l.wantsLayer = true
        l.layer?.cornerRadius = 8
        l.layer?.masksToBounds = true
        view.addSubview(l)
        l.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            l.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            l.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -24),
            l.heightAnchor.constraint(equalToConstant: 28),
            l.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, constant: -40),
        ])
        l.stringValue = "   \(text)   "
        toastLabel = l
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak l] in l?.removeFromSuperview() }
    }
}


// MARK: - Dlaždica mriežky

final class GridItemView: NSView {
    var menuProvider: (() -> NSMenu?)?
    var onLayout: (() -> Void)?
    override var isFlipped: Bool { true }
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 14
        layer?.cornerCurve = .continuous
        layer?.backgroundColor = NSColor.controlBackgroundColor.cgColor
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowOpacity = 0.10
        layer?.shadowRadius = 6
        layer?.shadowOffset = CGSize(width: 0, height: -1)
        layer?.borderWidth = 1
        layer?.borderColor = NSColor.separatorColor.withAlphaComponent(0.5).cgColor
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }
    override func menu(for event: NSEvent) -> NSMenu? { menuProvider?() }
    override func layout() {
        super.layout()
        onLayout?()
    }
}

/// Dlaždica mriežky – pozície sa počítajú ručne: náhľad 16:9 hore, pod ním názov (max. 2 riadky) a údaje.
final class GridItem: NSCollectionViewItem {
    private let thumbBox = NSView()
    private let thumb = NSImageView()
    private let folderIcon = NSImageView()
    private let titleField = NSTextField(labelWithString: "")
    private let metaField = NSTextField(labelWithString: "")
    var menuProvider: (() -> NSMenu?)? {
        get { (view as? GridItemView)?.menuProvider }
        set { (view as? GridItemView)?.menuProvider = newValue }
    }

    override func loadView() {
        let v = GridItemView()
        thumbBox.wantsLayer = true
        thumbBox.layer?.cornerRadius = 10
        thumbBox.layer?.cornerCurve = .continuous
        thumbBox.layer?.masksToBounds = true
        thumb.imageScaling = .scaleProportionallyUpOrDown
        folderIcon.imageScaling = .scaleProportionallyUpOrDown
        folderIcon.image = NSImage(systemSymbolName: "folder.fill", accessibilityDescription: "Priečinok")
        folderIcon.contentTintColor = UI.brand
        folderIcon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 48, weight: .regular)
        thumbBox.addSubview(thumb)
        thumbBox.addSubview(folderIcon)
        titleField.font = .systemFont(ofSize: 13, weight: .semibold)
        titleField.lineBreakMode = .byTruncatingTail
        titleField.maximumNumberOfLines = 2
        titleField.cell?.wraps = true
        titleField.cell?.truncatesLastVisibleLine = true
        metaField.font = .systemFont(ofSize: 11)
        metaField.textColor = .secondaryLabelColor
        metaField.lineBreakMode = .byTruncatingTail
        metaField.maximumNumberOfLines = 1
        for s in [thumbBox, titleField, metaField] as [NSView] {
            s.translatesAutoresizingMaskIntoConstraints = true
            v.addSubview(s)
        }
        v.onLayout = { [weak self] in self?.layoutParts() }
        view = v
    }

    private func layoutParts() {
        let b = view.bounds
        let pad: CGFloat = 8
        let w = b.width - 2 * pad
        let th = (w * 9 / 16).rounded()
        thumbBox.frame = NSRect(x: pad, y: pad, width: w, height: th)
        thumb.frame = thumbBox.bounds
        let icon: CGFloat = min(64, th * 0.5)
        folderIcon.frame = NSRect(x: (w - icon) / 2, y: (th - icon) / 2, width: icon, height: icon)
        let tw = w - 2
        let titleH = min(titleField.sizeThatFits(NSSize(width: tw, height: 40)).height, 34)
        titleField.frame = NSRect(x: pad + 2, y: th + pad + 8, width: tw, height: ceil(titleH))
        metaField.frame = NSRect(x: pad + 2, y: titleField.frame.maxY + 2, width: tw, height: 15)
    }

    func configure(title t: String, meta m: String, image: NSImage?, isFolder: Bool) {
        _ = view
        titleField.stringValue = t
        titleField.toolTip = t
        metaField.stringValue = m
        folderIcon.isHidden = !isFolder
        thumb.isHidden = isFolder
        if isFolder {
            thumb.image = nil
            thumbBox.layer?.backgroundColor = UI.brand.withAlphaComponent(0.14).cgColor
        } else {
            thumb.image = image
            thumbBox.layer?.backgroundColor = NSColor.black.cgColor
        }
        view.needsLayout = true
    }

    override var isSelected: Bool {
        didSet { updateSelectionLook() }
    }

    private func updateSelectionLook() {
        guard let l = view.layer else { return }
        l.borderWidth = isSelected ? 2 : 1
        l.borderColor = (isSelected ? UI.brand : NSColor.separatorColor.withAlphaComponent(0.5)).cgColor
        l.backgroundColor = (isSelected ? UI.brand.withAlphaComponent(0.10) : NSColor.controlBackgroundColor).cgColor
    }
}
