import Foundation
import Testing
@testable import OOSerato

@Test func readsCompleteRowsAroundUnknownAndPartialChunks() throws {
    let url = try #require(Bundle.module.url(forResource: "01", withExtension: "session", subdirectory: "Fixtures"))
    let drive = URL(fileURLWithPath: "/Volumes/Booth")
    let data = try Data(contentsOf: url)
    let entries = SessionHistoryReader().readEntries(from: data, volume: drive)
    #expect(entries.map(\.row) == [10, 11])
    #expect(entries[0].track == SeratoTrack(deck: .a, title: "Glühen", artist: "Amara",
        album: "After Hours", genre: "Techno", bpm: 124, key: "Am", comment: "#vis:sunset",
        grouping: "Late Night", file: URL(fileURLWithPath: "/Music/Glühen.mp3"),
        startedAt: Date(timeIntervalSince1970: 1_755_000_000)))
    #expect(entries[1].track.deck == .b)
    #expect(entries[1].track.file?.path == "/Volumes/Booth/Music/Signal.m4a")
    #expect(try SessionHistoryReader().readTracks(from: data).count == 2)
}

@Test func tailerFollowsWritesAndRolloverAcrossRoots() throws {
    let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: base) }
    let roots = ["internal", "external"].map { base.appendingPathComponent($0) }
    let folders = roots.map { $0.appendingPathComponent("History/Sessions") }
    for folder in folders {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
    let partial = try #require(Bundle.module.url(forResource: "01", withExtension: "session", subdirectory: "Fixtures"))
    let complete = try #require(Bundle.module.url(forResource: "02", withExtension: "session", subdirectory: "Fixtures"))
    let session = folders[0].appendingPathComponent("1.session")
    try Data(contentsOf: partial).write(to: session)
    var tailer = SessionTailer(roots: roots)
    #expect(tailer.poll().map(\.entry.row) == [10, 11])
    #expect(tailer.poll().isEmpty)

    try Data(contentsOf: complete).write(to: session)
    #expect(tailer.poll().map(\.entry.row) == [12])

    let rollover = folders[1].appendingPathComponent("2.session")
    try Data(contentsOf: complete).write(to: rollover)
    try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(1)], ofItemAtPath: rollover.path)
    let updates = tailer.poll()
    #expect(updates.map(\.entry.row) == [10, 11, 12])
    #expect(updates.map(\.file.lastPathComponent) == ["2.session", "2.session", "2.session"])
    #expect(updates.last?.entry.track.deck == nil)
}

@Test func processDetectionRequiresTheSeratoPrefixAndProName() {
    #expect(SeratoProcess.matches(bundleID: "com.serato.seratodj", processName: "Serato DJ Pro"))
    #expect(!SeratoProcess.matches(bundleID: "com.serato.seratodj", processName: "Serato DJ Lite"))
    #expect(!SeratoProcess.matches(bundleID: "com.example.app", processName: "Serato DJ Pro"))
}
