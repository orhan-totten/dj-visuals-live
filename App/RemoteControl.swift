import AppKit
import CoreImage
import Foundation
import OOControl
import OOCore

/// The phone/iPad preset remote: the app side. The remote can only pick saved presets.
extension ShowSession {
    func setRemote(enabled: Bool) {
        settings.remoteEnabled = enabled
        if enabled { startRemote() } else { stopRemote() }
        autosave()
    }

    func startRemote() {
        guard remoteServer == nil else { return }
        if settings.remoteCode.count != 6 { settings.remoteCode = PresetRemoteServer.newCode() }
        let server = PresetRemoteServer(code: settings.remoteCode, onLoad: { @Sendable [weak self] id in
            Task { @MainActor in self?.loadFromRemote(id) }
        }, onState: { @Sendable [weak self] state in
            Task { @MainActor in self?.remoteState = state }
        })
        remoteServer = server
        updateRemoteCatalog()
        server.start()
    }

    func stopRemote() {
        remoteServer?.stop()
        remoteServer = nil
        remoteState = .stopped
    }

    /// A new code signs out every phone that used the old one.
    func newRemoteCode() {
        settings.remoteCode = PresetRemoteServer.newCode()
        if settings.remoteEnabled {
            stopRemote()
            startRemote()
        }
        autosave()
    }

    func setRemoteGoesLive(_ live: Bool) {
        settings.remoteGoesLive = live
        updateRemoteCatalog()
    }

    /// The presets the remote may offer: everything on a bank pad, and every preset you saved.
    var remoteCatalog: RemoteCatalog {
        let banks = (0..<PresetBank.count).map { bank in
            (1...PresetBank.padsPerBank).map { pad in banks.slots[Banks.slot(bank: bank, pad: pad)] }
        }
        let onPads = Set(banks.joined().compactMap { $0 })
        let offered = presets.filter { onPads.contains($0.id) || userPresets.contains($0) }
        let items = offered.map { preset in
            RemoteCatalog.Preset(id: preset.id, name: preset.name, isFavourite: preset.isFavourite,
                                 energy: preset.energyRating,
                                 thumbnail: preset.thumbnailID.map { store.snapshotsDirectory.appending(path: $0 + ".png") }
                                     .flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil })
        }
        let live = selectedPreset.flatMap { $0.look == working.program ? $0.id : nil }
        return RemoteCatalog(banks: banks.map { $0.map { id in id.flatMap { onPads.contains($0) && presets.contains { $0.id == id } ? id : nil } } },
                             presets: items, live: live, goesLive: settings.remoteGoesLive)
    }

    func updateRemoteCatalog() {
        remoteServer?.update(remoteCatalog)
    }

    private func loadFromRemote(_ id: UUID) {
        // Checked again here: the catalog the server used may be a second old.
        guard settings.remoteEnabled, let preset = presets.first(where: { $0.id == id }),
              remoteCatalog.presets.contains(where: { $0.id == id }) else { return }
        load(preset)
        if settings.remoteGoesLive {
            perform(.takePreview)
            notice = "Remote · \(preset.name)"
        } else {
            notice = "Remote · \(preset.name) in Preview"
        }
        updateRemoteCatalog()
    }

    /// The address a phone opens, code included so scanning the QR code pairs it.
    var remoteAddresses: [String] {
        guard case .ready(let port) = remoteState else { return [] }
        return PresetRemoteServer.localAddresses().map { "http://\($0):\(port)/?k=\(settings.remoteCode)" }
    }
}

enum QRCode {
    static func image(for text: String, size: CGFloat = 180) -> NSImage? {
        guard let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(Data(text.utf8), forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let output = filter.outputImage else { return nil }
        let scale = size / output.extent.width
        let scaled = output.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let rep = NSCIImageRep(ciImage: scaled)
        let image = NSImage(size: rep.size)
        image.addRepresentation(rep)
        return image
    }
}
