import CryptoKit
import Foundation

/// A voice note uploaded while it is recorded (Android `StreamingUpload`, cordice-server/docs/rpc.md §9
/// «Потоковая загрузка», like Telegram's `file_total_parts = -1`): `initUpload(streaming = true,
/// size = 0)`, full 512 KiB parts as the recording grows, and on `finish` the rest, the short tail
/// with its length (`PartChecksum.size`) and `completeUpload(size)`. Retries and resume are the
/// `Uploader`'s (`getUploadStatus.stored`).
///
/// The recorder writes an MP4 (m4a), and an MP4 writer rewrites the start of the file when it stops
/// (the moov box, the mdat size). So part 0 waits for `finish` (Telegram's clients hold back the
/// first part too), and `finish` hashes every part sent meanwhile again from the final file: if one
/// changed, the stream is dropped and `finish` returns nil — the caller uploads the file the usual
/// way. So does a recording too short to have sent anything (the usual upload can deduplicate it).
public actor StreamingUpload {
    private let uploader: Uploader
    private let client: RpcClient
    private let conversationID: Int64
    private let file: URL
    private let contentType: String
    private let filename: String?

    private var fileID: Int64 = 0
    /// Parts stored while recording, with the digest they were sent with.
    private var sent: [Int: Data] = [:]
    private var broken = false
    private var closed = false
    private var poller: Task<Void, Never>?

    init(uploader: Uploader, client: RpcClient, conversationID: Int64, file: URL, contentType: String, filename: String?) {
        self.uploader = uploader
        self.client = client
        self.conversationID = conversationID
        self.file = file
        self.contentType = contentType
        self.filename = filename
    }

    /// Starts looking at the file once a second (`Uploader.stream` calls it).
    func begin() {
        guard !closed, poller == nil else { return }
        poller = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                if Task.isCancelled { return }
                await self?.pump()
            }
        }
    }

    /// Sends the full parts recorded since the last look (not part 0: see above). A part that does
    /// not get through now goes again with `finish`.
    private func pump() async {
        guard !closed, !broken, let handle = try? FileHandle(forReadingFrom: file) else { return }
        defer { try? handle.close() }
        guard let end = try? handle.seekToEnd() else { return }
        let size = Int64(end)
        let full = Int(size / Int64(Uploader.partSize))
        guard full > 1 else { return }
        for i in 1..<full where sent[i] == nil {
            if closed || broken || Task.isCancelled { return }
            do {
                if fileID == 0 { fileID = try await open() }
                let body = try Uploader.read(handle, part: i, size: size)
                let digest = Data(SHA256.hash(data: body))
                try await uploader.send(fileID: fileID, checksum: Uploader.checksum(i, digest, size: nil), body: body, contentType: contentType)
                sent[i] = digest
            } catch is CancellationError {
                return
            } catch UploadError.part(_, let code) {
                if code == 400 || code == 413 { broken = true }
                return
            } catch UploadError.badURL {
                broken = true
                return
            } catch let e as RpcError {
                // Refused (an old server, no rights, a bad part): the usual upload will do. No
                // connection: the next look tries again.
                if (400..<500).contains(Int(e.code)) && e.type != "FLOOD_WAIT" { broken = true }
                return
            } catch {
                return
            }
        }
    }

    private func open() async throws -> Int64 {
        var r = Cordice_V1_InitUploadRequest()
        r.conversationID = conversationID
        r.size = 0
        r.contentType = contentType
        if let filename { r.filename = filename }
        r.encrypted = false
        r.streaming = true
        return try await client.initUpload(r).fileID
    }

    /// The recording is final: sends part 0, what is left and the tail, completes. Returns the file
    /// id, or nil when the stream is of no use (nothing sent yet, a sent part changed, it broke) —
    /// then upload the file the usual way. Throws when the transfer itself failed (the usual upload
    /// may still work).
    public func finish(progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> Int64? {
        closed = true
        if let poller {
            poller.cancel()
            await poller.value // a part in flight ends (cancelled) before the file is looked at again
        }
        poller = nil
        guard !broken, fileID != 0 else { return nil }
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        let size = Int64(try handle.seekToEnd())
        guard size > 0 else { return nil }
        let part = Int64(Uploader.partSize)
        let count = Int((size + part - 1) / part)
        // Parts past the end (the file shrank): the stream no longer describes it.
        if sent.keys.contains(where: { $0 >= count }) { return nil }
        var checksums: [Cordice_V1_PartChecksum] = []
        checksums.reserveCapacity(count)
        for i in 0..<count {
            let body = try Uploader.read(handle, part: i, size: size)
            let digest = Data(SHA256.hash(data: body))
            if let was = sent[i], was != digest { return nil }
            checksums.append(Uploader.checksum(i, digest, size: body.count < Uploader.partSize ? body.count : nil))
        }
        try await uploader.transfer(
            fileID: fileID, count: count, sent: Set(sent.keys), checksums: checksums, handle: handle, size: size,
            finalSize: size, contentType: contentType, progress: progress
        )
        progress(1)
        return fileID
    }

    /// Drops the stream (the recording was thrown away, trimmed or joined anew); the server forgets
    /// it within a day.
    public nonisolated func cancel() {
        Task { await self.close() }
    }

    private func close() {
        closed = true
        poller?.cancel()
        poller = nil
    }
}
