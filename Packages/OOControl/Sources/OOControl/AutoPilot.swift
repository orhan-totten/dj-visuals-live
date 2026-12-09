import Foundation
import OOCore

public enum AutoPilotMode: Codable, Equatable, Sendable {
    public enum Bars: Int, Codable, CaseIterable, Sendable { case four = 4, eight = 8, sixteen = 16, thirtyTwo = 32, sixtyFour = 64 }
    case off, bars(Bars), timer(Double), trackChange, drop
}

public enum PresetPool: Codable, Equatable, Sendable {
    case folder(String), bank(Int), favourites, tagged(String), shuffleScenes

    func presets(library: PresetLibrary, banks: PresetBanks) -> [PresetEntry] {
        switch self {
        case .folder(let folder): return library.search(folder: folder)
        case .bank(let bank): return banks.presets(in: bank).compactMap { library[$0] }
        case .favourites: return library.search(favouritesOnly: true)
        case .tagged(let tag): return library.search(tag: tag)
        case .shuffleScenes: return []
        }
    }
}

public struct AutoPilot: Sendable {
    public var mode: AutoPilotMode = .off {
        didSet {
            if mode != oldValue {
                deadline = nil
                kickoff = nil
                pending = false
                pendingDrop = false
                pendingSince = nil
            }
        }
    }

    public var pool: PresetPool = .shuffleScenes {
        didSet {
            if pool != oldValue {
                played.removeAll()
                shuffled.removeAll()
            }
        }
    }

    public var energyAware = true
    public var isQueued: Bool { pending }

    private var lastBar: Int?
    private var lastDownbeatAt: SignalTime?
    private var kickoff: Int?
    private var deadline: Double?
    private var pending = false
    private var pendingDrop = false
    private var pendingSince: SignalTime?
    private var played: Set<UUID> = []
    private var shuffled: Set<String> = []

    public init(mode: AutoPilotMode = .off, pool: PresetPool = .shuffleScenes) {
        self.mode = mode
        self.pool = pool
    }

    public mutating func receive(_ event: SignalEvent.Kind, at time: SignalTime? = nil) {
        if (mode == .trackChange && event == .trackChanged) || (mode == .drop && event == .drop) {
            pending = true
            pendingDrop = event == .drop
            pendingSince = time ?? pendingSince
        }
    }

    public mutating func cancelQueued() {
        pending = false
        pendingDrop = false
        pendingSince = nil
        deadline = nil
    }

    /// Tick on a serialized control executor with the latest one-based tempo bar.
    /// Pass nil for bar when no beat clock is available to take timed and event cues immediately.
    public mutating func tick(at time: SignalTime, bar: Int?, barPhase: Double? = nil) -> Bool {
        let downbeat = bar != nil && (lastDownbeatAt == time ||
            (bar != lastBar && (lastBar != nil || barPhase == nil || barPhase == 0)))
        if let bar, let lastBar, bar < lastBar { kickoff = nil }
        if downbeat { lastDownbeatAt = time }
        lastBar = bar

        switch mode {
        case .off:
            return false
        case .bars(let interval):
            guard let bar, bar > 0 else { return false }
            if kickoff == nil {
                // Align to bar 1, with the first change strictly after enabling.
                kickoff = bar
            }
            if downbeat, let kickoff, bar > kickoff, (bar - 1) % interval.rawValue == 0 {
                pending = true
                pendingSince = time
            }
        case .timer(let seconds):
            let duration = seconds.isFinite ? min(1_800, max(5, seconds)) : 5
            if deadline == nil { deadline = time.seconds + duration }
            if let deadline, time.seconds >= deadline, !pending {
                pending = true
                pendingSince = time
            }
        case .trackChange, .drop:
            break
        }

        guard pending, bar == nil || downbeat else { return false }
        if let pendingSince, pendingSince > time { return false }
        pending = false
        pendingSince = nil
        if case .timer(let seconds) = mode {
            deadline = time.seconds + (seconds.isFinite ? min(1_800, max(5, seconds)) : 5)
        }
        return true
    }

    public mutating func choosePreset(library: PresetLibrary, banks: PresetBanks, current: UUID?,
                                      audio: AudioFeatures?, using random: inout some RandomNumberGenerator) -> UUID? {
        defer { pendingDrop = false }
        let candidates = pool.presets(library: library, banks: banks)
        let ids = Set(candidates.map(\.id))
        played.formIntersection(ids)
        if let current, ids.contains(current) { played.insert(current) }
        if played == ids { played.removeAll() }
        var unused = candidates.filter { !played.contains($0.id) }
        if unused.contains(where: { $0.id != current }) { unused.removeAll { $0.id == current } }
        if energyAware {
            let desired = Self.energy(audio, drop: pendingDrop)
            let best = unused.map { abs($0.energyRating - desired) }.min()
            unused = unused.filter { abs($0.energyRating - desired) == best }
        }
        guard let chosen = unused.randomElement(using: &random)?.id else { return nil }
        played.insert(chosen)
        return chosen
    }

    public mutating func chooseScene(_ scenes: [SceneDescriptor], current: String,
                                     using random: inout some RandomNumberGenerator) -> SceneDescriptor? {
        defer { pendingDrop = false }
        let ids = Set(scenes.map(\.id))
        shuffled.formIntersection(ids)
        if ids.contains(current) { shuffled.insert(current) }
        if shuffled == ids { shuffled.removeAll() }
        let unused = scenes.filter { !shuffled.contains($0.id) && $0.id != current }
        guard let chosen = unused.randomElement(using: &random) else { return nil }
        shuffled.insert(chosen.id)
        return chosen
    }

    private static func energy(_ audio: AudioFeatures?, drop: Bool) -> Int {
        if drop { return 5 }
        guard let audio else { return 3 }
        if audio.isBreakdown || audio.isSilent { return 1 }
        let mixed = audio.energy * 0.75 + audio.build * 0.25
        let normalized = mixed.isFinite ? min(1, max(0, mixed)) : 0.5
        return 1 + Int((normalized * 4).rounded())
    }
}
