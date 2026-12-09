import Foundation
@testable import OOOutput
import Testing

@Test func foundationContract() {
    #expect(OutputAssignment.program.rawValue == "program")
}

@Test func fallbackWindowFitsTheDisplayVisibleFrame() {
    let display = CGRect(x: -1512, y: 48, width: 1512, height: 920)
    let frame = OutputPlacement.windowedFrame(in: display)
    #expect(display.contains(frame))
    #expect(abs(frame.width * 9 - frame.height * 16) < 0.0001)
    #expect(frame.maxX == display.maxX - 16)
    #expect(frame.minY == display.minY + 16)
}
