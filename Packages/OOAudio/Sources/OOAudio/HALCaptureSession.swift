import AVFoundation
import COOAudio
import CoreAudio
import Foundation

/// Starts in dependency order and tears down in reverse order, including partial starts.
final class HALCaptureSession {
    private let buffer: PCMBuffer
    private var tap = AudioObjectID(kAudioObjectUnknown)
    private var aggregate = AudioObjectID(kAudioObjectUnknown)
    private var proc: AudioDeviceIOProcID?
    private var context: OpaquePointer?
    private var started = false
    private(set) var device = AudioObjectID(kAudioObjectUnknown)
    private(set) var sampleRate = 0.0
    /// For taps: the Mac's output device and the tap's own rate when the session started. A tap hears
    /// what plays on the output device of that moment; plugging in headphones moves the sound elsewhere.
    private var outputDevice: AudioObjectID?
    private var tapRate = 0.0

    /// `global` taps every process's output (excluding this app); otherwise `object` is the one process to tap.
    init(object: AudioObjectID, isTap: Bool, global: Bool = false, buffer: PCMBuffer) throws {
        self.buffer = buffer
        if isTap {
            let description = global
                ? CATapDescription(stereoGlobalTapButExcludeProcesses: HAL.process(for: getpid()).map { [$0] } ?? [])
                : CATapDescription(stereoMixdownOfProcesses: [object])
            description.name = "On One Visuals"
            description.isPrivate = true
            description.muteBehavior = .unmuted
            try HAL.check(AudioHardwareCreateProcessTap(description, &tap), isTap: true)
            let uid = try HAL.string(tap, kAudioTapPropertyUID)
            let configuration: [String: Any] = [
                kAudioAggregateDeviceNameKey: "On One Visuals Tap",
                kAudioAggregateDeviceUIDKey: UUID().uuidString,
                kAudioAggregateDeviceIsPrivateKey: true,
                kAudioAggregateDeviceTapAutoStartKey: false,
                kAudioAggregateDeviceTapListKey: [
                    [kAudioSubTapUIDKey: uid, kAudioSubTapDriftCompensationKey: true]
                ]
            ]
            try HAL.check(AudioHardwareCreateAggregateDevice(configuration as CFDictionary, &aggregate), isTap: true)
            device = aggregate
            var format = AudioStreamBasicDescription()
            try HAL.get(tap, kAudioTapPropertyFormat, into: &format)
            try Self.requireFloatPCM(format)
            tapRate = format.mSampleRate
            outputDevice = HAL.defaultOutputDevice()
            sampleRate = HAL.sampleRate(of: device) ?? format.mSampleRate
        } else {
            let authorization = AVCaptureDevice.authorizationStatus(for: .audio)
            if authorization == .denied || authorization == .restricted {
                throw AudioCaptureError.microphonePermission
            }
            device = object
            let streams = try HAL.streams(of: device)
            guard !streams.isEmpty, let rate = HAL.sampleRate(of: device) else {
                throw AudioCaptureError.unsupportedFormat
            }
            for stream in streams {
                var format = AudioStreamBasicDescription()
                try HAL.get(stream, kAudioStreamPropertyVirtualFormat, into: &format)
                try Self.requireFloatPCM(format)
            }
            sampleRate = rate
        }
        guard (8_000...384_000).contains(sampleRate),
              let context = OOCaptureContextCreate(buffer.storage, sampleRate) else {
            throw AudioCaptureError.unsupportedFormat
        }
        self.context = context
        try HAL.check(OOCaptureCreateIOProc(device, context, &proc), isTap: isTap)
        guard let proc else { throw AudioCaptureError.coreAudio(kAudioHardwareUnspecifiedError) }
        try HAL.check(AudioDeviceStart(device, proc), isTap: isTap)
        started = true
    }

    /// True when this session can no longer hear what it was built for: the device's rate changed, or
    /// (for a tap) the Mac switched output device, such as headphones or AirPods connecting, or the
    /// tapped audio changed format. Rebuild the session when this is true.
    var isStale: Bool {
        if let rate = HAL.sampleRate(of: device), rate != sampleRate { return true }
        guard tap != kAudioObjectUnknown else { return false }
        if let current = HAL.defaultOutputDevice(), current != outputDevice { return true }
        var format = AudioStreamBasicDescription()
        if (try? HAL.get(tap, kAudioTapPropertyFormat, into: &format)) != nil,
           format.mSampleRate > 0, format.mSampleRate != tapRate { return true }
        return false
    }

    deinit {
        if let proc {
            if started { AudioDeviceStop(device, proc) }
            AudioDeviceDestroyIOProcID(device, proc)
        }
        if let context { OOCaptureContextDestroy(context) }
        if aggregate != kAudioObjectUnknown { AudioHardwareDestroyAggregateDevice(aggregate) }
        if tap != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tap) }
    }

    private static func requireFloatPCM(_ format: AudioStreamBasicDescription) throws {
        guard format.mFormatID == kAudioFormatLinearPCM,
              format.mFormatFlags & kAudioFormatFlagIsFloat != 0,
              format.mFormatFlags & kAudioFormatFlagIsBigEndian == 0,
              format.mBitsPerChannel == 32 else { throw AudioCaptureError.unsupportedFormat }
    }
}

enum HAL {
    static let system = AudioObjectID(kAudioObjectSystemObject)

    static func check(_ status: OSStatus, isTap: Bool = false) throws {
        guard status == noErr else {
            throw isTap ? AudioCaptureError.systemAudio(status) : AudioCaptureError.coreAudio(status)
        }
    }

    static func get<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                       into value: inout T) throws {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size = UInt32(MemoryLayout<T>.size)
        try withUnsafeMutableBytes(of: &value) {
            try check(AudioObjectGetPropertyData(object, &address, 0, nil, &size, $0.baseAddress!))
        }
    }

    static func string(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) throws -> String {
        var value: Unmanaged<CFString>?
        try get(object, selector, into: &value)
        guard let value else { throw AudioCaptureError.invalidInput }
        return value.takeRetainedValue() as String
    }

    static func objects(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) throws -> [AudioObjectID] {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        try check(AudioObjectGetPropertyDataSize(object, &address, 0, nil, &size))
        guard size > 0 else { return [] }
        var values = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.stride)
        try values.withUnsafeMutableBytes {
            try check(AudioObjectGetPropertyData(object, &address, 0, nil, &size, $0.baseAddress!))
        }
        return Array(values.prefix(Int(size) / MemoryLayout<AudioObjectID>.stride))
    }

    static func inputDevices() throws -> [AudioInput] {
        try objects(system, kAudioHardwarePropertyDevices).compactMap { device in
            guard let streams = try? streams(of: device), !streams.isEmpty,
                  let uid = try? string(device, kAudioDevicePropertyDeviceUID),
                  let name = try? string(device, kAudioObjectPropertyName) else { return nil }
            return AudioInput(id: uid, name: name, kind: .device)
        }
    }

    static func device(for uid: String) -> AudioObjectID? {
        var qualifier = uid as CFString
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyTranslateUIDToDevice,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var object = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = withUnsafePointer(to: &qualifier) {
            AudioObjectGetPropertyData(system, &address, UInt32(MemoryLayout<CFString>.size), $0, &size, &object)
        }
        return status == noErr && object != kAudioObjectUnknown ? object : nil
    }

    static func process(for pid: pid_t) -> AudioObjectID? {
        var qualifier = pid
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var object = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectGetPropertyData(system, &address, UInt32(MemoryLayout<pid_t>.size),
                                                &qualifier, &size, &object)
        return status == noErr && object != kAudioObjectUnknown ? object : nil
    }

    static func streams(of device: AudioObjectID) throws -> [AudioObjectID] {
        try objects(device, kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeInput)
    }

    /// The device macOS plays sound on now, or nil if there is none.
    static func defaultOutputDevice() -> AudioObjectID? {
        var device = AudioObjectID(kAudioObjectUnknown)
        guard (try? get(system, kAudioHardwarePropertyDefaultOutputDevice, into: &device)) != nil,
              device != kAudioObjectUnknown else { return nil }
        return device
    }

    static func sampleRate(of device: AudioObjectID) -> Double? {
        var rate = 0.0
        guard (try? get(device, kAudioDevicePropertyNominalSampleRate, into: &rate)) != nil, rate > 0 else {
            return nil
        }
        return rate
    }
}
