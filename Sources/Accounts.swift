import Foundation
import WebKit

/// Viac Vimeo účtov (najviac 5). Prihlásenie je v cookies vimeo.com; každému účtu si uložíme jeho cookies
/// a pri prepnutí ich vymeníme. Súbor je v ~/Library/Application Support/Vimeo Viewer/accounts.json (len pre používateľa).
final class AccountStore {
    static let shared = AccountStore()
    static let maxAccounts = 5

    struct Ck: Codable {
        var name: String, value: String, domain: String, path: String
        var expires: Double?
        var secure: Bool
        var httpOnly: Bool
    }
    struct Acc: Codable { var id: String; var name: String; var cookies: [Ck] }
    private struct FileData: Codable { var accounts: [Acc] = []; var active: String? }

    private var data = FileData()
    private var cookieStore: WKHTTPCookieStore { WKWebsiteDataStore.default().httpCookieStore }

    private init() { load() }

    // MARK: Súbor

    private var fileURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let d = base.appendingPathComponent("Vimeo Viewer", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d.appendingPathComponent("accounts.json")
    }

    private func load() {
        if let d = try? Data(contentsOf: fileURL), let f = try? JSONDecoder().decode(FileData.self, from: d) { data = f }
    }

    private func persist() {
        guard let d = try? JSONEncoder().encode(data) else { return }
        try? d.write(to: fileURL, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
    }

    // MARK: Cookies

    private func vimeoCookies(_ completion: @escaping ([HTTPCookie]) -> Void) {
        cookieStore.getAllCookies { cookies in
            DispatchQueue.main.async { completion(cookies.filter { $0.domain.lowercased().contains("vimeo") }) }
        }
    }

    private func clearCookies(_ completion: @escaping () -> Void) {
        vimeoCookies { [weak self] cookies in
            guard let self = self, !cookies.isEmpty else { completion(); return }
            let g = DispatchGroup()
            for c in cookies { g.enter(); self.cookieStore.delete(c) { g.leave() } }
            g.notify(queue: .main) { completion() }
        }
    }

    private func install(_ cks: [Ck], _ completion: @escaping () -> Void) {
        let g = DispatchGroup()
        for c in cks {
            var p: [HTTPCookiePropertyKey: Any] = [.name: c.name, .value: c.value, .domain: c.domain, .path: c.path]
            if let e = c.expires { p[.expires] = Date(timeIntervalSince1970: e) }
            if c.secure { p[.secure] = "TRUE" }
            if c.httpOnly { p[HTTPCookiePropertyKey("HttpOnly")] = "TRUE" }
            guard let cookie = HTTPCookie(properties: p) else { continue }
            g.enter(); cookieStore.setCookie(cookie) { g.leave() }
        }
        g.notify(queue: .main) { completion() }
    }

    private func encode(_ cookies: [HTTPCookie]) -> [Ck] {
        cookies.map { Ck(name: $0.name, value: $0.value, domain: $0.domain, path: $0.path,
                         expires: $0.expiresDate?.timeIntervalSince1970, secure: $0.isSecure, httpOnly: $0.isHTTPOnly) }
    }

    // MARK: Rozhranie

    func list() -> [String: Any] {
        ["accounts": data.accounts.map { ["id": $0.id, "name": $0.name] }, "active": data.active ?? NSNull(), "max": Self.maxAccounts]
    }

    /// Uloží aktuálne prihlásenie ako účet `name` (nový alebo existujúci). Vráti chybu pri prekročení limitu.
    func saveCurrent(name: String, completion: @escaping (String?) -> Void) {
        vimeoCookies { [weak self] cookies in
            guard let self = self else { return }
            let cks = self.encode(cookies)
            if let i = self.data.accounts.firstIndex(where: { $0.name == name }) {
                self.data.accounts[i].cookies = cks
                self.data.active = self.data.accounts[i].id
            } else {
                guard self.data.accounts.count < Self.maxAccounts else { completion("Je pripojených už \(Self.maxAccounts) účtov. Niektorý najprv odstráňte."); return }
                let acc = Acc(id: UUID().uuidString, name: name, cookies: cks)
                self.data.accounts.append(acc)
                self.data.active = acc.id
            }
            self.persist()
            completion(nil)
        }
    }

    private func snapshotActive(_ completion: @escaping () -> Void) {
        guard let id = data.active, data.accounts.contains(where: { $0.id == id }) else { completion(); return }
        vimeoCookies { [weak self] cookies in
            guard let self = self else { return }
            if !cookies.isEmpty, let j = self.data.accounts.firstIndex(where: { $0.id == id }) { self.data.accounts[j].cookies = self.encode(cookies) }
            self.persist()
            completion()
        }
    }

    func switchTo(_ id: String, completion: @escaping (Bool) -> Void) {
        guard let target = data.accounts.first(where: { $0.id == id }) else { completion(false); return }
        snapshotActive { [weak self] in
            self?.clearCookies {
                self?.install(target.cookies) {
                    self?.data.active = id
                    self?.persist()
                    WebSession.shared.resetSession()
                    completion(true)
                }
            }
        }
    }

    /// Príprava na prihlásenie ďalšieho účtu: uloží aktuálny a vymaže cookies.
    func beginAdd(completion: @escaping (String?) -> Void) {
        if data.accounts.count >= Self.maxAccounts { completion("Je pripojených už \(Self.maxAccounts) účtov. Niektorý najprv odstráňte."); return }
        snapshotActive { [weak self] in
            self?.clearCookies {
                self?.data.active = nil
                self?.persist()
                WebSession.shared.resetSession()
                completion(nil)
            }
        }
    }

    func remove(_ id: String, completion: @escaping () -> Void) {
        data.accounts.removeAll { $0.id == id }
        if data.active == id {
            data.active = nil
            persist()
            clearCookies { WebSession.shared.resetSession(); completion() }
        } else {
            persist()
            completion()
        }
    }
}
