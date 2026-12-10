import OOAssets
import OOCore
import Testing

private func near(_ a: PaletteColor, _ b: PaletteColor) -> Bool {
    abs(a.red - b.red) < 0.002 && abs(a.green - b.green) < 0.002 && abs(a.blue - b.blue) < 0.002
}

@Test func hexCodesParseInEveryCommonSpelling() throws {
    let red = try #require(PaletteMaker.color(hex: "#E30613"))
    #expect(near(red, PaletteColor(red: 227 / 255, green: 6 / 255, blue: 19 / 255)))
    #expect(PaletteMaker.color(hex: "e30613").map { near($0, red) } == true)
    #expect(PaletteMaker.color(hex: "0xE30613").map { near($0, red) } == true)
    #expect(PaletteMaker.color(hex: "#F00").map { near($0, PaletteColor(red: 1, green: 0, blue: 0)) } == true)
    #expect(PaletteMaker.color(hex: "red") == nil)
    #expect(PaletteMaker.color(hex: "#12345") == nil)
    #expect(PaletteMaker.hex(red) == "#E30613")
    let pasted = PaletteMaker.colors(inText: "Primary: #E30613, Ink #1D1D1B; paper FFFFFF. Pantone 485 C")
    #expect(pasted.map(PaletteMaker.hex) == ["#E30613", "#1D1D1B", "#FFFFFF"])
}

@Test func brandColoursBecomeAFiveSlotScenePaletteDarkToLight() throws {
    let brand = PaletteMaker.colors(inText: "#FFFFFF #E30613 #1D1D1B")
    let palette = PaletteMaker.scenePalette(from: brand)
    #expect(palette.count == 5)
    // Dark first, light last, and every brand colour appears exactly.
    #expect(PaletteMaker.hex(palette[0]) == "#1D1D1B")
    #expect(PaletteMaker.hex(palette[2]) == "#E30613")
    #expect(PaletteMaker.hex(palette[4]) == "#FFFFFF")
    let lightness = palette.map(PaletteMaker.luminance)
    #expect(lightness == lightness.sorted())
    // Kept order when asked.
    #expect(PaletteMaker.hex(PaletteMaker.scenePalette(from: brand, keepOrder: true)[0]) == "#FFFFFF")
    // One colour ramps around itself; many keep the extremes.
    #expect(PaletteMaker.scenePalette(from: [brand[1]]).count == 5)
    let many = (0..<8).map { PaletteColor(red: Float($0) / 7, green: Float($0) / 7, blue: Float($0) / 7) }
    let picked = PaletteMaker.scenePalette(from: many)
    #expect(picked.count == 5 && near(picked[0], many[0]) && near(picked[4], many[7]))
    #expect(PaletteMaker.scenePalette(from: []).isEmpty)
}
