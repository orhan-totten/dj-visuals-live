import Foundation
import OOAssets
import OOCore

/// A palette you made: brand colours typed as hex, picked, or taken from an image.
struct SavedPalette: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var name: String
    /// Always five colours, darkest first: scenes use the first as the background and the last as highlights.
    var colors: [PaletteColor]
}

extension ShowSession {
    /// What Shuffle, Roll look and Auto pick from.
    var shufflePalettes: [[PaletteColor]] {
        let own = savedPalettes.map(\.colors)
        if settings.ownPalettesOnly, !own.isEmpty { return own }
        return ShowCatalog.palettes.map(\.colors) + own
    }

    /// Adds or updates a palette and puts it on the look in Preview.
    func savePalette(_ palette: SavedPalette) {
        var palette = palette
        palette.name = palette.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if palette.name.isEmpty { palette.name = "My palette" }
        guard !palette.colors.isEmpty else { return }
        if let index = savedPalettes.firstIndex(where: { $0.id == palette.id }) { savedPalettes[index] = palette }
        else { savedPalettes.append(palette) }
        save(savedPalettes, to: "Palettes.json")
        editLook { $0.palette = palette.colors }
        notice = "Saved palette \(palette.name)"
    }

    func deletePalette(_ palette: SavedPalette) {
        savedPalettes.removeAll { $0.id == palette.id }
        save(savedPalettes, to: "Palettes.json")
        if savedPalettes.isEmpty, settings.ownPalettesOnly { settings.ownPalettesOnly = false }
    }

    func setOwnPalettesOnly(_ only: Bool) {
        settings.ownPalettesOnly = only
        autosave()
    }

    /// The colours found in an imported image or logo, as a palette ready to name and save.
    func paletteDraft(from asset: StoredAsset) -> SavedPalette? {
        let colors = asset.record.palette
        guard !colors.isEmpty else { return nil }
        return SavedPalette(name: asset.record.name, colors: PaletteMaker.scenePalette(from: colors))
    }
}
