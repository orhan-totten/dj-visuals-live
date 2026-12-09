import Foundation

public enum OutputAspect: String, Codable, CaseIterable, Sendable {
    case fit, fill, stretch
}

public enum OutputResolution: String, Codable, CaseIterable, Sendable {
    case window, hd, fullHD, quadHD, ultraHD, portrait, custom

    public var label: String {
        switch self {
        case .window: "Match display"
        case .hd: "1280 × 720"
        case .fullHD: "1920 × 1080"
        case .quadHD: "2560 × 1440"
        case .ultraHD: "3840 × 2160"
        case .portrait: "1080 × 1920"
        case .custom: "Custom"
        }
    }

    public func size(window: CGSize, customWidth: Int, customHeight: Int) -> CGSize {
        switch self {
        case .window: window.width > 0 && window.height > 0 ? window : CGSize(width: 1920, height: 1080)
        case .hd: CGSize(width: 1280, height: 720)
        case .fullHD: CGSize(width: 1920, height: 1080)
        case .quadHD: CGSize(width: 2560, height: 1440)
        case .ultraHD: CGSize(width: 3840, height: 2160)
        case .portrait: CGSize(width: 1080, height: 1920)
        case .custom: CGSize(width: min(7680, max(64, customWidth)), height: min(4320, max(64, customHeight)))
        }
    }
}

public struct OutputConfiguration: Codable, Equatable, Identifiable, Sendable {
    public var id: String { displayID }
    public let displayID: String
    public var name: String
    public var resolution: OutputResolution = .fullHD
    public var customWidth = 1920
    public var customHeight = 1080
    public var aspect: OutputAspect = .fit
    public var assignment: OutputAssignment = .program
    public var fullscreen = true
    public var syphon = true
    public var testPattern = false

    public init(displayID: String, name: String) {
        self.displayID = displayID
        self.name = name
    }
}

public struct OutputDisplay: Equatable, Identifiable, Sendable {
    public let id: String
    public let name: String
    public let pixels: CGSize
}
