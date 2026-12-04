import AppKit

/// Miesto v knižnici: knižnica (owner) + voliteľne priečinok.
struct LibraryTarget: Equatable {
    let owner: String
    let folderURI: String?
    let path: String
}

extension FolderNode {
    var target: LibraryTarget {
        LibraryTarget(owner: owner, folderURI: folderURI, path: path.map { $0.title }.joined(separator: " › "))
    }

    /// Načíta podpriečinky (všetky stránky).
    func loadChildren(completion: @escaping () -> Void) {
        guard children == nil, !loading else { completion(); return }
        loading = true
        let base = folderURI.map { "\($0)/items" } ?? "\(owner)/folders/root"
        var acc: [FolderNode] = []
        func page(_ p: String) {
            VimeoAPI.shared.apiRequest(p) { [weak self] r in
                guard let self = self else { return }
                var next: String?
                switch r {
                case .success(let j):
                    for d in j["data"] as? [[String: Any]] ?? [] {
                        guard (d["type"] as? String) == "folder", let f = d["folder"] as? [String: Any],
                              let uri = f["uri"] as? String else { continue }
                        acc.append(FolderNode(title: f["name"] as? String ?? "Priečinok", owner: self.owner, folderURI: uri, parent: self))
                    }
                    next = (j["paging"] as? [String: Any])?["next"] as? String
                case .failure(let e):
                    Diagnostics.shared.log("Knižnica", "priečinky \(p) → \(e.localizedDescription)")
                }
                if let n = next { page(n); return }
                self.children = acc
                self.loading = false
                completion()
            }
        }
        page("\(base)?per_page=100&fields=type,folder.uri,folder.name")
    }
}

/// Strom priečinkov na výber cieľa (nahrávanie, presun).
final class FolderPickerView: NSView, NSOutlineViewDataSource, NSOutlineViewDelegate {
    private let outline = NSOutlineView()
    private let roots: [FolderNode]
    private let pathLabel = UI.label("", size: 12, weight: .semibold, color: UI.brand)
    private(set) var selection: LibraryTarget
    /// Priečinok, ktorý sa nedá vybrať (napr. presúvaný priečinok).
    var excludedURI: String?
    var onChange: ((LibraryTarget) -> Void)?

    init(roots: [FolderNode], initial: LibraryTarget, height: CGFloat = 220) {
        self.roots = roots
        selection = initial
        super.init(frame: NSRect(x: 0, y: 0, width: 460, height: height + 26))
        let col = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("f"))
        outline.addTableColumn(col)
        outline.outlineTableColumn = col
        outline.headerView = nil
        outline.rowHeight = 22
        outline.indentationPerLevel = 14
        outline.dataSource = self
        outline.delegate = self
        let sv = NSScrollView(frame: NSRect(x: 0, y: 0, width: 460, height: height))
        sv.documentView = outline
        sv.hasVerticalScroller = true
        sv.borderType = .bezelBorder
        sv.autoresizingMask = [.width, .height]
        addSubview(sv)
        let caption = UI.label("Cieľ:", size: 12, color: .secondaryLabelColor)
        caption.frame = NSRect(x: 0, y: height + 4, width: 40, height: 18)
        pathLabel.frame = NSRect(x: 38, y: height + 4, width: 422, height: 18)
        addSubview(caption)
        addSubview(pathLabel)
        pathLabel.stringValue = initial.path
        outline.reloadData()
        for r in roots where r.owner == initial.owner { outline.expandItem(r) }
        if roots.count == 1 { outline.expandItem(roots[0]) }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) not supported") }

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        guard let n = item as? FolderNode else { return roots.count }
        return n.children?.count ?? 0
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        guard let n = item as? FolderNode else { return roots[index] }
        return n.children![index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        guard let n = item as? FolderNode else { return false }
        return n.children == nil || !(n.children!.isEmpty)
    }

    func outlineViewItemWillExpand(_ notification: Notification) {
        guard let n = notification.userInfo?["NSObject"] as? FolderNode, n.children == nil else { return }
        n.loadChildren { [weak self] in self?.outline.reloadItem(n, reloadChildren: true) }
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let n = item as? FolderNode else { return nil }
        let cell = NSTableCellView()
        let symbol = n.folderURI == nil ? (n.owner == "/me" ? "film" : "person.3") : "folder"
        let iv = NSImageView(image: NSImage(systemSymbolName: symbol, accessibilityDescription: nil) ?? NSImage())
        iv.contentTintColor = n.folderURI == excludedURI && n.folderURI != nil ? .tertiaryLabelColor : UI.brand
        let l = NSTextField(labelWithString: n.title + (n.loading ? " …" : ""))
        l.font = n.folderURI == nil ? .systemFont(ofSize: 12, weight: .semibold) : .systemFont(ofSize: 12)
        l.lineBreakMode = .byTruncatingTail
        let st = NSStackView(views: [iv, l])
        st.spacing = 5
        cell.addSubview(st)
        st.translatesAutoresizingMaskIntoConstraints = false
        st.leadingAnchor.constraint(equalTo: cell.leadingAnchor).isActive = true
        st.trailingAnchor.constraint(lessThanOrEqualTo: cell.trailingAnchor).isActive = true
        st.centerYAnchor.constraint(equalTo: cell.centerYAnchor).isActive = true
        return cell
    }

    func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool {
        guard let n = item as? FolderNode else { return false }
        if let ex = excludedURI, n.path.contains(where: { $0.folderURI == ex }) { return false }
        return true
    }

    func outlineViewSelectionDidChange(_ notification: Notification) {
        guard let n = outline.item(atRow: outline.selectedRow) as? FolderNode else { return }
        selection = n.target
        pathLabel.stringValue = selection.path
        onChange?(selection)
    }
}

enum Ask {
    /// Jednoduchý dialóg s textovým poľom.
    static func text(_ title: String, info: String? = nil, value: String = "", ok: String = "OK",
                     in window: NSWindow?, completion: @escaping (String) -> Void) {
        let a = NSAlert()
        a.messageText = title
        if let i = info { a.informativeText = i }
        let f = NSTextField(frame: NSRect(x: 0, y: 0, width: 360, height: 24))
        f.stringValue = value
        a.accessoryView = f
        a.addButton(withTitle: ok)
        a.addButton(withTitle: "Zrušiť")
        a.window.initialFirstResponder = f
        let handle: (NSApplication.ModalResponse) -> Void = { r in
            let v = f.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if r == .alertFirstButtonReturn, !v.isEmpty { completion(v) }
        }
        if let w = window { a.beginSheetModal(for: w, completionHandler: handle) } else { handle(a.runModal()) }
    }

    static func error(_ title: String, _ text: String, in window: NSWindow?) {
        let a = NSAlert()
        a.alertStyle = .warning
        a.messageText = title
        a.informativeText = text
        if let w = window { a.beginSheetModal(for: w, completionHandler: nil) } else { a.runModal() }
    }
}
