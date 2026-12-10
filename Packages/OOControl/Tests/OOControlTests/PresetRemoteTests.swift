import Foundation
@testable import OOControl
import os
import Testing

private let first = UUID(), second = UUID()
private let catalog = RemoteCatalog(banks: [[first, nil, second]],
                                    presets: [.init(id: first, name: "Sunset", isFavourite: true),
                                              .init(id: second, name: "Peak")],
                                    live: second)

private func request(_ text: String) -> RemoteHTTPRequest? {
    if case .complete(let request) = RemoteHTTPRequest.parse(Data(text.utf8)) { return request }
    return nil
}

@Test func parserWaitsForTheWholeRequestAndRejectsOversizedOnes() {
    #expect(RemoteHTTPRequest.parse(Data("GET / HTTP/1.1\r\nHost: x".utf8)) == .incomplete)
    let get = request("GET /api/presets?k=123456 HTTP/1.1\r\nHost: mac\r\n\r\n")
    #expect(get?.method == "GET" && get?.path == "/api/presets" && get?.query["k"] == "123456")
    let partial = "POST /api/load HTTP/1.1\r\nContent-Length: 36\r\n\r\n" + first.uuidString.prefix(10)
    #expect(RemoteHTTPRequest.parse(Data(partial.utf8)) == .incomplete)
    let post = request("POST /api/load HTTP/1.1\r\nContent-Length: 36\r\n\r\n" + first.uuidString)
    #expect(post?.body == Data(first.uuidString.utf8))
    #expect(RemoteHTTPRequest.parse(Data("POST / HTTP/1.1\r\nContent-Length: 99999\r\n\r\n".utf8)) == .invalid)
    #expect(RemoteHTTPRequest.parse(Data(String(repeating: "x", count: 9000).utf8)) == .invalid)
    #expect(RemoteHTTPRequest.parse(Data("NONSENSE\r\n\r\n".utf8)) == .invalid)
}

@Test func routerNeedsTheCodeAndOnlyLoadsSavedPresets() throws {
    let router = RemoteRouter(code: "123456")
    #expect(router.respond(to: try #require(request("GET / HTTP/1.1\r\n\r\n")), catalog: catalog).status == 200)
    #expect(router.respond(to: try #require(request("GET /api/presets HTTP/1.1\r\n\r\n")), catalog: catalog).status == 401)
    #expect(router.respond(to: try #require(request("GET /api/presets?k=654321 HTTP/1.1\r\n\r\n")),
                           catalog: catalog).status == 401)
    let list = router.respond(to: try #require(request("GET /api/presets?k=123456 HTTP/1.1\r\n\r\n")), catalog: catalog)
    #expect(list.status == 200)
    let json = try #require(try JSONSerialization.jsonObject(with: list.body) as? [String: Any])
    #expect(json["live"] as? String == second.uuidString)
    #expect((json["presets"] as? [[String: Any]])?.map { $0["name"] as? String } == ["Sunset", "Peak"])
    // No file paths leave the Mac.
    #expect(String(data: list.body, encoding: .utf8)?.contains("/Users") == false)

    let load = router.respond(to: try #require(request(
        "POST /api/load?k=123456 HTTP/1.1\r\nContent-Length: 36\r\n\r\n" + first.uuidString)), catalog: catalog)
    #expect(load.status == 200 && load.load == first)
    let unknown = router.respond(to: try #require(request(
        "POST /api/load?k=123456 HTTP/1.1\r\nContent-Length: 36\r\n\r\n" + UUID().uuidString)), catalog: catalog)
    #expect(unknown.status == 404 && unknown.load == nil)
    // Nothing else is reachable: no settings, no actions.
    #expect(router.respond(to: try #require(request("POST /api/blackout?k=123456 HTTP/1.1\r\n\r\n")),
                           catalog: catalog).status == 404)
}

@Test func serverAnswersOverTheNetworkAndReportsLoads() async throws {
    let loaded = OSAllocatedUnfairLock<[UUID]>(initialState: [])
    let ready = OSAllocatedUnfairLock<UInt16?>(initialState: nil)
    let server = PresetRemoteServer(code: "424242", onLoad: { id in loaded.withLock { $0.append(id) } },
                                    onState: { state in if case .ready(let port) = state { ready.withLock { $0 = port } } })
    server.update(catalog)
    server.start(port: 0)
    defer { server.stop() }
    var port: UInt16?
    for _ in 0..<50 where port == nil {
        try await Task.sleep(for: .milliseconds(50))
        port = ready.withLock { $0 }
    }
    let base = "http://127.0.0.1:\(try #require(port))"
    let (page, pageResponse) = try await URLSession.shared.data(from: try #require(URL(string: base + "/")))
    #expect((pageResponse as? HTTPURLResponse)?.statusCode == 200)
    #expect(String(data: page, encoding: .utf8)?.contains("On One") == true)

    var post = URLRequest(url: try #require(URL(string: base + "/api/load?k=424242")))
    post.httpMethod = "POST"
    post.httpBody = Data(first.uuidString.utf8)
    let (_, loadResponse) = try await URLSession.shared.data(for: post)
    #expect((loadResponse as? HTTPURLResponse)?.statusCode == 200)
    #expect(loaded.withLock { $0 } == [first])

    let (_, denied) = try await URLSession.shared.data(from: try #require(URL(string: base + "/api/presets?k=000000")))
    #expect((denied as? HTTPURLResponse)?.statusCode == 401)
}
