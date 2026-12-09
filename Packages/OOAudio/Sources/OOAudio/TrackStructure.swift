import OOCore

struct TrackStructure {
    private var lowBars = 0.0
    private var subReference: Float = 0
    private var smoothedSub: Float = 0
    private var lastKick: SignalTime?
    private var dropArmedUntil = 0.0
    private var quietSeconds = 0.0
    private var isBreakdown = false
    private var barProgress = 0.0
    private var barEnergy: Double = 0
    private var energies = [Double](repeating: 0, count: 16)
    private var barIndex = 0
    private var barsRecorded = 0
    private var build: Float = 0

    mutating func update(_ hop: AudioHop, bpm: Double, buildBars: Int, bassRelease: Bool)
        -> (build: Float, breakdown: Bool, silent: Bool, transition: SignalEvent.Kind?, drop: Bool) {
        let lowLevel = amplitudeDB(hop.rms) < -50
        quietSeconds = lowLevel ? quietSeconds + hop.seconds : 0
        let silent = quietSeconds > 2
        if hop.kickVelocity != nil { lastKick = hop.timestamp }

        let barFraction = hop.seconds * bpm / 240
        if silent {
            lowBars = 0
            dropArmedUntil = 0
            barProgress = 0
            barEnergy = 0
            barsRecorded = 0
            build = 0
        } else {
            accumulateEnergy(hop.rms, barFraction: barFraction, window: buildBars)
        }

        smoothedSub += Float(min(1, hop.seconds / 0.035)) * (hop.sub - smoothedSub)
        subReference = max(smoothedSub, subReference * Float(1 - hop.seconds / 24))
        let subThreshold = max(0.003, subReference * 0.17)
        if !silent {
            if smoothedSub < subThreshold {
                lowBars += barFraction
            } else {
                if lowBars >= 4 { dropArmedUntil = hop.timestamp.seconds + 0.12 }
                lowBars = 0
            }
        }
        let recentKick = lastKick.map { hop.timestamp.seconds - $0.seconds <= 0.12 } ?? false
        let returnOfBass = dropArmedUntil > hop.timestamp.seconds && recentKick && hop.kick > 0.015
        if returnOfBass { dropArmedUntil = 0 }

        let breakdown = lowBars >= 2 && !silent
        let transition: SignalEvent.Kind? = breakdown == isBreakdown ? nil : (breakdown ? .breakdownStart : .breakdownEnd)
        isBreakdown = breakdown
        return (build, breakdown, silent, transition, bassRelease || returnOfBass)
    }

    private mutating func accumulateEnergy(_ rms: Float, barFraction: Double, window: Int) {
        let energy = Double(min(1, max(0, (amplitudeDB(rms) + 65) / 65)))
        let remainder = 1 - barProgress
        let used = min(remainder, barFraction)
        barProgress += used
        barEnergy += used * energy
        guard barProgress >= 1 else { return }
        energies[barIndex] = barEnergy
        barIndex = (barIndex + 1) % energies.count
        barsRecorded = min(barsRecorded + 1, energies.count)
        barProgress = barFraction - used
        barEnergy = barProgress * energy
        guard barsRecorded >= window else {
            build = 0
            return
        }
        let center = Double(window - 1) / 2
        var covariance = 0.0, variance = 0.0
        for index in 0..<window {
            let x = Double(index) - center
            let y = energies[(barIndex - window + index + energies.count) % energies.count]
            covariance += x * y
            variance += x * x
        }
        build = Float(min(1, max(0, covariance / variance * Double(window) * 3)))
    }
}
