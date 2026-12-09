public enum FadeStyle: String, Codable, Sendable {
    case fade, iris, scatter, ink, letterbox, dissolve, focus, pixelResolve
}

public enum Action: Codable, Equatable, Sendable {
    case blackout(FadeStyle)
    case strobe
    case flashWhite
    case logoFlash
    case invert
    case freezeFrame
    case kickBoost
    case drop
    case nextLook
    case previousLook
    case takePreview
    case tapTempo
    case downbeatReset
    case panic

    case pad(Int)
    case previousScene
    case nextScene
    case showSceneBrowser
    case showPresetBrowser
    case showPalette
    case toggleInspector
    case shuffle
    case rollScene
    case rollLook
    case swapAB
    case undoLook
    case toggleOutput
    case nextCamera
    case nextTextLine
    case previousTextLine
    case toggleRecording
    case saveStill
    case toggleDebugOverlay
    case closeBrowserOrCard
    case togglePerformanceMode
}
