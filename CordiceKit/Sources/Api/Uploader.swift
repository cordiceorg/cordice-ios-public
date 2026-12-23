import CryptoKit
import Foundation

/// Chunked uploads (proto/cordice/v1/upload.proto, same as web and Android): 512 KiB parts with a
/// SHA-256 each; the manifest hash (SHA-256 over the part digests) lets the server deduplicate.
/// initUpload → getPartUrls (≤ 64 per call) → PUT every part → completeUpload.
///
/// Like Telegram's clients on a bad network: each part is retried on its own with backoff, an
/// expired (403) or already used (409) URL is replaced, and when completion fails the server is
/// asked which parts it holds (`getUploadStatus.stored`) so only the rest is sent again.
public struct Uploader: Sendable {
    public struct Meta: Sendable {
        public var width: Int32?
        public var height: Int32?
        public var durationMs: Int32?

        public init(width: Int32? = nil, height: Int32? = nil, durationMs: Int32? = nil) {
            self.width = width
            self.height = height
            self.durationMs = durationMs
        }
    }

    public static let partSize = 512 * 1024
    private static let parallel = 4
    private static let attempts = 8
    private static let rounds = 4
    /// URLs this close to expiry are replaced before use.
    private static let urlMarginMs: Int64 = 60_000

    private let client: RpcClient
    private let session: URLSession

    public init(client: RpcClient, session: URLSession = .shared) {
        self.client = client
        self.session = session
    }

    /// Uploads `file` and returns its file id (for `InputMedia.fileID`).
    public func upload(
        conversationID: Int64,
        file: URL,
        contentType: String,
        filename: String? = nil,
        meta: Meta = Meta(),
        story: Bool = false,
        progress: @escaping @Sendable (Double) -> Void = { _ in }
    ) async throws -> Int64 {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        let size = Int64(try handle.seekToEnd())
        let count = max(1, Int((size + Int64(Self.partSize) - 1) / Int64(Self.partSize)))

        var digests: [Data] = []
        digests.reserveCapacity(count)
        for i in 0..<count {
            digests.append(Data(SHA256.hash(data: try Self.read(handle, part: i, size: size))))
        }
        let manifest = Data(SHA256.hash(data: digests.reduce(Data(), +)))

        var r = Cordice_V1_InitUploadRequest()
        r.conversationID = conversationID
        r.size = size
        r.contentType = contentType
        if let filename { r.filename = filename }
        r.encrypted = false
        if story { r.story = true }
        r.partsHash = manifest
        if let w = meta.width { r.width = w }
        if let h = meta.height { r.height = h }
        if let d = meta.durationMs { r.durationMs = d }
        let upload = try await client.initUpload(r)
        let fileID = upload.fileID

        if !upload.deduplicated {
            let checksums = digests.enumerated().map { Self.checksum($0.offset, $0.element, size: nil) }
            try await transfer(
                fileID: fileID, count: count, sent: [], checksums: checksums, handle: handle, size: size,
                finalSize: nil, contentType: contentType, progress: progress
            )
        }
        progress(1)
        return fileID
    }

    /// Starts uploading `file` while a recorder writes it (a voice note, `StreamingUpload`): new
    /// full parts are picked up every second. `finish` when the recording is final and unchanged,
    /// `cancel` when it was thrown away, trimmed or joined anew.
    public func stream(conversationID: Int64, file: URL, contentType: String, filename: String? = nil) -> StreamingUpload {
        let s = StreamingUpload(uploader: self, client: client, conversationID: conversationID, file: file, contentType: contentType, filename: filename)
        Task { await s.begin() }
        return s
    }

    static func checksum(_ index: Int, _ digest: Data, size: Int?) -> Cordice_V1_PartChecksum {
        var c = Cordice_V1_PartChecksum()
        c.index = UInt32(index)
        c.sha256 = digest
        if let size { c.size = UInt32(size) }
        return c
    }

    /// Sends every part not in `sent` (a streaming upload sent those while recording), then completes;
    /// when completion fails, asks what storage holds and resends the rest (up to `rounds` times).
    /// `finalSize`: streaming uploads.
    func transfer(
        fileID: Int64, count: Int, sent: Set<Int>, checksums: [Cordice_V1_PartChecksum], handle: FileHandle, size: Int64,
        finalSize: Int64?, contentType: String, progress: @escaping @Sendable (Double) -> Void
    ) async throws {
        let counter = Counter(value: sent.filter { $0 < count }.count)
        let tick: @Sendable () async -> Void = {
            let done = await counter.increment()
            progress(min(0.99, Double(done) / Double(count)))
        }
        let digests = checksums.map(\.sha256)
        do {
            try await sendAll(fileID: fileID, indexes: (0..<count).filter { !sent.contains($0) }, checksums: checksums, handle: handle, size: size, contentType: contentType, tick: tick)
        } catch UploadError.part(let i, let code) where code != 400 && code != 413 {
            _ = i // ran out of attempts: the rounds below resend what storage lacks
        }
        var round = 0
        while true {
            do {
                _ = try await client.completeUpload(fileID: fileID, digests: digests, size: finalSize)
                return
            } catch let e as RpcError where e.code == 401 {
                throw e
            } catch {
                round += 1
                if round >= Self.rounds { throw error }
                let have = Set(try await client.uploadStatus(fileID: fileID).stored.map(Int.init))
                let missing = (0..<count).filter { !have.contains($0) }
                if missing.isEmpty { throw error } // nothing to resend: a real refusal
                do {
                    try await sendAll(fileID: fileID, indexes: missing, checksums: checksums, handle: handle, size: size, contentType: contentType, tick: tick)
                } catch UploadError.part(let i, let code) where code != 400 && code != 413 && round + 1 < Self.rounds {
                    _ = i
                }
            }
        }
    }

    /// One part now (a streaming upload while recording); throws `UploadError` when it does not get through.
    func send(fileID: Int64, checksum: Cordice_V1_PartChecksum, body: Data, contentType: String) async throws {
        try await sendPart(fileID: fileID, checksum: checksum, first: nil, body: body, contentType: contentType)
    }

    /// PUTs the parts `indexes` with up to `parallel` in flight.
    private func sendAll(
        fileID: Int64, indexes: [Int], checksums: [Cordice_V1_PartChecksum], handle: FileHandle, size: Int64, contentType: String,
        tick: @escaping @Sendable () async -> Void
    ) async throws {
        for from in stride(from: 0, to: indexes.count, by: 64) {
            let batch = Array(indexes[from..<min(indexes.count, from + 64)])
            let urls = try await client.partURLs(fileID: fileID, checksums: batch.map { checksums[$0] })
            var byIndex: [Int: Cordice_V1_PresignedPart] = [:]
            for u in urls { byIndex[Int(u.index)] = u }
            try await withThrowingTaskGroup(of: Void.self) { group in
                var running = 0
                for i in batch {
                    if running >= Self.parallel {
                        _ = try await group.next()
                        running -= 1
                    }
                    let body = try Self.read(handle, part: i, size: size)
                    let first = byIndex[i]
                    let checksum = checksums[i]
                    group.addTask {
                        try await sendPart(fileID: fileID, checksum: checksum, first: first, body: body, contentType: contentType)
                        await tick()
                    }
                    running += 1
                }
                try await group.waitForAll()
            }
        }
    }

    /// One part until it is stored, refused for good, or out of attempts.
    private func sendPart(fileID: Int64, checksum: Cordice_V1_PartChecksum, first: Cordice_V1_PresignedPart?, body: Data, contentType: String) async throws {
        let index = Int(checksum.index)
        var url = first
        var attempt = 0
        while true {
            let now = Int64(Date().timeIntervalSince1970 * 1000)
            if url == nil || (url?.expiresAtMs ?? 0) - now < Self.urlMarginMs {
                url = try await client.partURLs(fileID: fileID, checksums: [checksum]).first
            }
            guard let part = url else { throw UploadError.badURL }
            var code = 0
            do {
                code = try await put(part, body: body, contentType: contentType)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                code = 0 // network error: retry
            }
            if (200..<300).contains(code) { return }
            if code == 400 || code == 413 { throw UploadError.part(index + 1, code) }
            attempt += 1
            if attempt >= Self.attempts { throw UploadError.part(index + 1, code) }
            // 403: the URL expired; 409: it was used (perhaps by our attempt whose answer was lost).
            if code == 403 || code == 409 { url = nil }
            try await Task.sleep(nanoseconds: Self.backoff(attempt - 1))
        }
    }

    /// 0.5 s, 1 s, 2 s … ≤ 20 s, ±25 % jitter.
    private static func backoff(_ attempt: Int) -> UInt64 {
        let ms = min(20_000.0, 500.0 * pow(2.0, Double(min(attempt, 10)))) * Double.random(in: 0.75...1.25)
        return UInt64(ms * 1_000_000)
    }

    private func put(_ part: Cordice_V1_PresignedPart, body: Data, contentType: String) async throws -> Int {
        guard let url = URL(string: part.url) else { throw UploadError.badURL }
        var request = URLRequest(url: url)
        request.httpMethod = part.method.isEmpty ? "PUT" : part.method
        request.setValue(contentType, forHTTPHeaderField: "Content-Type")
        for h in part.headers { request.setValue(h.value, forHTTPHeaderField: h.name) }
        let (_, response) = try await session.upload(for: request, from: body)
        return (response as? HTTPURLResponse)?.statusCode ?? 0
    }

    static func read(_ handle: FileHandle, part: Int, size: Int64) throws -> Data {
        let start = UInt64(part) * UInt64(partSize)
        try handle.seek(toOffset: start)
        let length = Int(min(Int64(partSize), size - Int64(start)))
        return length > 0 ? (try handle.read(upToCount: length) ?? Data()) : Data()
    }

    private actor Counter {
        var value: Int
        init(value: Int = 0) { self.value = value }
        func increment() -> Int {
            value += 1
            return value
        }
    }
}

public enum UploadError: LocalizedError {
    case badURL
    case part(Int, Int)
    case http(Int)
    /// The server's own words (`{"error": {"message": …}}`).
    case server(String)

    public var errorDescription: String? {
        switch self {
        case .badURL: return "Сервер вернул неверную ссылку для загрузки"
        case .part(let i, let code): return "Часть \(i) не загрузилась (\(code))"
        case .http(let code):
            switch code {
            case 0: return "Нет связи с сервером. Попробуйте ещё раз"
            case 401: return "Сеанс устарел. Попробуйте ещё раз"
            case 413: return "Файл слишком большой"
            case 415: return "Такой формат не подходит"
            case 429: return "Слишком часто. Попробуйте чуть позже"
            case 500...: return "Сервер не смог сохранить файл (\(code)). Попробуйте позже"
            default: return "Не загрузилось (\(code))"
            }
        case .server(let message): return message
        }
    }
}

/// REST endpoints that are not RPC: profile photo / cover and group photo
/// (`POST /api/v1/me/avatar|cover`, `POST /api/v1/conversations/{id}/photo`).
public struct RestClient: Sendable {
    public let origin: URL
    private let session: URLSession

    /// The RPC host serves REST too: `wss://gw.cordice.org/rpc` → `https://gw.cordice.org`.
    public init(rpcURL: URL, session: URLSession = .shared) {
        var c = URLComponents(url: rpcURL, resolvingAgainstBaseURL: false) ?? URLComponents()
        c.scheme = c.scheme == "ws" ? "http" : "https"
        c.path = ""
        c.query = nil
        origin = c.url ?? rpcURL
        self.session = session
    }

    public func putPicture(cover: Bool, data: Data, contentType: String, accessToken: String) async throws {
        try await send("POST", "/api/v1/me/" + (cover ? "cover" : "avatar"), data, contentType, accessToken)
    }

    public func clearPicture(cover: Bool, accessToken: String) async throws {
        try await send("DELETE", "/api/v1/me/" + (cover ? "cover" : "avatar"), nil, nil, accessToken)
    }

    public func putGroupPhoto(conversationID: Int64, jpeg: Data, accessToken: String) async throws {
        try await send("POST", "/api/v1/conversations/\(conversationID)/photo", jpeg, "image/jpeg", accessToken)
    }

    /// Layer 14: a picture into my sticker set (`POST /api/v1/stickers/sets/{id}/stickers?emoji=…&w=…&h=…`,
    /// the image is the body: WebP/PNG ≤ 512 KB, WebM ≤ 256 KB, GIF ≤ 1 MB). Returns the set's count.
    @discardableResult
    public func addSticker(setID: Int64, emoji: String, data: Data, contentType: String, width: Int, height: Int, accessToken: String) async throws -> Int {
        let base = origin.appendingPathComponent("api/v1/stickers/sets/\(setID)/stickers")
        guard var c = URLComponents(url: base, resolvingAgainstBaseURL: false) else { throw UploadError.badURL }
        c.queryItems = [
            URLQueryItem(name: "emoji", value: emoji),
            URLQueryItem(name: "w", value: String(width)),
            URLQueryItem(name: "h", value: String(height)),
        ]
        guard let url = c.url else { throw UploadError.badURL }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue(contentType, forHTTPHeaderField: "Content-Type")
        let (body, response) = try await session.upload(for: request, from: data)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any]
        guard (200..<300).contains(code) else {
            if code == 401 { throw UploadError.http(401) }
            if let message = (json?["error"] as? [String: Any])?["message"] as? String, !message.isEmpty {
                throw UploadError.server(message)
            }
            throw UploadError.http(code)
        }
        return (json?["count"] as? NSNumber)?.intValue ?? 0
    }

    /// «Мои GIF»: a GIF or a short MP4 (`POST /api/v1/gifs?w=…&h=…`, the file is the body, ≤ 8 MB,
    /// MP4 ≤ 30 s). The server makes an MP4 without sound and a preview, and adds it to my saved
    /// GIFs; the result is ready for `InputMedia.gif_id`. 503 — no transcoder on the server.
    public func uploadGif(data: Data, contentType: String, width: Int? = nil, height: Int? = nil, accessToken: String) async throws -> GifItem {
        let base = origin.appendingPathComponent("api/v1/gifs")
        guard var c = URLComponents(url: base, resolvingAgainstBaseURL: false) else { throw UploadError.badURL }
        if let width, let height, width > 0, height > 0 {
            c.queryItems = [
                URLQueryItem(name: "w", value: String(width)),
                URLQueryItem(name: "h", value: String(height)),
            ]
        }
        guard let url = c.url else { throw UploadError.badURL }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue(contentType, forHTTPHeaderField: "Content-Type")
        let (body, response) = try await session.upload(for: request, from: data)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any]
        guard (200..<300).contains(code) else {
            if code == 401 { throw UploadError.http(401) }
            if let message = (json?["error"] as? [String: Any])?["message"] as? String, !message.isEmpty {
                throw UploadError.server(message)
            }
            if code == 503 { throw UploadError.server("Загрузка GIF сейчас недоступна на сервере") }
            if code == 400 || code == 413 { throw UploadError.server("Нужен GIF или MP4 до 8 МБ и до 30 секунд") }
            throw UploadError.http(code)
        }
        guard let json, let id = json["id"] as? String, !id.isEmpty else { throw UploadError.server("Сервер вернул неверный ответ") }
        var g = Cordice_V1_Gif()
        g.id = id
        g.url = json["url"] as? String ?? ""
        g.previewURL = json["preview_url"] as? String ?? ""
        g.width = (json["width"] as? NSNumber)?.int32Value ?? 0
        g.height = (json["height"] as? NSNumber)?.int32Value ?? 0
        if let title = json["title"] as? String { g.title = title }
        return GifItem(g)
    }

    /// My passkeys (`GET /api/v1/me/passkeys`), oldest first as the server lists them.
    public func passkeys(accessToken: String) async throws -> [PasskeyInfo] {
        var request = URLRequest(url: origin.appendingPathComponent("api/v1/me/passkeys"))
        request.httpMethod = "GET"
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (body, response) = try await session.data(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else { throw Self.error(body, code) }
        guard let list = (try? JSONSerialization.jsonObject(with: body)) as? [[String: Any]] else {
            throw UploadError.server("Сервер вернул неверный ответ")
        }
        return list.compactMap(PasskeyInfo.init(json:))
    }

    /// `DELETE /api/v1/me/passkeys/{id}`: the key stops working for sign-in at once.
    public func deletePasskey(id: String, accessToken: String) async throws {
        let escaped = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))) ?? id
        guard let url = URL(string: origin.absoluteString + "/api/v1/me/passkeys/" + escaped) else { throw UploadError.badURL }
        var request = URLRequest(url: url)
        request.httpMethod = "DELETE"
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        let (body, response) = try await session.data(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else { throw Self.error(body, code) }
    }

    /// `{"error":{"message"}}` from the server, else the status.
    static func error(_ body: Data, _ code: Int) -> UploadError {
        // 401 stays a code whatever the body says: `RpcClient.withAccessToken` refreshes and repeats on it.
        if code == 401 { return .http(401) }
        let json = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
        if let message = (json?["error"] as? [String: Any])?["message"] as? String, !message.isEmpty {
            return .server(message)
        }
        return .http(code)
    }

    private func send(_ method: String, _ path: String, _ body: Data?, _ type: String?, _ token: String) async throws {
        var request = URLRequest(url: origin.appendingPathComponent(String(path.dropFirst())))
        request.httpMethod = method
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let type { request.setValue(type, forHTTPHeaderField: "Content-Type") }
        let (answer, response) = try await session.upload(for: request, from: body ?? Data())
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else { throw Self.error(answer, code) }
    }
}

/// One of my passkeys (`GET /api/v1/me/passkeys`; times are RFC 3339 on the wire).
public struct PasskeyInfo: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let createdAt: Date?
    public let lastUsedAt: Date?

    public init(id: String, name: String, createdAt: Date?, lastUsedAt: Date?) {
        self.id = id
        self.name = name
        self.createdAt = createdAt
        self.lastUsedAt = lastUsedAt
    }

    init?(json: [String: Any]) {
        guard let id = json["id"] as? String, !id.isEmpty else { return nil }
        self.id = id
        name = json["name"] as? String ?? ""
        createdAt = (json["created_at"] as? String).flatMap(Self.date)
        lastUsedAt = (json["last_used_at"] as? String).flatMap(Self.date)
    }

    /// RFC 3339 with or without fractional seconds (chrono writes them when present).
    static func date(_ s: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: s)
    }
}
