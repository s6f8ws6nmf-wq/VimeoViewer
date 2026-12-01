import Foundation

/// AI zhrnutie videa z prepisu – Groq (Llama), rovnaký bezplatný kľúč ako AI prepis.
enum AISummarizer {
    static let models = ["llama-3.3-70b-versatile", "openai/gpt-oss-120b", "llama-3.1-8b-instant"]
    static let chunkChars = 11000

    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    // MARK: Uložené zhrnutia

    private static var dir: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let d = base.appendingPathComponent("Vimeo Viewer/AI zhrnutia", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }
    static func cached(_ id: String) -> String? { try? String(contentsOf: dir.appendingPathComponent("\(id).txt"), encoding: .utf8) }
    static func store(_ id: String, _ text: String) { try? text.write(to: dir.appendingPathComponent("\(id).txt"), atomically: true, encoding: .utf8) }
    static func remove(_ id: String) { try? FileManager.default.removeItem(at: dir.appendingPathComponent("\(id).txt")) }

    // MARK: Zhrnutie

    static func run(cues: [Cue], title: String, language: String, progress: @escaping (String) -> Void,
                    completion: @escaping (Result<String, Error>) -> Void) {
        guard let key = AITranscriber.groqKey else {
            completion(.failure(Failure(message: "Chýba Groq API kľúč. Zadajte ho v Nastaveniach (⌘,) – je zadarmo na console.groq.com.")))
            return
        }
        let lines = cues.map { "[\(VimeoLinks.formatTime($0.start))] \($0.text)" }
        var chunks: [String] = []
        var cur = ""
        for l in lines {
            if cur.count + l.count > chunkChars && !cur.isEmpty { chunks.append(cur); cur = "" }
            cur += l + "\n"
        }
        if !cur.isEmpty { chunks.append(cur) }
        guard !chunks.isEmpty else { completion(.failure(Failure(message: "Prepis je prázdny."))); return }

        let system = "Si skúsený televízny dramaturg a strihač. Analyzuješ prepis videa s časmi vo formáte [m:ss] alebo [h:mm:ss]. Píšeš vecne, stručne a presne. Nikdy si nevymýšľaj obsah ani časy, ktoré v prepise nie sú."

        func final(_ material: String) {
            progress("AI píše zhrnutie…")
            let prompt = """
            Video: „\(title)“
            Napíš analýzu videa v jazyku: \(language).
            Použi presne tento formát (nadpisy veľkými písmenami, bez hviezdičiek a bez markdownu):

            ZHRNUTIE
            3 až 6 viet o čom je video, kto v ňom vystupuje a ako sa dej vyvíja.

            KĽÚČOVÉ MOMENTY
            - [čas] stručný opis dôležitého momentu (8 až 15 bodov, chronologicky)

            KAPITOLY
            - [čas] názov kapitoly (4 až 10 kapitol, chronologicky)

            POSTAVY A TÉMY
            - meno alebo téma – krátky opis

            Časy preber presne z podkladu.

            PODKLAD:
            \(material)
            """
            chat(key: key, system: system, user: prompt, maxTokens: 2000, progress: progress) { r in
                completion(r.map { $0.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "##", with: "").trimmingCharacters(in: .whitespacesAndNewlines) })
            }
        }

        if chunks.count == 1 { final(chunks[0]); return }

        // Dlhé video: najprv poznámky ku každej časti, potom celkové zhrnutie.
        var notes: [String] = []
        func step(_ i: Int) {
            guard i < chunks.count else { final(notes.joined(separator: "\n")); return }
            progress("AI číta prepis (časť \(i + 1) z \(chunks.count))…")
            let prompt = "Toto je časť \(i + 1) z \(chunks.count) prepisu videa. Vypíš 6 až 12 najdôležitejších momentov tejto časti, každý na nový riadok vo formáte „- [čas] opis“ (jazyk: \(language)). Časy preber presne z prepisu.\n\nPREPIS:\n\(chunks[i])"
            chat(key: key, system: system, user: prompt, maxTokens: 900, progress: progress) { r in
                switch r {
                case .success(let t): notes.append(t); step(i + 1)
                case .failure(let e): completion(.failure(e))
                }
            }
        }
        step(0)
    }

    // MARK: Groq chat

    private static var modelIdx = 0

    static func chat(key: String, system: String, user: String, maxTokens: Int, attempt: Int = 0, modelTry: Int = 0,
                     progress: @escaping (String) -> Void, completion: @escaping (Result<String, Error>) -> Void) {
        let model = models[modelIdx % models.count]
        var req = URLRequest(url: URL(string: AITranscriber.groqBase + "/v1/chat/completions")!)
        req.httpMethod = "POST"
        req.timeoutInterval = 180
        req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: [
            "model": model, "temperature": 0.3, "max_tokens": maxTokens,
            "messages": [["role": "system", "content": system], ["role": "user", "content": user]]])
        URLSession.shared.dataTask(with: req) { data, resp, err in
            let http = resp as? HTTPURLResponse
            let code = http?.statusCode ?? 0
            let j = data.flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] } ?? [:]
            DispatchQueue.main.async {
                func again(after s: Double, nextModel: Bool = false) {
                    if nextModel { modelIdx += 1 }
                    DispatchQueue.main.asyncAfter(deadline: .now() + s) {
                        chat(key: key, system: system, user: user, maxTokens: maxTokens, attempt: attempt + 1,
                             modelTry: modelTry + (nextModel ? 1 : 0), progress: progress, completion: completion)
                    }
                }
                if let e = err {
                    if attempt < 3 { again(after: 4) } else { completion(.failure(Failure(message: "Groq: bez spojenia (\(e.localizedDescription))."))) }
                    return
                }
                let msg = ((j["error"] as? [String: Any])?["message"] as? String) ?? "HTTP \(code)"
                if code == 429 || code == 413 || code >= 500 {
                    if attempt < 8 {
                        let wait = Double(http?.value(forHTTPHeaderField: "retry-after") ?? "") ?? (code == 429 ? 20 : 8)
                        progress("Groq: bezplatný limit – čakám \(Int(min(wait, 60))) s a pokračujem…")
                        again(after: min(max(wait, 2), 60))
                    } else {
                        completion(.failure(Failure(message: "Groq: vyčerpaný bezplatný limit. Skúste o chvíľu.")))
                    }
                    return
                }
                if (code == 404 || (code == 400 && msg.lowercased().contains("model"))) && modelTry < models.count - 1 {
                    again(after: 0, nextModel: true)
                    return
                }
                guard (200..<300).contains(code),
                      let choice = (j["choices"] as? [[String: Any]])?.first,
                      let text = (choice["message"] as? [String: Any])?["content"] as? String else {
                    Diagnostics.shared.log("AI zhrnutie", "Groq → \(code) \(msg)")
                    completion(.failure(Failure(message: code == 401 ? "Neplatný Groq API kľúč – skontrolujte ho v Nastaveniach." : "Groq: \(msg)")))
                    return
                }
                completion(.success(text))
            }
        }.resume()
    }
}
