import OOCore

public protocol ModEngine {
    func evaluate(base: [ParamID: ParamValue], slots: [ParamID: [ModSlot]],
                  signals: SignalSnapshot, at time: SignalTime) -> [ParamID: ParamValue]
}

public enum Modulation {
    public static let maxSlotsPerParam = 4
}

extension Modulation {
    public static let macros: [Param] = [
        Param(id: .react, name: "React", default: 1, min: 0, max: 1),
        Param(id: .chaos, name: "Chaos", default: 0, min: 0, max: 1),
        Param(id: .trails, name: "Trails", default: 0, min: 0, max: 1),
        Param(id: .heat, name: "Heat", default: 0, min: 0, max: 1),
        Param(id: .brightness, name: "Brightness", default: 1, min: 0.6, max: 2.4),
        Param(id: .decay, name: "Decay", default: 1, min: 0, max: 2),
    ]

    public static func shaped(_ value: Float, curve: ParamCurve) -> Float {
        let x = unit(value)
        switch curve {
        case .linear: return x
        case .exponential: return x * x
        case .logarithmic: return x.squareRoot()
        case .sCurve: return x * x * (3 - 2 * x)
        }
    }

    public static func parameterValue(_ unitValue: Float, for parameter: Param) -> Float {
        parameter.min + (parameter.max - parameter.min) * shaped(unitValue, curve: parameter.curve)
    }

    public static func controlPosition(_ value: Float, for parameter: Param) -> Float {
        guard parameter.max > parameter.min else { return 0 }
        let x = unit((value - parameter.min) / (parameter.max - parameter.min))
        switch parameter.curve {
        case .linear: return x
        case .exponential: return x.squareRoot()
        case .logarithmic: return x * x
        case .sCurve:
            var low: Float = 0
            var high: Float = 1
            for _ in 0..<20 {
                let mid = (low + high) * 0.5
                if shaped(mid, curve: .sCurve) < x { low = mid } else { high = mid }
            }
            return (low + high) * 0.5
        }
    }

    static func unit(_ value: Float) -> Float {
        value.isFinite ? min(1, max(0, value)) : 0
    }
}
