// deskflow-files — Mac agent
//
// Serves the files currently on the macOS pasteboard to the Windows receiver,
// on demand. Nothing crosses the network when you copy: the receiver asks for
// the files only when you press Ctrl+V in Windows Explorer.
//
// Security: mutual TLS. The agent presents its own certificate (the Windows
// receiver pins its SHA-256 fingerprint) and only accepts clients whose
// certificate fingerprint is listed in `trusted-clients`. A new client can be
// registered only during a pairing window opened on the Mac with `pair.sh`.
//
// Endpoints:
//   GET /status            -> clipboard change counter, seconds since last change, whether it holds files
//   GET /manifest          -> list of files (recursive) for the current clipboard, with a snapshot id
//   GET /file?id=N&i=K     -> raw bytes of entry K of snapshot N

import AppKit
import CryptoKit
import Foundation
import Network
import Security

// MARK: - Logging

let isoFormatter = ISO8601DateFormatter()

func log(_ message: String) {
    let line = "[\(isoFormatter.string(from: Date()))] \(message)\n"
    FileHandle.standardError.write(line.data(using: .utf8)!)
}

// MARK: - Config

struct Config {
    var port: UInt16 = 24801
    var maxTotalBytes: Int64 = 4 * 1024 * 1024 * 1024
    var identityPath = ""        // PKCS#12 with the agent's certificate and key
    var identityPassword = ""
    var dir = ""                 // folder holding trusted-clients and the pairing file

    var trustedClientsPath: String { dir + "/trusted-clients" }
    var pairingPath: String { dir + "/pairing-until" }

    static func load() -> Config {
        var path = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/deskflow-files/config.json").path
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--config"), i + 1 < args.count { path = args[i + 1] }

        guard let data = FileManager.default.contents(atPath: path),
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            log("config not found or invalid: \(path)")
            exit(2)
        }
        var cfg = Config()
        cfg.dir = (path as NSString).deletingLastPathComponent
        if let p = json["port"] as? Int, p > 0, p < 65536 { cfg.port = UInt16(p) }
        if let mb = json["maxTotalMB"] as? Int, mb > 0 { cfg.maxTotalBytes = Int64(mb) * 1024 * 1024 }
        cfg.identityPath = (json["identity"] as? String) ?? (cfg.dir + "/server.p12")
        cfg.identityPassword = (json["identityPassword"] as? String) ?? ""
        return cfg
    }
}

// MARK: - TLS

func sha256Hex(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}

func loadIdentity(_ cfg: Config) -> SecIdentity {
    guard let p12 = FileManager.default.contents(atPath: cfg.identityPath) else {
        log("identity not found: \(cfg.identityPath) (run install.sh)")
        exit(2)
    }
    var items: CFArray?
    let options: [String: Any] = [
        kSecImportExportPassphrase as String: cfg.identityPassword,
        kSecImportToMemoryOnly as String: true,
    ]
    let status = SecPKCS12Import(p12 as CFData, options as CFDictionary, &items)
    guard status == errSecSuccess,
          let first = (items as? [[String: Any]])?.first,
          let identity = first[kSecImportItemIdentity as String] else {
        log("cannot import identity \(cfg.identityPath): OSStatus \(status)")
        exit(2)
    }
    return identity as! SecIdentity
}

/// Decides, per TLS handshake, whether the client certificate is allowed in.
final class ClientGate {
    private let cfg: Config
    private let lock = NSLock()

    init(_ cfg: Config) { self.cfg = cfg }

    func trusted() -> Set<String> {
        guard let text = try? String(contentsOfFile: cfg.trustedClientsPath, encoding: .utf8) else { return [] }
        var result = Set<String>()
        for line in text.split(whereSeparator: \.isNewline) {
            let fp = line.split(separator: "#").first.map(String.init)?
                .trimmingCharacters(in: .whitespaces).lowercased().replacingOccurrences(of: ":", with: "") ?? ""
            if fp.count == 64 { result.insert(fp) }
        }
        return result
    }

    func allow(_ fingerprint: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        if trusted().contains(fingerprint) { return true }

        // Pairing window: the first unknown client is registered and the window closes.
        if let text = try? String(contentsOfFile: cfg.pairingPath, encoding: .utf8),
           let until = Double(text.trimmingCharacters(in: .whitespacesAndNewlines)),
           Date().timeIntervalSince1970 < until {
            let line = "\(fingerprint)  # paired \(isoFormatter.string(from: Date()))\n"
            if let handle = FileHandle(forWritingAtPath: cfg.trustedClientsPath) {
                handle.seekToEndOfFile()
                handle.write(line.data(using: .utf8)!)
                handle.closeFile()
            } else {
                FileManager.default.createFile(atPath: cfg.trustedClientsPath, contents: line.data(using: .utf8),
                                               attributes: [.posixPermissions: 0o600])
            }
            try? FileManager.default.removeItem(atPath: cfg.pairingPath)
            log("paired new client \(fingerprint); pairing window closed")
            return true
        }
        log("rejected client certificate \(fingerprint)")
        return false
    }
}

// MARK: - Clipboard

struct Entry {
    let rel: String      // path relative to the clipboard root, "/" separated
    let abs: String      // absolute path on this Mac
    let size: Int64
    let isDir: Bool
}

struct Snapshot {
    let id: Int
    let roots: [String]
    let entries: [Entry]
    let totalBytes: Int64
}

/// Lives on the main thread. Tracks pasteboard changes and builds file snapshots.
final class Clipboard {
    private(set) var changeCount: Int
    private var lastChangeUptime: TimeInterval
    private var snapshots: [Int: Snapshot] = [:]

    init() {
        changeCount = NSPasteboard.general.changeCount
        // Whatever is on the clipboard when the agent starts counts as "old".
        lastChangeUptime = ProcessInfo.processInfo.systemUptime - 365 * 24 * 3600
    }

    func poll() {
        let current = NSPasteboard.general.changeCount
        if current != changeCount {
            changeCount = current
            lastChangeUptime = ProcessInfo.processInfo.systemUptime
            snapshots = snapshots.filter { $0.key >= current - 1 }
        }
    }

    var secondsSinceChange: Double {
        ProcessInfo.processInfo.systemUptime - lastChangeUptime
    }

    /// Only looks at the declared types, it does not read the contents.
    var hasFiles: Bool {
        NSPasteboard.general.types?.contains(.fileURL) ?? false
    }

    func snapshot() -> Snapshot? {
        poll()
        if let cached = snapshots[changeCount] { return cached }

        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        guard let urls = NSPasteboard.general.readObjects(forClasses: [NSURL.self], options: options) as? [URL],
              !urls.isEmpty else { return nil }

        var roots: [String] = []
        var entries: [Entry] = []
        var total: Int64 = 0
        var usedNames = Set<String>()
        let fm = FileManager.default

        for url in urls {
            let src = url.standardizedFileURL
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: src.path, isDirectory: &isDir) else { continue }

            let rootName = uniqueName(src.lastPathComponent, used: &usedNames)
            roots.append(rootName)

            if !isDir.boolValue {
                let size = fileSize(src)
                entries.append(Entry(rel: rootName, abs: src.path, size: size, isDir: false))
                total += size
                continue
            }

            entries.append(Entry(rel: rootName, abs: src.path, size: 0, isDir: true))
            let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey]
            guard let walker = fm.enumerator(at: src, includingPropertiesForKeys: keys) else { continue }
            let basePath = src.path.hasSuffix("/") ? src.path : src.path + "/"

            for case let child as URL in walker {
                let values = try? child.resourceValues(forKeys: Set(keys))
                if values?.isSymbolicLink == true { continue }          // never follow links out of the tree
                if child.lastPathComponent == ".DS_Store" { continue }
                let childPath = child.standardizedFileURL.path
                guard childPath.hasPrefix(basePath) else { continue }
                let rel = rootName + "/" + String(childPath.dropFirst(basePath.count))
                if values?.isDirectory == true {
                    entries.append(Entry(rel: rel, abs: childPath, size: 0, isDir: true))
                } else {
                    let size = Int64(values?.fileSize ?? 0)
                    entries.append(Entry(rel: rel, abs: childPath, size: size, isDir: false))
                    total += size
                }
            }
        }

        guard !entries.isEmpty else { return nil }
        let snap = Snapshot(id: changeCount, roots: roots, entries: entries, totalBytes: total)
        snapshots[changeCount] = snap
        return snap
    }

    func snapshot(id: Int) -> Snapshot? { snapshots[id] }

    private func fileSize(_ url: URL) -> Int64 {
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        return (attrs?[.size] as? NSNumber)?.int64Value ?? 0
    }

    private func uniqueName(_ name: String, used: inout Set<String>) -> String {
        var candidate = name
        var n = 2
        while used.contains(candidate.lowercased()) {
            let ext = (name as NSString).pathExtension
            let stem = (name as NSString).deletingPathExtension
            candidate = ext.isEmpty ? "\(stem) (\(n))" : "\(stem) (\(n)).\(ext)"
            n += 1
        }
        used.insert(candidate.lowercased())
        return candidate
    }
}

// MARK: - HTTP

struct Request {
    let method: String
    let path: String
    let query: [String: String]
    let headers: [String: String]
}

func parseRequest(_ head: Data) -> Request? {
    guard let text = String(data: head, encoding: .utf8) else { return nil }
    let lines = text.components(separatedBy: "\r\n")
    let parts = lines.first?.split(separator: " ") ?? []
    guard parts.count >= 2 else { return nil }

    var headers: [String: String] = [:]
    for line in lines.dropFirst() {
        guard let colon = line.firstIndex(of: ":") else { continue }
        let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
        let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        headers[key] = value
    }

    let comps = URLComponents(string: String(parts[1]))
    var query: [String: String] = [:]
    for item in comps?.queryItems ?? [] { query[item.name] = item.value ?? "" }
    return Request(method: String(parts[0]), path: comps?.path ?? "/", query: query, headers: headers)
}

final class Connection {
    private let conn: NWConnection
    private let queue: DispatchQueue
    private let server: Server
    private var buffer = Data()
    private static let headerEnd = Data("\r\n\r\n".utf8)
    private static let chunkSize = 1024 * 1024

    init(_ conn: NWConnection, queue: DispatchQueue, server: Server) {
        self.conn = conn
        self.queue = queue
        self.server = server
    }

    func start() {
        conn.start(queue: queue)
        receive()
    }

    private func receive() {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, done, error in
            if let data = data { self.buffer.append(data) }
            if let range = self.buffer.range(of: Connection.headerEnd) {
                self.handle(self.buffer.subdata(in: 0..<range.lowerBound))
                return
            }
            if self.buffer.count > 16384 || done || error != nil {
                self.conn.cancel()
                return
            }
            self.receive()
        }
    }

    private func handle(_ head: Data) {
        guard let req = parseRequest(head), req.method == "GET" else {
            return respond(400, json: ["error": "bad request"])
        }
        switch req.path {
        case "/status":
            let body: [String: Any] = DispatchQueue.main.sync {
                let cb = server.clipboard
                cb.poll()
                return [
                    "changeCount": cb.changeCount,
                    "secondsSinceChange": cb.secondsSinceChange,
                    "hasFiles": cb.hasFiles,
                ]
            }
            respond(200, json: body)

        case "/manifest":
            let snap: Snapshot? = DispatchQueue.main.sync { server.clipboard.snapshot() }
            guard let snap = snap else { return respond(404, json: ["error": "no files on clipboard"]) }
            if snap.totalBytes > server.config.maxTotalBytes {
                return respond(413, json: ["error": "too large", "totalBytes": snap.totalBytes])
            }
            log("manifest \(snap.id): \(snap.roots.count) item(s), \(snap.entries.count) entr(ies), \(snap.totalBytes) bytes")
            respond(200, json: [
                "id": snap.id,
                "roots": snap.roots,
                "totalBytes": snap.totalBytes,
                "entries": snap.entries.map { ["path": $0.rel, "size": $0.size, "dir": $0.isDir] },
            ])

        case "/file":
            guard let id = Int(req.query["id"] ?? ""), let index = Int(req.query["i"] ?? "") else {
                return respond(400, json: ["error": "missing id or i"])
            }
            let snap: Snapshot? = DispatchQueue.main.sync { server.clipboard.snapshot(id: id) }
            guard let snap = snap, index >= 0, index < snap.entries.count, !snap.entries[index].isDir else {
                return respond(404, json: ["error": "not found"])
            }
            sendFile(snap.entries[index].abs)

        default:
            respond(404, json: ["error": "not found"])
        }
    }

    private func respond(_ status: Int, json: [String: Any]) {
        let body = (try? JSONSerialization.data(withJSONObject: json)) ?? Data()
        sendHead(status, contentType: "application/json", length: Int64(body.count))
        conn.send(content: body, completion: .contentProcessed { _ in self.conn.cancel() })
    }

    private func sendHead(_ status: Int, contentType: String, length: Int64) {
        let reason = [200: "OK", 400: "Bad Request", 404: "Not Found",
                      413: "Payload Too Large", 500: "Internal Server Error"][status] ?? "Error"
        let head = "HTTP/1.1 \(status) \(reason)\r\nContent-Type: \(contentType)\r\n" +
                   "Content-Length: \(length)\r\nConnection: close\r\n\r\n"
        conn.send(content: Data(head.utf8), completion: .contentProcessed { _ in })
    }

    private func sendFile(_ path: String) {
        guard let handle = FileHandle(forReadingAtPath: path) else {
            return respond(500, json: ["error": "cannot open file"])
        }
        let size = (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? NSNumber)??.int64Value ?? 0
        sendHead(200, contentType: "application/octet-stream", length: size)
        sendChunk(handle)
    }

    private func sendChunk(_ handle: FileHandle) {
        let data = handle.readData(ofLength: Connection.chunkSize)
        if data.isEmpty {
            handle.closeFile()
            conn.send(content: nil, contentContext: .finalMessage, isComplete: true,
                      completion: .contentProcessed { _ in self.conn.cancel() })
            return
        }
        conn.send(content: data, completion: .contentProcessed { error in
            if error != nil {
                handle.closeFile()
                self.conn.cancel()
                return
            }
            self.sendChunk(handle)
        })
    }
}

final class Server {
    let config: Config
    let clipboard: Clipboard
    private let queue = DispatchQueue(label: "deskflow-files.server", attributes: .concurrent)
    private var listener: NWListener?

    init(config: Config, clipboard: Clipboard) {
        self.config = config
        self.clipboard = clipboard
    }

    func start() throws {
        let tls = NWProtocolTLS.Options()
        let sec = tls.securityProtocolOptions
        sec_protocol_options_set_local_identity(sec, sec_identity_create(loadIdentity(config))!)
        sec_protocol_options_set_min_tls_protocol_version(sec, .TLSv12)
        sec_protocol_options_set_peer_authentication_required(sec, true)
        let gate = ClientGate(config)
        sec_protocol_options_set_verify_block(sec, { _, trust, complete in
            let secTrust = sec_trust_copy_ref(trust).takeRetainedValue()
            guard let chain = SecTrustCopyCertificateChain(secTrust) as? [SecCertificate], let leaf = chain.first else {
                return complete(false)
            }
            let fp = sha256Hex(SecCertificateCopyData(leaf) as Data)
            complete(gate.allow(fp))
        }, queue)

        let params = NWParameters(tls: tls, tcp: NWProtocolTCP.Options())
        let listener = try NWListener(using: params, on: NWEndpoint.Port(rawValue: config.port)!)
        listener.newConnectionHandler = { conn in
            let connQueue = DispatchQueue(label: "deskflow-files.conn")
            Connection(conn, queue: connQueue, server: self).start()
        }
        listener.stateUpdateHandler = { state in
            switch state {
            case .ready: log("listening on port \(self.config.port) (mutual TLS)")
            case .failed(let error): log("listener failed: \(error)"); exit(1)
            default: break
            }
        }
        listener.start(queue: queue)
        self.listener = listener
    }
}

// MARK: - Main

let config = Config.load()
let clipboard = Clipboard()
let server = Server(config: config, clipboard: clipboard)

Timer.scheduledTimer(withTimeInterval: 0.3, repeats: true) { _ in clipboard.poll() }

do {
    try server.start()
} catch {
    log("cannot start server: \(error)")
    exit(1)
}

RunLoop.main.run()
