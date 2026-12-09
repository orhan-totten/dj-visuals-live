import Foundation
import Metal

public struct SceneDescriptor: Codable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let category: String
    public let params: [Param]
    public let modes: [String]

    public init(id: String, name: String, category: String, params: [Param] = [], modes: [String] = []) {
        self.id = id
        self.name = name
        self.category = category
        self.params = params
        self.modes = modes
    }
}

public struct FrameContext {
    public let signals: SignalSnapshot
    public let params: [ParamID: ParamValue]
    public let time: SignalTime
    public let beat: Double
    public let palette: [PaletteColor]
    public let assets: [AssetID: any MTLTexture]

    public init(signals: SignalSnapshot, params: [ParamID: ParamValue] = [:],
                time: SignalTime, beat: Double = 0, palette: [PaletteColor] = [],
                assets: [AssetID: any MTLTexture] = [:]) {
        self.signals = signals
        self.params = params
        self.time = time
        self.beat = beat
        self.palette = palette
        self.assets = assets
    }
}

public protocol VisualScene: AnyObject {
    static var descriptor: SceneDescriptor { get }
    init(device: MTLDevice, library: MTLLibrary) throws
    func resize(to: CGSize, scale: Float)
    func update(context: FrameContext)
    func encode(into: MTLCommandBuffer, target: MTLTexture)
}
