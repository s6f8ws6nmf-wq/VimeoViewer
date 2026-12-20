import Foundation
import WebKit

/// Viac Vimeo účtov (bez obmedzenia počtu). Prihlásenie je v cookies vimeo.com; každému účtu si uložíme jeho cookies
/// a pri prepnutí ich vymeníme. Súbor je v ~/Library/Application Support/Vimeo Viewer/accounts.json (len pre používateľa).
final class AccountStore {
    static let shared = AccountStore()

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
            // Relačné cookies (bez dátumu platnosti) by po zatvorení appky zmizli – dáme im platnosť, aby prihlásenie ostalo.
            p[.expires] = Date(timeIntervalSince1970: c.expires ?? Date().addingTimeInterval(180 * 86400).timeIntervalSince1970)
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
        ["accounts": data.accounts.map { ["id": $0.id, "name": $0.name] }, "active": data.active ?? NSNull()]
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
                let acc = Acc(id: UUID().uuidString, name: name, cookies: cks)
                self.data.accounts.append(acc)
                self.data.active = acc.id
            }
            self.persist()
            let names = cks.map { $0.name }.sorted().joined(separator: ",")
            Diagnostics.shared.log("Účty", "uložené prihlásenie „\(name)“: \(cks.count) cookies (\(names))")
            completion(nil)
        }
    }

    /// Zlúči cookies: nové hodnoty prepíšu staré, ale cookies, ktoré v úložisku chýbajú (napr. relačné po reštarte), ostanú zachované.
    private func merge(_ old: [Ck], _ new: [Ck]) -> [Ck] {
        var out = old
        for n in new {
            if let i = out.firstIndex(where: { $0.name == n.name && $0.domain == n.domain && $0.path == n.path }) { out[i] = n } else { out.append(n) }
        }
        return out
    }

    /// Po štarte appky: WebKit zahodí relačné cookies, preto z uloženého účtu doplní tie, ktoré v úložisku chýbajú.
    func restoreIfNeeded(completion: @escaping () -> Void) {
        vimeoCookies { [weak self] cookies in
            guard let self = self,
                  let acc = self.data.accounts.first(where: { $0.id == self.data.active }) ?? self.data.accounts.first else { completion(); return }
            let have = Set(cookies.map { "\($0.name)|\($0.domain)|\($0.path)" })
            let missing = acc.cookies.filter { !have.contains("\($0.name)|\($0.domain)|\($0.path)") }
            Diagnostics.shared.log("Účty", "štart: v úložisku \(cookies.count) cookies, z uloženého účtu „\(acc.name)“ chýba \(missing.count)")
            guard !missing.isEmpty else { completion(); return }
            self.install(missing) {
                self.data.active = acc.id
                self.persist()
                WebSession.shared.resetSession()
                completion()
            }
        }
    }

    private func snapshotActive(_ completion: @escaping () -> Void) {
        guard let id = data.active, data.accounts.contains(where: { $0.id == id }) else { completion(); return }
        vimeoCookies { [weak self] cookies in
            guard let self = self else { return }
            if !cookies.isEmpty, let j = self.data.accounts.firstIndex(where: { $0.id == id }) {
                self.data.accounts[j].cookies = self.merge(self.data.accounts[j].cookies, self.encode(cookies))
            }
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

    // MARK: API v mene iného účtu (z uložených cookies)

    private var jwtCache: [String: (jwt: String, at: Date)] = [:]
    private lazy var plainSession: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.httpShouldSetCookies = false
        c.httpCookieAcceptPolicy = .never
        c.timeoutIntervalForRequest = 25
        return URLSession(configuration: c)
    }()

    private func fetchJWT(_ acc: Acc, force: Bool, completion: @escaping (String?) -> Void) {
        if !force, let c = jwtCache[acc.id], Date().timeIntervalSince(c.at) < 240 { completion(c.jwt); return }
        let cookie = acc.cookies.filter { $0.domain.hasSuffix("vimeo.com") }.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
        func attempt(_ paths: [String]) {
            guard let p = paths.first else { DispatchQueue.main.async { completion(nil) }; return }
            var req = URLRequest(url: URL(string: "https://vimeo.com" + p)!)
            req.setValue(cookie, forHTTPHeaderField: "Cookie")
            req.setValue("application/json", forHTTPHeaderField: "Accept")
            req.setValue("XMLHttpRequest", forHTTPHeaderField: "X-Requested-With")
            req.setValue(VimeoAPI.userAgent, forHTTPHeaderField: "User-Agent")
            plainSession.dataTask(with: req) { [weak self] data, resp, _ in
                if let d = data, (resp as? HTTPURLResponse)?.statusCode == 200,
                   let j = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any], let jwt = j["jwt"] as? String {
                    DispatchQueue.main.async { self?.jwtCache[acc.id] = (jwt, Date()); completion(jwt) }
                } else { attempt(Array(paths.dropFirst())) }
            }.resume()
        }
        attempt(["/_next/viewer", "/_rv/viewer"])
    }

    /// Vráti slovník rovnakého tvaru ako `api` v rozhraní: ok, status, json, error.
    func api(_ id: String, method: String, path: String, body: [String: Any]?, completion: @escaping ([String: Any]) -> Void) {
        func fail(_ msg: String, _ status: Int = 0) { completion(["ok": false, "status": status, "json": [String: Any](), "error": msg]) }
        guard let acc = data.accounts.first(where: { $0.id == id }) else { fail("Neznámy účet"); return }
        guard let url = URL(string: path.hasPrefix("http") ? path : "https://api.vimeo.com" + path) else { fail("Neplatná adresa"); return }
        func run(force: Bool) {
            fetchJWT(acc, force: force) { [weak self] jwt in
                guard let self = self, let jwt = jwt else { fail("Vimeo nevrátilo prístupový kľúč pre tento účet (prihláste sa do neho znova)."); return }
                var req = URLRequest(url: url)
                req.httpMethod = method
                req.setValue("jwt \(jwt)", forHTTPHeaderField: "Authorization")
                req.setValue("application/vnd.vimeo.*+json;version=3.4", forHTTPHeaderField: "Accept")
                if let b = body, let d = try? JSONSerialization.data(withJSONObject: b) {
                    req.httpBody = d
                    req.setValue("application/json", forHTTPHeaderField: "Content-Type")
                }
                self.plainSession.dataTask(with: req) { data, resp, err in
                    let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                    DispatchQueue.main.async {
                        if code == 401 && !force { run(force: true); return }
                        var json: [String: Any] = [:]
                        if let d = data, !d.isEmpty, let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] { json = o }
                        if (200..<300).contains(code) { completion(["ok": true, "status": code, "json": json, "error": NSNull()]); return }
                        let msg = (json["developer_message"] as? String) ?? (json["error"] as? String) ?? err?.localizedDescription ?? "HTTP \(code)"
                        completion(["ok": false, "status": code, "json": json, "error": msg])
                    }
                }.resume()
            }
        }
        if data.active == id { VimeoAPI.shared.apiRequest(path, method: method, body: body) { r in
            switch r {
            case .success(let j): completion(["ok": true, "status": 200, "json": j, "error": NSNull()])
            case .failure(let e): completion(["ok": false, "status": 0, "json": [String: Any](), "error": e.localizedDescription])
            } }
        } else { run(force: false) }
    }
}
