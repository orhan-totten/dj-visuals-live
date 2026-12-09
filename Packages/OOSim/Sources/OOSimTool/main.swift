import CoreMIDI
import Foundation
import OOCore
import OOSerato
import OOSim

// oosim: plays a scripted DJ set into On One Visuals without Serato.
// It writes a fake Serato history session (track loads) and sends the chosen controller's
// MIDI from a virtual source named after it, so the app's profile auto-detect picks it up.

let usage = """
usage:
  oosim run <scenario.json | example> [--speed N] [--no-midi]
      Play a scenario. --speed 4 runs four times faster.
  oosim example
      Print the example scenario as JSON, to copy and edit.
  oosim profiles
      List controller profiles the scenario can imitate.
  oosim clear
      Delete the simulated Serato history.

The fake history is written to:
  \(SimulatorPaths.session.path)
On One Visuals reads it automatically; real Serato data is never touched.
"""

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

func value(after flag: String, in arguments: [String]) -> String? {
    guard let index = arguments.firstIndex(of: flag), arguments.indices.contains(index + 1) else { return nil }
    return arguments[index + 1]
}

final class VirtualController {
    private var client = MIDIClientRef()
    private var source = MIDIEndpointRef()
    let profile: ControllerProfile

    init(profile: ControllerProfile) throws {
        self.profile = profile
        var status = MIDIClientCreateWithBlock("oosim" as CFString, &client, nil)
        guard status == noErr else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
        status = MIDISourceCreateWithProtocol(client, "\(profile.name) (OOSim)" as CFString, ._1_0, &source)
        guard status == noErr else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
    }

    deinit {
        MIDIEndpointDispose(source)
        MIDIClientDispose(client)
    }

    func set(_ control: ControllerControl, deck: DeckID?, to value: Float) {
        guard let binding = binding(control, deck: deck) else {
            print("  (\(profile.name) has no \(control.rawValue) mapping)")
            return
        }
        var level = min(1, max(0, value))
        if binding.inverted == true { level = 1 - level }
        let low = Float(binding.min ?? 0)
        let high = Float(binding.max ?? 127)
        let raw = UInt8(min(127, max(0, (low + level * (high - low)).rounded())))
        send(binding.address, raw)
    }

    func press(_ control: ControllerControl, deck: DeckID?) {
        guard let binding = binding(control, deck: deck) else {
            print("  (\(profile.name) has no \(control.rawValue) mapping)")
            return
        }
        send(binding.address, 127)
        Thread.sleep(forTimeInterval: 0.04)
        send(binding.address, 0)
    }

    private func binding(_ control: ControllerControl, deck: DeckID?) -> ControllerBinding? {
        profile.bindings.first { $0.target.control == control && $0.target.deck == deck && $0.target.pad == nil }
    }

    private func send(_ address: ControllerMIDIMessage.Address, _ value: UInt8) {
        let channel = UInt32(address.channel & 0x0F)
        let status: UInt32
        switch address.kind {
        case .cc: status = 0xB0
        case .note: status = value > 0 ? 0x90 : 0x80
        case .pitchBend, .programChange: return
        }
        let word = 0x2000_0000 | ((status | channel) << 16) | (UInt32(address.number & 0x7F) << 8) | UInt32(value & 0x7F)
        var list = MIDIEventList()
        let packet = MIDIEventListInit(&list, ._1_0)
        var words = [word]
        _ = MIDIEventListAdd(&list, MemoryLayout<MIDIEventList>.size, packet, 0, 1, &words)
        MIDIReceivedEventList(source, &list)
    }
}

func run(_ scenario: SimScenario, speed: Double, midi: Bool) throws {
    let profiles = try ControllerProfile.bundledProfiles()
    guard let profile = profiles.first(where: { $0.id == scenario.profile }) else {
        fail("Unknown profile \"\(scenario.profile)\". Try: \(profiles.map(\.id).joined(separator: ", "))")
    }
    let controller = midi ? try VirtualController(profile: profile) : nil
    let writer = SessionFileWriter()
    var rows: [SessionFileWriter.Row] = []
    try writer.write(rows, to: SimulatorPaths.session)
    print("OOSim · \(profile.name) at \(scenario.bpm) BPM\(speed == 1 ? "" : " · \(speed)× speed")")
    if midi { print("Virtual MIDI source: \(profile.name) (OOSim). Leave the app's controller on Auto-detect.") }
    // Give the app a moment to see the new MIDI source before the first moves.
    Thread.sleep(forTimeInterval: midi ? 1.5 : 0)

    let start = Date()
    for (seconds, step) in scenario.timeline() {
        let due = start.addingTimeInterval(seconds / speed)
        let wait = due.timeIntervalSinceNow
        if wait > 0 { Thread.sleep(forTimeInterval: wait) }
        let bar = Int(seconds * scenario.bpm / 240) + 1
        let stamp = String(format: "%6.1fs  bar %3d  ", seconds, bar)
        switch step {
        case .note(let text):
            print(stamp + "— \(text)")
        case .load(let track):
            rows.append(.init(track: track, startedAt: Date()))
            try writer.write(rows, to: SimulatorPaths.session)
            print(stamp + "load deck \(track.deck.rawValue.uppercased()): \(track.artist) – \(track.title)")
        case .play(let deck):
            controller?.press(.play, deck: deck.deck)
            print(stamp + "play deck \(deck.rawValue.uppercased())")
        case .crossfader(let value):
            controller?.set(.crossfader, deck: nil, to: value)
        case .fader(let deck, let value):
            controller?.set(.channelFader, deck: deck.deck, to: value)
            print(stamp + "deck \(deck.rawValue.uppercased()) fader → \(Int(value * 100))%")
        case .eq(let deck, let band, let value):
            let control: ControllerControl = switch band {
            case .low: .eqLow
            case .mid: .eqMid
            case .high: .eqHigh
            case .filter: .filter
            }
            controller?.set(control, deck: deck.deck, to: value)
            print(stamp + "deck \(deck.rawValue.uppercased()) \(band.rawValue) → \(Int(value * 100))%")
        }
    }
    print("Done. The history stays in place until `oosim clear`.")
}

let arguments = Array(CommandLine.arguments.dropFirst())
switch arguments.first {
case "run":
    guard arguments.count >= 2 else { fail(usage) }
    let scenario: SimScenario
    if arguments[1] == "example" {
        scenario = .example
    } else {
        do {
            scenario = try JSONDecoder().decode(SimScenario.self, from: Data(contentsOf: URL(fileURLWithPath: arguments[1])))
        } catch { fail("Could not read \(arguments[1]): \(error)") }
    }
    let speed = value(after: "--speed", in: arguments).flatMap(Double.init) ?? 1
    do { try run(scenario, speed: max(0.1, speed), midi: !arguments.contains("--no-midi")) } catch { fail("\(error)") }
case "example":
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    print(String(decoding: try encoder.encode(SimScenario.example), as: UTF8.self))
case "profiles":
    for profile in (try? ControllerProfile.bundledProfiles()) ?? [] { print("\(profile.id)\t\(profile.name)") }
case "clear":
    try? FileManager.default.removeItem(at: SimulatorPaths.session)
    print("Cleared \(SimulatorPaths.session.path)")
default:
    print(usage)
}
