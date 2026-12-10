import Foundation
import Network
import os

/// What the phone/iPad remote may show: saved presets only, grouped as on the pads.
public struct RemoteCatalog: Sendable, Equatable {
    public struct Preset: Sendable, Equatable {
        public var id: UUID
        public var name: String
        public var isFavourite: Bool
        public var energy: Int?
        /// PNG on disk; read by the server, never sent as a path.
        public var thumbnail: URL?

        public init(id: UUID, name: String, isFavourite: Bool = false, energy: Int? = nil, thumbnail: URL? = nil) {
            self.id = id
            self.name = name
            self.isFavourite = isFavourite
            self.energy = energy
            self.thumbnail = thumbnail
        }
    }

    /// `banks[b][p]` is the preset on pad p+1 of bank b+1, or nil.
    public var banks: [[UUID?]]
    public var presets: [Preset]
    /// The preset on screen now, if it is a saved one.
    public var live: UUID?
    /// True when a tap goes straight to the screen, false when it goes to Preview.
    public var goesLive: Bool

    public init(banks: [[UUID?]] = [], presets: [Preset] = [], live: UUID? = nil, goesLive: Bool = true) {
        self.banks = banks
        self.presets = presets
        self.live = live
        self.goesLive = goesLive
    }

    func json() -> Data {
        struct Item: Encodable { let id: String, name: String, fav: Bool, energy: Int?, thumb: Bool }
        struct Body: Encodable { let banks: [[String?]], presets: [Item], live: String?, goesLive: Bool }
        let body = Body(banks: banks.map { $0.map { $0?.uuidString } },
                        presets: presets.map { Item(id: $0.id.uuidString, name: $0.name, fav: $0.isFavourite,
                                                    energy: $0.energy, thumb: $0.thumbnail != nil) },
                        live: live?.uuidString, goesLive: goesLive)
        return (try? JSONEncoder().encode(body)) ?? Data("{}".utf8)
    }
}

/// A minimal HTTP/1.1 request: enough for the remote's GET and POST calls. Pure, so it is unit tested.
public struct RemoteHTTPRequest: Equatable, Sendable {
    public let method: String
    public let path: String
    public let query: [String: String]
    public let body: Data

    public static let maximumHeader = 8 * 1024
    public static let maximumBody = 1024

    public enum Parse: Equatable, Sendable {
        case incomplete
        case invalid
        case complete(RemoteHTTPRequest)
    }

    public static func parse(_ data: Data) -> Parse {
        let separator = Data("\r\n\r\n".utf8)
        guard let end = data.range(of: separator) else {
            return data.count > maximumHeader ? .invalid : .incomplete
        }
        guard end.lowerBound <= maximumHeader,
              let head = String(data: data[data.startIndex..<end.lowerBound], encoding: .utf8) else { return .invalid }
        let lines = head.components(separatedBy: "\r\n")
        let parts = lines[0].split(separator: " ")
        guard parts.count == 3, parts[2].hasPrefix("HTTP/1."), let target = URLComponents(string: String(parts[1])) else {
            return .invalid
        }
        var length = 0
        for line in lines.dropFirst() {
            let pair = line.split(separator: ":", maxSplits: 1)
            guard pair.count == 2 else { continue }
            if pair[0].trimmingCharacters(in: .whitespaces).lowercased() == "content-length" {
                guard let value = Int(pair[1].trimmingCharacters(in: .whitespaces)), value >= 0 else { return .invalid }
                length = value
            }
        }
        guard length <= maximumBody else { return .invalid }
        let bodyStart = end.upperBound
        guard data.count - (bodyStart - data.startIndex) >= length else { return .incomplete }
        var query: [String: String] = [:]
        for item in target.queryItems ?? [] { query[item.name] = item.value ?? "" }
        let body = data[bodyStart..<(bodyStart + length)]
        return .complete(RemoteHTTPRequest(method: String(parts[0]), path: target.path.isEmpty ? "/" : target.path,
                                           query: query, body: Data(body)))
    }
}

/// Decides each remote request against the catalog. Pure apart from reading thumbnail files.
public struct RemoteRouter: Sendable {
    public struct Response: Equatable, Sendable {
        public var status: Int
        public var contentType: String
        public var body: Data
        /// The preset to load, for a successful load request.
        public var load: UUID?
    }

    public let code: String

    public init(code: String) { self.code = code }

    public func respond(to request: RemoteHTTPRequest, catalog: RemoteCatalog) -> Response {
        func text(_ status: Int, _ message: String) -> Response {
            Response(status: status, contentType: "text/plain; charset=utf-8", body: Data(message.utf8))
        }
        if request.method == "GET", request.path == "/" || request.path == "/index.html" {
            return Response(status: 200, contentType: "text/html; charset=utf-8", body: Data(RemotePage.html.utf8))
        }
        guard request.path.hasPrefix("/api/") else { return text(404, "Not found") }
        guard let given = request.query["k"], Self.constantTimeEqual(given, code) else {
            return text(401, "Wrong code")
        }
        switch (request.method, request.path) {
        case ("GET", "/api/presets"):
            return Response(status: 200, contentType: "application/json", body: catalog.json())
        case ("GET", let path) where path.hasPrefix("/api/thumb/"):
            guard let id = UUID(uuidString: String(path.dropFirst("/api/thumb/".count))),
                  let url = catalog.presets.first(where: { $0.id == id })?.thumbnail,
                  let data = try? Data(contentsOf: url) else { return text(404, "No picture") }
            return Response(status: 200, contentType: "image/png", body: data)
        case ("POST", "/api/load"):
            let field = String(data: request.body, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let field, let id = UUID(uuidString: field),
                  catalog.presets.contains(where: { $0.id == id }) else { return text(404, "No such preset") }
            var response = text(200, "OK")
            response.load = id
            return response
        default:
            return text(404, "Not found")
        }
    }

    static func constantTimeEqual(_ a: String, _ b: String) -> Bool {
        let x = Array(a.utf8), y = Array(b.utf8)
        guard x.count == y.count else { return false }
        return zip(x, y).reduce(0) { $0 | ($1.0 ^ $1.1) } == 0
    }
}

/// Serves the preset remote on the local network. Off unless started. Runs on its own queue;
/// `onLoad` is called there, so hop to the main actor before touching the show.
public final class PresetRemoteServer: @unchecked Sendable {
    public enum State: Equatable, Sendable {
        case stopped
        case starting
        case ready(port: UInt16)
        case failed(String)
    }

    public static let preferredPort: UInt16 = 8787

    private let queue = DispatchQueue(label: "com.onone.visuals.remote", qos: .userInitiated)
    private let catalog = OSAllocatedUnfairLock(initialState: RemoteCatalog())
    private let router: RemoteRouter
    private let onLoad: @Sendable (UUID) -> Void
    private let onState: @Sendable (State) -> Void
    private var listener: NWListener?
    private var failures: [Date] = []
    private var lockedUntil: Date?

    public init(code: String, onLoad: @escaping @Sendable (UUID) -> Void,
                onState: @escaping @Sendable (State) -> Void) {
        router = RemoteRouter(code: code)
        self.onLoad = onLoad
        self.onState = onState
    }

    public func update(_ catalog: RemoteCatalog) {
        self.catalog.withLock { if $0 != catalog { $0 = catalog } }
    }

    public func start(port: UInt16 = PresetRemoteServer.preferredPort) {
        queue.async { [self] in
            guard listener == nil else { return }
            onState(.starting)
            do {
                let parameters = NWParameters.tcp
                parameters.allowLocalEndpointReuse = true
                // Never over a cellular or other paid link; this is for the venue's own network.
                parameters.prohibitExpensivePaths = true
                let listener = try NWListener(using: parameters, on: NWEndpoint.Port(rawValue: port) ?? .any)
                listener.newConnectionHandler = { @Sendable [weak self] connection in self?.accept(connection) }
                listener.stateUpdateHandler = { @Sendable [weak self] state in self?.listenerChanged(state, port: port) }
                self.listener = listener
                listener.start(queue: queue)
            } catch {
                onState(.failed(error.localizedDescription))
            }
        }
    }

    public func stop() {
        queue.async { [self] in
            listener?.cancel()
            listener = nil
            onState(.stopped)
        }
    }

    private func listenerChanged(_ state: NWListener.State, port: UInt16) {
        switch state {
        case .ready:
            onState(.ready(port: listener?.port?.rawValue ?? port))
        case .failed(let error):
            listener?.cancel()
            listener = nil
            if port == Self.preferredPort, case .posix(let code) = error, code == .EADDRINUSE {
                // Another app holds the usual port: take any free one.
                start(port: 0)
            } else {
                onState(.failed(error.localizedDescription))
            }
        default:
            break
        }
    }

    private func accept(_ connection: NWConnection) {
        connection.start(queue: queue)
        // A slow or silent client is dropped rather than held open.
        queue.asyncAfter(deadline: .now() + 10) { [weak connection] in connection?.cancel() }
        receive(on: connection, buffer: Data())
    }

    private func receive(on connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16 * 1024) {
            @Sendable [weak self] data, _, complete, error in
            guard let self else { return connection.cancel() }
            var buffer = buffer
            if let data { buffer.append(data) }
            switch RemoteHTTPRequest.parse(buffer) {
            case .incomplete:
                if complete || error != nil { connection.cancel() } else { self.receive(on: connection, buffer: buffer) }
            case .invalid:
                self.send(RemoteRouter.Response(status: 400, contentType: "text/plain", body: Data("Bad request".utf8)),
                          on: connection)
            case .complete(let request):
                self.send(self.handle(request), on: connection)
            }
        }
    }

    private func handle(_ request: RemoteHTTPRequest) -> RemoteRouter.Response {
        let now = Date()
        if let lockedUntil, lockedUntil > now, request.path.hasPrefix("/api/") {
            return RemoteRouter.Response(status: 429, contentType: "text/plain",
                                         body: Data("Too many wrong codes. Wait a minute.".utf8))
        }
        let response = router.respond(to: request, catalog: catalog.withLock { $0 })
        if response.status == 401 {
            failures = failures.filter { now.timeIntervalSince($0) < 60 } + [now]
            if failures.count >= 10 {
                lockedUntil = now.addingTimeInterval(60)
                failures.removeAll()
            }
        }
        if let id = response.load { onLoad(id) }
        return response
    }

    private func send(_ response: RemoteRouter.Response, on connection: NWConnection) {
        let reason = [200: "OK", 400: "Bad Request", 401: "Unauthorized", 404: "Not Found",
                      429: "Too Many Requests"][response.status] ?? "Error"
        var head = "HTTP/1.1 \(response.status) \(reason)\r\n"
        head += "Content-Type: \(response.contentType)\r\nContent-Length: \(response.body.count)\r\n"
        head += "Cache-Control: no-store\r\nConnection: close\r\n\r\n"
        connection.send(content: Data(head.utf8) + response.body, completion: .contentProcessed { @Sendable _ in
            connection.cancel()
        })
    }

    /// This Mac's IPv4 addresses on Wi-Fi and Ethernet, for the address shown to the phone.
    public static func localAddresses() -> [String] {
        var result: [String] = []
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return [] }
        defer { freeifaddrs(list) }
        for pointer in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let entry = pointer.pointee
            guard let address = entry.ifa_addr, address.pointee.sa_family == UInt8(AF_INET),
                  entry.ifa_flags & UInt32(IFF_UP) != 0, entry.ifa_flags & UInt32(IFF_LOOPBACK) == 0 else { continue }
            let name = String(cString: entry.ifa_name)
            guard name.hasPrefix("en") || name.hasPrefix("bridge") else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count), nil, 0,
                           NI_NUMERICHOST) == 0 {
                result.append(String(decoding: host.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self))
            }
        }
        return result
    }

    /// A fresh 6-digit code.
    public static func newCode() -> String {
        String(format: "%06d", Int.random(in: 0..<1_000_000))
    }
}
