import CordiceKit
import Darwin
import Foundation
import MetricKit
import OSLog
import UIKit

// Automatic crash reports (cordice-docs/crowd-testing.md), to our own server only. Three sources:
// an Objective-C exception (NSSetUncaughtExceptionHandler) and a fatal signal (SIGSEGV, SIGABRT…)
// are written to a file while the app dies and sent on the next start; MetricKit hands over the
// system's crash and hang diagnostics (iOS delivers them on a later launch). What is sent: the
// stack, version and build, iOS version, device model, time, breadcrumbs (screens, no text) and a
// random install id — no account, no messages.

/// Breadcrumbs and the app's recent log for problem and crash reports.
enum AppLog {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var crumbs: [String] = []

    /// `screen:chat`, `call:start`. Long numbers (ids) are dropped.
    static func crumb(_ c: String) {
        let clean = String(c.replacingOccurrences(of: #"\d{4,}"#, with: ":id", options: .regularExpression).prefix(200))
        lock.lock(); defer { lock.unlock() }
        if crumbs.last == clean { return }
        crumbs.append(clean)
        if crumbs.count > 20 { crumbs.removeFirst(crumbs.count - 20) }
    }

    static func breadcrumbs() -> [String] {
        lock.lock(); defer { lock.unlock() }
        return crumbs
    }

    /// The last lines of this process's log (the last 10 minutes), masked; empty if unreadable.
    static func tail(_ lines: Int = 200) -> String {
        guard let store = try? OSLogStore(scope: .currentProcessIdentifier) else { return "" }
        let since = store.position(date: Date().addingTimeInterval(-600))
        guard let entries = try? store.getEntries(at: since) else { return "" }
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        var out: [String] = []
        for case let e as OSLogEntryLog in entries {
            out.append("\(f.string(from: e.date)) \(e.category.isEmpty ? e.subsystem : e.category): \(e.composedMessage)")
            if out.count > lines * 4 { out.removeFirst(out.count - lines) }
        }
        return out.suffix(lines).map { CrowdMask.line(String($0.prefix(1000))) }.joined(separator: "\n")
    }
}

final class CrashReporter: NSObject, MXMetricManagerSubscriber {
    static let shared = CrashReporter()

    private static var dir: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("crashes", isDirectory: true)
    }

    /// A random id of this install (not the account): counts phones affected, limits a crash loop.
    static var installID: String {
        let key = "cordice.installID"
        if let id = UserDefaults.standard.string(forKey: key) { return id }
        let id = UUID().uuidString
        UserDefaults.standard.set(id, forKey: key)
        return id
    }

    static var appVersion: String { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0" }
    static var build: String { Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "0" }
    static var model: String {
        var info = utsname()
        uname(&info)
        return withUnsafeBytes(of: &info.machine) { String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self) }
    }
    static var os: String { "iOS \(ProcessInfo.processInfo.operatingSystemVersionString)" }

    /// At launch, before anything else can crash.
    func install() {
        try? FileManager.default.createDirectory(at: Self.dir, withIntermediateDirectories: true)
        _ = Self.installID
        // The context a signal handler may not compute itself.
        Self.writeContext()
        NSSetUncaughtExceptionHandler { e in
            // abort() follows: the SIGABRT handler must not write the same crash again.
            exceptionSaved = 1
            CrashReporter.save(CrashReporter.report(
                kind: "crash",
                exception: e.name.rawValue,
                message: e.reason,
                stack: e.callStackSymbols.joined(separator: "\n")
            ))
        }
        // What a signal left last time becomes a report now, before the file is opened again.
        Self.collectSignalFile()
        installSignalHandlers(path: Self.dir.appendingPathComponent("signal.txt").path)
        MXMetricManager.shared.add(self)
    }

    static func report(kind: String, exception: String, message: String?, stack: String, at: Date = Date()) -> [String: Any] {
        var r: [String: Any] = [
            "platform": "ios",
            "kind": kind,
            "exception": String(exception.prefix(256)),
            "stack": CrowdMask.text(String(stack.prefix(60_000))),
            "app_version": appVersion,
            "build": build,
            "os": os,
            "device": model,
            "install_id": installID,
            "breadcrumbs": AppLog.breadcrumbs(),
            "occurred_at": ISO8601DateFormatter().string(from: at),
        ]
        if let message, !message.isEmpty { r["message"] = CrowdMask.line(String(message.prefix(1000))) }
        return r
    }

    static func save(_ report: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: report) else { return }
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil))?.filter { $0.pathExtension == "json" }.sorted { $0.lastPathComponent < $1.lastPathComponent } ?? []
        for old in files.dropLast(9) { try? FileManager.default.removeItem(at: old) }
        try? data.write(to: dir.appendingPathComponent("\(Int(Date().timeIntervalSince1970 * 1000)).json"))
    }

    /// Version, build, device for the signal file (the handler only writes the frames).
    private static func writeContext() {
        let ctx = ["app_version": appVersion, "build": build, "os": os, "device": model]
        if let data = try? JSONSerialization.data(withJSONObject: ctx) {
            try? data.write(to: dir.appendingPathComponent("context.json"))
        }
    }

    // MARK: sending

    /// On start, in the background: what the last runs left.
    func sendPending(rpcURL: URL) {
        #if DEBUG
        if DemoMode.isOn { return } // reports from the sample account go nowhere
        #endif
        Task.detached(priority: .utility) {
            let rest = RestClient(rpcURL: rpcURL)
            let files = (try? FileManager.default.contentsOfDirectory(at: Self.dir, includingPropertiesForKeys: [.contentModificationDateKey]))?
                .filter { $0.pathExtension == "json" && $0.lastPathComponent != "context.json" }
                .sorted { $0.lastPathComponent < $1.lastPathComponent } ?? []
            for f in files {
                guard let body = try? Data(contentsOf: f) else { continue }
                let code = (try? await rest.crashReport(body)) ?? 0
                if (200..<300).contains(code) || ((400..<500).contains(code) && code != 429) {
                    try? FileManager.default.removeItem(at: f)
                } else {
                    break // no network or limited: next start
                }
            }
        }
    }

    /// The signal handler's raw frames → a report like the others.
    private static func collectSignalFile() {
        let url = dir.appendingPathComponent("signal.txt")
        guard let raw = try? String(contentsOf: url, encoding: .utf8), !raw.isEmpty else { return }
        try? FileManager.default.removeItem(at: url)
        var lines = raw.split(separator: "\n").map(String.init)
        let head = lines.isEmpty ? "signal" : lines.removeFirst()
        let name = head.replacingOccurrences(of: "signal ", with: "")
        save(report(kind: "crash", exception: name, message: nil, stack: lines.joined(separator: "\n")))
    }

    // MARK: MetricKit

    func didReceive(_ payloads: [MXDiagnosticPayload]) {
        for p in payloads {
            for d in p.crashDiagnostics ?? [] {
                let exception = [d.exceptionType.map { "EXC \($0)" }, d.signal.map { "signal \($0)" }].compactMap { $0 }.joined(separator: " · ")
                Self.save(Self.report(
                    kind: "diagnostic",
                    exception: exception.isEmpty ? "MetricKit crash" : exception,
                    message: d.terminationReason ?? d.virtualMemoryRegionInfo,
                    stack: Self.frames(d.callStackTree),
                    at: p.timeStampEnd
                ))
            }
            for d in p.hangDiagnostics ?? [] {
                Self.save(Self.report(
                    kind: "hang",
                    exception: "Hang",
                    message: "\(Int(d.hangDuration.converted(to: .seconds).value)) с",
                    stack: Self.frames(d.callStackTree),
                    at: p.timeStampEnd
                ))
            }
        }
        sendPending(rpcURL: AppSettings.serverURL)
    }

    /// The crashed (or main) thread of a MetricKit call stack tree as text lines:
    /// `0  Cordice  Cordice@0x1a2b3c` (unsymbolicated: binary and offset).
    static func frames(_ tree: MXCallStackTree) -> String {
        guard let json = try? JSONSerialization.jsonObject(with: tree.jsonRepresentation()) as? [String: Any],
              let stacks = json["callStacks"] as? [[String: Any]] else { return "" }
        let stack = stacks.first { ($0["threadAttributed"] as? Bool) == true } ?? stacks.first ?? [:]
        var out: [String] = []
        var frame = (stack["callStackRootFrames"] as? [[String: Any]])?.first
        while let f = frame, out.count < 64 {
            let binary = f["binaryName"] as? String ?? "?"
            let offset = (f["offsetIntoBinaryTextSegment"] as? NSNumber)?.uint64Value ?? 0
            out.append("\(out.count)  \(binary)  \(binary)@0x\(String(offset, radix: 16))")
            frame = (f["subFrames"] as? [[String: Any]])?.first
        }
        return out.joined(separator: "\n")
    }
}

// MARK: - Signal handler (async-signal-safe: only write, backtrace, signal, raise)

nonisolated(unsafe) private var signalFD: Int32 = -1
nonisolated(unsafe) private var exceptionSaved: Int32 = 0
/// Allocated up front: malloc is not allowed in a signal handler.
nonisolated(unsafe) private var frameBuffer: UnsafeMutablePointer<UnsafeMutableRawPointer?>?
private let fatalSignals: [Int32] = [SIGABRT, SIGSEGV, SIGBUS, SIGILL, SIGFPE, SIGTRAP]

private func installSignalHandlers(path: String) {
    // Opened now: open() in a handler is not allowed. Emptied on every start (the last one was collected).
    signalFD = open(path, O_WRONLY | O_CREAT | O_TRUNC, 0o644)
    guard signalFD >= 0 else { return }
    frameBuffer = UnsafeMutablePointer<UnsafeMutableRawPointer?>.allocate(capacity: 64)
    for sig in fatalSignals {
        var action = sigaction()
        action.__sigaction_u.__sa_handler = { sig in
            let fd = signalFD
            if fd >= 0, exceptionSaved == 0, let frames = frameBuffer {
                let name: StaticString
                switch sig {
                case SIGABRT: name = "signal SIGABRT\n"
                case SIGSEGV: name = "signal SIGSEGV\n"
                case SIGBUS: name = "signal SIGBUS\n"
                case SIGILL: name = "signal SIGILL\n"
                case SIGFPE: name = "signal SIGFPE\n"
                default: name = "signal SIGTRAP\n"
                }
                _ = write(fd, name.utf8Start, name.utf8CodeUnitCount)
                let n = backtrace(frames, 64)
                backtrace_symbols_fd(frames, n, fd)
            }
            // The system's own handling (and the crash log) as if we were not here.
            signal(sig, SIG_DFL)
            raise(sig)
        }
        sigemptyset(&action.sa_mask)
        sigaction(sig, &action, nil)
    }
}
