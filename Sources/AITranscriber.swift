import Foundation
import AVFoundation

/// AI prepis cez Groq (Whisper large v3 turbo) – rovnako ako v aplikácii Timecode Logger.
/// Zvuk videa sa stiahne z Vimea, zmenší (AAC 16 kHz mono) a pošle do Groq po častiach.
enum AITranscriber {
    static let groqBase = "https://api.groq.com/openai"
    static let model = "whisper-large-v3-turbo"
    static let chunkSeconds: Double = 900

    /// Vlastný kľúč používateľa (Nastavenia); ak nie je, použije sa kľúč zabudovaný v aplikácii.
    static var customGroqKey: String? {
        get {
            let k = UserDefaults.standard.string(forKey: "groqKey")?.trimmingCharacters(in: .whitespacesAndNewlines)
            return (k?.isEmpty ?? true) ? nil : k
        }
        set { UserDefaults.standard.set(newValue, forKey: "groqKey") }
    }

    private static let builtInGroq: [UInt8] = [9, 43, 30, 11, 17, 54, 40, 52, 106, 12, 21, 3, 57, 108, 42, 19, 98, 59, 3, 108, 56, 2, 50, 62, 3, 28, 105, 56, 35, 62, 29, 13, 62, 106, 21, 17, 17, 107, 20, 25, 40, 10, 54, 51, 59, 63, 60, 18, 104, 9, 25, 52, 5, 49, 41, 61]
    static var builtInGroqKey: String { String(decoding: builtInGroq.reversed().map { $0 ^ 0x5A }, as: UTF8.self) }

    static var groqKey: String? { customGroqKey ?? builtInGroqKey }

    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    // MARK: Uložené prepisy

    private static var cacheDir: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let d = base.appendingPathComponent("Vimeo Viewer/AI prepisy", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    static func cached(_ ref: VimeoVideoRef) -> [Cue]? {
        let f = cacheDir.appendingPathComponent("\(ref.id).json")
        guard let d = try? Data(contentsOf: f),
              let arr = (try? JSONSerialization.jsonObject(with: d)) as? [[String: Any]] else { return nil }
        let c = arr.compactMap { j -> Cue? in
            guard let t = j["t"] as? String else { return nil }
            return Cue(start: (j["s"] as? NSNumber)?.doubleValue ?? 0, end: (j["e"] as? NSNumber)?.doubleValue ?? 0, text: t)
        }
        return c.isEmpty ? nil : c
    }

    static func store(_ ref: VimeoVideoRef, _ cues: [Cue]) {
        let arr = cues.map { ["s": $0.start, "e": $0.end, "t": $0.text] as [String: Any] }
        if let d = try? JSONSerialization.data(withJSONObject: arr) {
            try? d.write(to: cacheDir.appendingPathComponent("\(ref.id).json"))
        }
    }

    static func removeCached(_ ref: VimeoVideoRef) {
        try? FileManager.default.removeItem(at: cacheDir.appendingPathComponent("\(ref.id).json"))
    }

    // MARK: Celý postup

    /// progress: (text stavu, 0…1)
    static func run(ref: VimeoVideoRef, language: String?, progress: @escaping (String, Double) -> Void,
                    completion: @escaping (Result<[Cue], Error>) -> Void) {
        guard let key = groqKey else {
            completion(.failure(Failure(message: "Chýba Groq API kľúč. Zadajte ho v Nastaveniach (⌘,) – je zadarmo na console.groq.com.")))
            return
        }
        progress("Zisťujem súbor videa…", 0)
        mediaURL(ref) { r in
            switch r {
            case .failure(let e): completion(.failure(e))
            case .success(let url):
                progress("Sťahujem video na spracovanie zvuku…", 0.02)
                download(url, progress: { p in progress("Sťahujem video… \(Int(p * 100)) %", 0.02 + p * 0.28) }) { r2 in
                    switch r2 {
                    case .failure(let e): completion(.failure(e))
                    case .success(let file):
                        transcribeFile(file, key: key, language: language, progress: progress) { r3 in
                            try? FileManager.default.removeItem(at: file)
                            completion(r3)
                        }
                    }
                }
            }
        }
    }

    /// Najmenší súbor videa, ktorý Vimeo sprístupní (stačí na zvuk).
    private static func mediaURL(_ ref: VimeoVideoRef, completion: @escaping (Result<URL, Error>) -> Void) {
        VimeoAPI.shared.apiRequest("\(ref.apiPath)?fields=download,play,files") { r in
            switch r {
            case .failure(let e):
                completion(.failure(Failure(message: "Súbor videa sa nepodarilo zistiť: \(e.localizedDescription)")))
            case .success(let j):
                var candidates: [(Double, String)] = []
                for d in j["download"] as? [[String: Any]] ?? [] {
                    if let l = d["link"] as? String { candidates.append(((d["size"] as? NSNumber)?.doubleValue ?? 1e12, l)) }
                }
                let play = j["play"] as? [String: Any]
                for p in play?["progressive"] as? [[String: Any]] ?? [] {
                    if let l = p["link"] as? String { candidates.append(((p["width"] as? NSNumber)?.doubleValue ?? 1e6, l)) }
                }
                for f in j["files"] as? [[String: Any]] ?? [] where (f["quality"] as? String) != "hls" && (f["quality"] as? String) != "dash" {
                    if let l = f["link"] as? String { candidates.append(((f["size"] as? NSNumber)?.doubleValue ?? 1e12, l)) }
                }
                guard let best = candidates.min(by: { $0.0 < $1.0 }), let u = URL(string: best.1) else {
                    completion(.failure(Failure(message: "Vimeo k tomuto videu neposkytuje súbor na spracovanie (sťahovanie je vypnuté alebo nemáte oprávnenie). AI prepis potrebuje prístup k súboru videa.")))
                    return
                }
                completion(.success(u))
            }
        }
    }

    private final class DL: NSObject, URLSessionDownloadDelegate {
        let progress: (Double) -> Void
        let done: (Result<URL, Error>) -> Void
        init(progress: @escaping (Double) -> Void, done: @escaping (Result<URL, Error>) -> Void) { self.progress = progress; self.done = done }
        func urlSession(_ s: URLSession, downloadTask: URLSessionDownloadTask, didWriteData b: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
            if totalBytesExpectedToWrite > 0 { progress(Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)) }
        }
        func urlSession(_ s: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
            let ext = downloadTask.response?.url?.pathExtension.isEmpty == false ? downloadTask.response!.url!.pathExtension : "mp4"
            let dest = FileManager.default.temporaryDirectory.appendingPathComponent("vv-ai-\(UUID().uuidString).\(ext)")
            do { try FileManager.default.moveItem(at: location, to: dest); done(.success(dest)) } catch { done(.failure(error)) }
        }
        func urlSession(_ s: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            if let e = error { done(.failure(e)) }
            s.finishTasksAndInvalidate()
        }
    }

    private static func download(_ url: URL, progress: @escaping (Double) -> Void, completion: @escaping (Result<URL, Error>) -> Void) {
        var finished = false
        let delegate = DL(progress: { p in DispatchQueue.main.async { progress(p) } }, done: { r in
            DispatchQueue.main.async {
                guard !finished else { return }
                finished = true
                completion(r)
            }
        })
        let session = URLSession(configuration: .default, delegate: delegate, delegateQueue: nil)
        session.downloadTask(with: url).resume()
    }

    // MARK: Zvuk po častiach → Groq

    private static func transcribeFile(_ file: URL, key: String, language: String?, progress: @escaping (String, Double) -> Void,
                                       completion: @escaping (Result<[Cue], Error>) -> Void) {
        let asset = AVURLAsset(url: file)
        let total = CMTimeGetSeconds(asset.duration)
        guard total.isFinite, total > 0 else { completion(.failure(Failure(message: "Súbor videa sa nedá prečítať."))); return }
        guard !asset.tracks(withMediaType: .audio).isEmpty else { completion(.failure(Failure(message: "Video nemá zvukovú stopu."))); return }
        let parts = Int(ceil(total / chunkSeconds))
        var all: [Cue] = []
        var prompt = ""

        func step(_ i: Int) {
            guard i < parts else { completion(.success(all)); return }
            let start = Double(i) * chunkSeconds
            let len = min(chunkSeconds, total - start)
            let out = FileManager.default.temporaryDirectory.appendingPathComponent("vv-ai-\(UUID().uuidString).m4a")
            let base = 0.3 + 0.7 * Double(i) / Double(parts)
            progress("Pripravujem zvuk (časť \(i + 1) z \(parts))…", base)
            let range = CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 600), duration: CMTime(seconds: len, preferredTimescale: 600))
            exportAudio(asset: asset, range: range, to: out) { err in
                if let e = err { completion(.failure(e)); return }
                progress("AI prepisuje (časť \(i + 1) z \(parts))…", base + 0.35 / Double(parts))
                groq(file: out, key: key, language: language, prompt: prompt, attempt: 0, progress: progress) { r in
                    try? FileManager.default.removeItem(at: out)
                    switch r {
                    case .failure(let e): completion(.failure(e))
                    case .success(let segs):
                        all += segs.map { Cue(start: $0.start + start, end: $0.end + start, text: $0.text) }
                        prompt = String(segs.map { $0.text }.joined(separator: " ").suffix(600))
                        step(i + 1)
                    }
                }
            }
        }
        step(0)
    }

    private static func exportAudio(asset: AVURLAsset, range: CMTimeRange, to out: URL, completion: @escaping (Error?) -> Void) {
        guard let track = asset.tracks(withMediaType: .audio).first else {
            completion(Failure(message: "Video nemá zvukovú stopu."))
            return
        }
        do {
            let reader = try AVAssetReader(asset: asset)
            reader.timeRange = range
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false,
                AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
                AVSampleRateKey: 16000, AVNumberOfChannelsKey: 1])
            output.alwaysCopiesSampleData = false
            reader.add(output)
            try? FileManager.default.removeItem(at: out)
            let writer = try AVAssetWriter(outputURL: out, fileType: .m4a)
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 16000, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 32000])
            input.expectsMediaDataInRealTime = false
            writer.add(input)
            guard reader.startReading(), writer.startWriting() else {
                completion(reader.error ?? writer.error ?? Failure(message: "Zvuk sa nepodarilo spracovať."))
                return
            }
            writer.startSession(atSourceTime: range.start)
            let q = DispatchQueue(label: "vv.ai.audio")
            var done = false
            input.requestMediaDataWhenReady(on: q) {
                while input.isReadyForMoreMediaData && !done {
                    if let sb = output.copyNextSampleBuffer() {
                        input.append(sb)
                    } else {
                        done = true
                        input.markAsFinished()
                        writer.finishWriting {
                            let ok = writer.status == .completed && reader.status != .failed
                            DispatchQueue.main.async {
                                completion(ok ? nil : (writer.error ?? reader.error ?? Failure(message: "Zvuk sa nepodarilo spracovať.")))
                            }
                        }
                    }
                }
            }
        } catch {
            completion(error)
        }
    }

    private static func groq(file: URL, key: String, language: String?, prompt: String, attempt: Int,
                             progress: @escaping (String, Double) -> Void, completion: @escaping (Result<[Cue], Error>) -> Void) {
        guard let audio = try? Data(contentsOf: file) else { completion(.failure(Failure(message: "Zvuk sa nedá načítať."))); return }
        let boundary = "vv-\(UUID().uuidString)"
        var body = Data()
        func field(_ name: String, _ value: String) {
            body.append("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".data(using: .utf8)!)
        }
        body.append("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"chunk.m4a\"\r\nContent-Type: audio/m4a\r\n\r\n".data(using: .utf8)!)
        body.append(audio)
        body.append("\r\n".data(using: .utf8)!)
        field("model", model)
        field("response_format", "verbose_json")
        field("timestamp_granularities[]", "segment")
        field("temperature", "0")
        if let l = language, !l.isEmpty { field("language", l) }
        if !prompt.isEmpty { field("prompt", prompt) }
        body.append("--\(boundary)--\r\n".data(using: .utf8)!)

        var req = URLRequest(url: URL(string: groqBase + "/v1/audio/transcriptions")!)
        req.httpMethod = "POST"
        req.timeoutInterval = 300
        req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        func retry(after s: Double) {
            DispatchQueue.main.asyncAfter(deadline: .now() + s) {
                groq(file: file, key: key, language: language, prompt: prompt, attempt: attempt + 1, progress: progress, completion: completion)
            }
        }
        URLSession.shared.uploadTask(with: req, from: body) { data, resp, err in
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            let j = data.flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] } ?? [:]
            DispatchQueue.main.async {
                if let e = err {
                    if attempt < 3 { retry(after: 5) } else { completion(.failure(Failure(message: "Groq: bez spojenia (\(e.localizedDescription))."))) }
                    return
                }
                if code == 429 || code >= 500 {
                    if attempt < 6 {
                        progress(code == 429 ? "Groq: dosiahnutý bezplatný limit – čakám a skúsim znova…" : "Groq je preťažený – skúsim znova…", -1)
                        retry(after: code == 429 ? 30 : 8)
                    } else {
                        completion(.failure(Failure(message: code == 429 ? "Groq: vyčerpaný bezplatný limit (za hodinu / deň). Skúste neskôr." : "Groq je nedostupný (HTTP \(code)).")))
                    }
                    return
                }
                guard (200..<300).contains(code) else {
                    let msg = ((j["error"] as? [String: Any])?["message"] as? String) ?? "HTTP \(code)"
                    Diagnostics.shared.log("AI prepis", "Groq → \(code) \(msg)")
                    completion(.failure(Failure(message: code == 401 ? "Neplatný Groq API kľúč – skontrolujte ho v Nastaveniach." : "Groq: \(msg)")))
                    return
                }
                let segs = (j["segments"] as? [[String: Any]] ?? []).compactMap { s -> Cue? in
                    guard let t = (s["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
                    let nsp = (s["no_speech_prob"] as? NSNumber)?.doubleValue ?? 0
                    let lp = (s["avg_logprob"] as? NSNumber)?.doubleValue ?? 0
                    if nsp > 0.6 && lp < -0.8 { return nil }   // typické „halucinácie“ na tichu / hudbe
                    return Cue(start: (s["start"] as? NSNumber)?.doubleValue ?? 0, end: (s["end"] as? NSNumber)?.doubleValue ?? 0, text: t)
                }
                completion(.success(segs))
            }
        }.resume()

    }
}
