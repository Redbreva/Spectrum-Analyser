import AppKit
import CAudioEngine
import CoreAudio

struct AudioFailure: Error { let message: String }

/// Small typed wrappers over Core Audio's property calls.
enum HAL {
    static let system = AudioObjectID(kAudioObjectSystemObject)

    static func address(_ selector: AudioObjectPropertySelector,
                        _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    static func value<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, _ initial: T,
                         scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> T? {
        var a = address(selector, scope), v = initial, size = UInt32(MemoryLayout<T>.size)
        let e = withUnsafeMutablePointer(to: &v) { AudioObjectGetPropertyData(object, &a, 0, nil, &size, $0) }
        return e == noErr ? v : nil
    }

    static func string(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var a = address(selector), size = UInt32(MemoryLayout<CFString?>.size)
        var v: Unmanaged<CFString>?
        let e = withUnsafeMutablePointer(to: &v) { AudioObjectGetPropertyData(object, &a, 0, nil, &size, $0) }
        guard e == noErr, let s = v?.takeRetainedValue() else { return nil }
        return s as String
    }

    static func list(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                     scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> [AudioObjectID] {
        var a = address(selector, scope), size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(object, &a, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(object, &a, 0, nil, &size, &ids) == noErr else { return [] }
        return Array(ids.prefix(Int(size) / MemoryLayout<AudioObjectID>.size))
    }

    static var defaultOutput: AudioObjectID? {
        value(system, kAudioHardwarePropertyDefaultOutputDevice, AudioObjectID(0)).flatMap { $0 == 0 ? nil : $0 }
    }

    static func sampleRate(_ device: AudioObjectID) -> Double {
        value(device, kAudioDevicePropertyNominalSampleRate, Float64(0)) ?? 0
    }

    /// Core Audio's own object for this app, so that the tap can leave out the sound we play.
    static var ownProcess: AudioObjectID? {
        var a = address(kAudioHardwarePropertyTranslatePIDToProcessObject)
        var pid = getpid(), id = AudioObjectID(0), size = UInt32(MemoryLayout<AudioObjectID>.size)
        let e = AudioObjectGetPropertyData(system, &a, UInt32(MemoryLayout<pid_t>.size), &pid, &size, &id)
        return e == noErr && id != 0 ? id : nil
    }
}

/// An app that could be playing sound, with every process that plays on its behalf.
struct AudioApp: Identifiable, Equatable {
    let id: String               // bundle identifier, or "process:" and a name
    let name: String
    let icon: NSImage?
    var processes: [AudioObjectID]
    var isPlaying: Bool

    static func == (a: AudioApp, b: AudioApp) -> Bool {
        a.id == b.id && a.processes == b.processes && a.isPlaying == b.isPlaying
    }

    // Browsers play sound from helper processes. macOS knows which app each helper works for.
    private typealias Responsible = @convention(c) (pid_t) -> pid_t
    private static let responsible: Responsible? = {
        guard let s = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid")
        else { return nil }
        return unsafeBitCast(s, to: Responsible.self)
    }()

    private static func processName(_ pid: pid_t) -> String {
        var name = [CChar](repeating: 0, count: 256)
        return proc_name(pid, &name, 256) > 0 ? String(cString: name) : "Process \(pid)"
    }

    static func all() -> [AudioApp] {
        var found: [String: AudioApp] = [:]
        for object in HAL.list(HAL.system, kAudioHardwarePropertyProcessObjectList) {
            guard let pid = HAL.value(object, kAudioProcessPropertyPID, pid_t(0)), pid != getpid() else { continue }
            let playing = (HAL.value(object, kAudioProcessPropertyIsRunningOutput, UInt32(0)) ?? 0) != 0
            var owner = responsible?(pid) ?? pid
            if owner <= 0 { owner = pid }
            let app = NSRunningApplication(processIdentifier: owner) ?? NSRunningApplication(processIdentifier: pid)
            // Background services are listed only while they are making a noise.
            guard playing || app?.activationPolicy == .regular else { continue }
            let command = processName(pid)               // command-line players have no bundle identifier
            let bundle = app?.bundleIdentifier ?? HAL.string(object, kAudioProcessPropertyBundleID) ?? ""
            let id = bundle.isEmpty ? "process:" + command : bundle
            if var known = found[id] {
                known.processes.append(object)
                known.isPlaying = known.isPlaying || playing
                found[id] = known
            } else {
                found[id] = AudioApp(id: id, name: app?.localizedName ?? command, icon: app?.icon,
                                     processes: [object], isPlaying: playing)
            }
        }
        return found.values.map { var a = $0; a.processes.sort(); return a }.sorted {
            $0.isPlaying != $1.isPlaying ? $0.isPlaying : $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }
}

/// One live connection: a tap on the chosen sound, joined to the output device, with the engine between.
///
/// macOS 14.4 and later can hand an app a copy of what other apps are playing and silence the
/// original while it does. No virtual sound card is needed, and if this app stops for any reason
/// macOS puts the original sound straight back.
final class TapSession {
    enum Target: Equatable {
        case everything
        case processes([AudioObjectID])
    }

    let outputDevice: AudioObjectID
    let outputName: String
    let sampleRate: Double
    let delay: Double                       // seconds added to the sound
    private(set) var isMuting: Bool

    private let engine: OpaquePointer
    private let description: CATapDescription
    private var tap = AudioObjectID(0)
    private var aggregate = AudioObjectID(0)
    private var proc: AudioDeviceIOProcID?

    init(engine: OpaquePointer, target: Target, mute: Bool, vocals: Bool) throws {
        self.engine = engine
        guard let device = HAL.defaultOutput, let uid = HAL.string(device, kAudioDevicePropertyDeviceUID) else {
            throw AudioFailure(message: "No sound output device was found.")
        }
        outputDevice = device
        outputName = HAL.string(device, kAudioObjectPropertyName) ?? "Output"
        if HAL.value(device, kAudioDevicePropertyTransportType, UInt32(0)) == kAudioDeviceTransportTypeAggregate {
            throw AudioFailure(message: "“\(outputName)” combines several devices, which is not supported. Choose a single output in System Settings › Sound.")
        }

        switch target {
        case .everything:
            // Without this exclusion the app would hear itself and howl.
            guard let own = HAL.ownProcess else { throw AudioFailure(message: "Could not register with the Mac’s sound system.") }
            description = CATapDescription(stereoGlobalTapButExcludeProcesses: [own])
        case .processes(let list):
            description = CATapDescription(stereoMixdownOfProcesses: list)
        }
        description.name = "Spectrum Analyser"
        description.isPrivate = true
        description.muteBehavior = mute ? .mutedWhenTapped : .unmuted
        isMuting = mute

        // Held in locals until everything has worked, so a failure part way cleans up after itself.
        var newTap = AudioObjectID(0), newDevice = AudioObjectID(0), newProc: AudioDeviceIOProcID?
        func check(_ status: OSStatus, _ what: String) throws {
            if status == noErr { return }
            if let p = newProc { AudioDeviceDestroyIOProcID(newDevice, p) }
            if newDevice != 0 { AudioHardwareDestroyAggregateDevice(newDevice) }
            if newTap != 0 { AudioHardwareDestroyProcessTap(newTap) }
            throw AudioFailure(message: "\(what) (error \(Self.code(status))).")
        }

        try check(AudioHardwareCreateProcessTap(description, &newTap), "macOS would not share the sound")
        let settings: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Spectrum Analyser",
            kAudioAggregateDeviceUIDKey: "uk.co.redbreva.spectrum-analyser." + UUID().uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: uid,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: false,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: uid]],
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: description.uuid.uuidString,
                                               kAudioSubTapDriftCompensationKey: true]],
        ]
        try check(AudioHardwareCreateAggregateDevice(settings as CFDictionary, &newDevice), "Could not join the sound to “\(outputName)”")

        // The new device takes a moment to fill in its streams.
        var ready = false
        for _ in 0..<100 where !ready {
            ready = HAL.sampleRate(newDevice) > 0
                && !HAL.list(newDevice, kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeOutput).isEmpty
                && !HAL.list(newDevice, kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeInput).isEmpty
            if !ready { usleep(10_000) }
        }
        try check(ready ? noErr : kAudioHardwareNotRunningError, "“\(outputName)” did not become ready")

        sampleRate = HAL.sampleRate(newDevice)
        let stereo = HAL.value(device, kAudioDevicePropertyPreferredChannelsForStereo, (UInt32(1), UInt32(2)),
                               scope: kAudioObjectPropertyScopeOutput) ?? (1, 2)
        eq_set_output_channels(engine, Int32(max(1, stereo.0)) - 1, Int32(max(1, stereo.1)) - 1)
        eq_set_output_enabled(engine, mute)
        eq_prepare(engine, sampleRate)
        if vocals { _ = eq_load_vocals(engine) }
        let buffer = Double(HAL.value(newDevice, kAudioDevicePropertyBufferFrameSize, UInt32(512)) ?? 512)
        delay = (2 * buffer + Double(eq_latency(engine))) / sampleRate

        try check(AudioDeviceCreateIOProcID(newDevice, eq_io_proc, UnsafeMutableRawPointer(engine), &newProc), "Could not start the sound")
        Self.useOnlyTheTap(newDevice, newProc!)
        try check(AudioDeviceStart(newDevice, newProc), "Could not start the sound")
        tap = newTap
        aggregate = newDevice
        proc = newProc
    }

    /// If the output is a headset, its microphone is part of the device too. Leave it switched off.
    private static func useOnlyTheTap(_ device: AudioObjectID, _ proc: AudioDeviceIOProcID) {
        let count = HAL.list(device, kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeInput).count
        guard count > 1 else { return }
        let flags = MemoryLayout<AudioHardwareIOProcStreamUsage>.offset(of: \.mStreamIsOn)!
        let size = flags + count * MemoryLayout<UInt32>.size
        let raw = UnsafeMutableRawPointer.allocate(byteCount: max(size, MemoryLayout<AudioHardwareIOProcStreamUsage>.size), alignment: 16)
        defer { raw.deallocate() }
        raw.storeBytes(of: unsafeBitCast(proc, to: UnsafeMutableRawPointer.self), as: UnsafeMutableRawPointer.self)
        raw.storeBytes(of: UInt32(count), toByteOffset: MemoryLayout<AudioHardwareIOProcStreamUsage>.offset(of: \.mNumberStreams)!, as: UInt32.self)
        for i in 0..<count {
            raw.storeBytes(of: i == count - 1 ? 1 : 0, toByteOffset: flags + i * MemoryLayout<UInt32>.size, as: UInt32.self)
        }
        var a = HAL.address(kAudioDevicePropertyIOProcStreamUsage, kAudioObjectPropertyScopeInput)
        AudioObjectSetPropertyData(device, &a, 0, nil, UInt32(size), raw)
    }

    /// Silences the original and plays ours instead. False if macOS refuses.
    func startMuting() -> Bool {
        description.muteBehavior = .mutedWhenTapped
        guard update() else { return false }
        isMuting = true
        eq_set_output_enabled(engine, true)
        return true
    }

    /// Follows an app as its helper processes come and go. False if macOS refuses.
    func follow(_ processes: [AudioObjectID]) -> Bool {
        description.processes = processes
        return update()
    }

    private func update() -> Bool {
        var a = HAL.address(kAudioTapPropertyDescription)
        var d: CATapDescription = description
        return withUnsafeMutablePointer(to: &d) {
            AudioObjectSetPropertyData(tap, &a, 0, nil, UInt32(MemoryLayout<CATapDescription>.size), $0)
        } == noErr
    }

    func stop() {
        if let p = proc {
            AudioDeviceStop(aggregate, p)
            AudioDeviceDestroyIOProcID(aggregate, p)
            proc = nil
        }
        if aggregate != 0 { AudioHardwareDestroyAggregateDevice(aggregate); aggregate = 0 }
        if tap != 0 { AudioHardwareDestroyProcessTap(tap); tap = 0 }
    }

    deinit { stop() }

    private static func code(_ s: OSStatus) -> String {
        let b = withUnsafeBytes(of: UInt32(bitPattern: s).bigEndian) { Array($0) }
        return b.allSatisfy { $0 >= 32 && $0 < 127 } ? "‘" + String(decoding: b, as: UTF8.self) + "’" : "\(s)"
    }
}
