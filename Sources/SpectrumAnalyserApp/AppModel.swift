import AppKit
import CAudioEngine
import CoreAudio
import Observation
import SpectrumCore

enum SpectrumView: String, CaseIterable, Codable {
    case bars, curve, waterfall, meters
    var title: String { self == .meters ? "VU Meters" : rawValue.capitalized }
    var shortTitle: String { self == .meters ? "VU" : title }
}

/// Which way time runs on the waterfall.
enum WaterfallDirection: String, CaseIterable, Codable {
    case leftToRight          // low notes at the bottom, as on sheet music
    case downwards            // low notes at the left, in line with the equaliser's sliders
    var title: String { self == .leftToRight ? "Left to Right" : "Downwards" }
}

enum FallSpeed: String, CaseIterable, Codable {
    case slow, medium, fast
    var perSecond: Float { self == .slow ? 18 : self == .medium ? 40 : 90 }
    var title: String { rawValue.capitalized }
}

/// Everything remembered between launches.
struct SavedSettings: Codable {
    var isOn = true
    var sourceID: String?
    var sourceName: String?
    var layout = BandLayout.ten
    var gains = [Double](repeating: 0, count: 10)
    var level = 0.0
    var autoLevel = true
    var bypass = false
    var vocals = 0.0
    var vocalsShownOnly = false
    var view = SpectrumView.bars
    var perOctave = 3
    var fall = FallSpeed.medium
    var showOriginal = true
    var showPeaks = true
    var showTrail = true
    var showNotes = false
    var reflect = false
    var barColours = BarColours.blue
    var waterfallDirection = WaterfallDirection.leftToRight
    var meterFace = MeterFace.lime
    var meterZero = MeterZero.auto
    var presets: [Preset] = []
}

extension SavedSettings {
    /// Anything missing or unreadable keeps its default, so that settings saved by one version
    /// (above all, your presets) are never lost by moving to another.
    init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func read<T: Decodable>(_ key: CodingKeys, _ into: inout T) {
            if let v = try? c.decodeIfPresent(T.self, forKey: key) { into = v }
        }
        read(.isOn, &isOn); read(.layout, &layout); read(.gains, &gains); read(.level, &level)
        read(.autoLevel, &autoLevel); read(.bypass, &bypass); read(.vocals, &vocals); read(.vocalsShownOnly, &vocalsShownOnly); read(.view, &view); read(.perOctave, &perOctave)
        read(.fall, &fall); read(.showOriginal, &showOriginal); read(.showPeaks, &showPeaks); read(.showTrail, &showTrail); read(.showNotes, &showNotes); read(.reflect, &reflect); read(.barColours, &barColours)
        read(.waterfallDirection, &waterfallDirection); read(.meterFace, &meterFace); read(.meterZero, &meterZero); read(.presets, &presets)
        sourceID = try? c.decodeIfPresent(String.self, forKey: .sourceID)
        sourceName = try? c.decodeIfPresent(String.self, forKey: .sourceName)
        vocals = min(max(vocals, -1), 1)
        if gains.count != layout.rawValue { gains = [Double](repeating: 0, count: layout.rawValue) }
        presets.removeAll { $0.gains.count != $0.layout.rawValue }
    }
}

@MainActor @Observable
final class AppModel {
    enum Status: Equatable {
        case off
        case starting
        case waitingForApp
        case listening            // connected, but nothing heard yet: the original sound is left alone
        case running
        case failed(String)
    }

    // MARK: Sound source

    private(set) var status = Status.off
    private(set) var apps: [AudioApp] = []
    private(set) var deviceName = ""
    private(set) var sampleRate = 48000.0
    private(set) var delay = 0.0
    /// The source is playing but only silence is arriving: almost always a missing permission.
    private(set) var needsPermission = false
    /// Connecting has stopped for macOS to ask its question.
    private(set) var isBeingAsked = false
    private(set) var limiting = false

    var isOn = true { didSet { if isOn != oldValue { save(); reconnect() } } }
    /// Bundle identifier of the chosen app, or nil for everything.
    private(set) var sourceID: String?
    private(set) var sourceName: String?

    // MARK: Equaliser

    private(set) var layout = BandLayout.ten
    private(set) var gains = [Double](repeating: 0, count: 10)
    private(set) var fit = EqualiserFit(layout: .ten, sliders: [Double](repeating: 0, count: 10), sampleRate: 48000)
    /// The combined response at evenly spaced points along the frequency axis.
    private(set) var response = [Double](repeating: 0, count: AppModel.responsePoints)
    /// How far Auto Level is turning the sound down right now, in whole dB.
    private(set) var autoReduction = 0
    var level = 0.0 { didSet { if level != oldValue { applyEqualiser() } } }
    var autoLevel = true { didSet { if autoLevel != oldValue { applyEqualiser() } } }
    var bypass = false { didSet { if bypass != oldValue { applyEqualiser() } } }
    /// -1 for no vocals, 0 for the sound as it is, 1 for only vocals.
    var vocals = 0.0 { didSet { if vocals != oldValue { applyVocals() } } }
    /// Whether that changes only the display and leaves the sound alone.
    var vocalsShownOnly = false {
        didSet { if vocalsShownOnly != oldValue { eq_set_vocals_shown_only(engine, vocalsShownOnly); save() } }
    }
    /// Extra delay to the sound while the vocals are being separated, in seconds.
    private(set) var vocalsDelay = 0.0
    /// False if this Mac turns out not to offer voice isolation.
    private(set) var canSeparateVocals = true
    private(set) var userPresets: [Preset] = []
    static let responsePoints = 361

    // MARK: Display

    var view = SpectrumView.bars { didSet { save() } }
    var perOctave = 3 { didSet { save() } }
    var fall = FallSpeed.medium { didSet { save() } }
    var showOriginal = true { didSet { save() } }
    /// The lines left at recent peaks. Full screen never shows them.
    var showPeaks = true { didSet { save() } }
    /// On the curve, the last few seconds drifting away behind it.
    var showTrail = true { didSet { save() } }
    /// Piano keys along the frequency axis, and the notes marked across the picture.
    var showNotes = false { didSet { save() } }
    /// Bars and curve with the left channel going up from a line across the middle and the right one going down.
    var reflect = false { didSet { save() } }
    var isReflected: Bool { reflect && (view == .bars || view == .curve) }
    var keys: Metrics.Keys { !showNotes || view == .meters ? .none : view == .waterfall && waterfallDirection == .leftToRight ? .beside : .below }
    var barColours = BarColours.blue { didSet { save() } }
    var waterfallDirection = WaterfallDirection.leftToRight { didSet { save() } }
    var meterFace = MeterFace.lime { didSet { save() } }
    var meterZero = MeterZero.auto { didSet { save() } }

    @ObservationIgnored let fullScreen = FullScreenSpectrum()
    @ObservationIgnored let engine: OpaquePointer
    @ObservationIgnored let options: LaunchOptions
    @ObservationIgnored private let control = DispatchQueue(label: "uk.co.redbreva.spectrum-analyser.control")
    @ObservationIgnored nonisolated(unsafe) private var session: TapSession?   // touched only on the control queue
    @ObservationIgnored private var attempt = 0
    @ObservationIgnored private var hasHeardSound = false
    @ObservationIgnored private var following: [AudioObjectID] = []
    @ObservationIgnored private var connectedDevice = AudioObjectID(0)
    @ObservationIgnored private var listeningSince = Date()
    @ObservationIgnored private var startedConnecting = Date()
    @ObservationIgnored private var lastFrames: UInt64 = 0
    @ObservationIgnored private var stalledTicks = 0
    @ObservationIgnored private var ticks = 0
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private var activity: NSObjectProtocol?
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var setAside: (layout: BandLayout, gains: [Double], becameGains: [Double])?
    private static let settingsKey = "settings"

    init(options: LaunchOptions) {
        self.options = options
        engine = eq_create()!
        for l in BandLayout.allCases {
            for (i, f) in l.filterFrequencies.enumerated() { eq_define_filter(engine, Int32(l.firstFilter + i), f, l.q) }
        }
        eq_prepare(engine, 48000)
        if options.usesSavedSettings, let data = UserDefaults.standard.data(forKey: Self.settingsKey),
           let s = try? JSONDecoder().decode(SavedSettings.self, from: data) {
            isOn = s.isOn; sourceID = s.sourceID; sourceName = s.sourceName
            layout = s.layout; gains = s.gains; level = s.level; autoLevel = s.autoLevel; bypass = s.bypass; vocals = s.vocals; vocalsShownOnly = s.vocalsShownOnly
            view = s.view; perOctave = s.perOctave; fall = s.fall; showOriginal = s.showOriginal; showPeaks = s.showPeaks; barColours = s.barColours
            waterfallDirection = s.waterfallDirection; showTrail = s.showTrail; showNotes = s.showNotes; reflect = s.reflect
            meterFace = s.meterFace; meterZero = s.meterZero
            userPresets = s.presets
        }
        options.adjust(self)
        applyEqualiser()
        eq_set_vocals(engine, Float(vocals))
        eq_set_vocals_shown_only(engine, vocalsShownOnly)
    }

    // MARK: Connecting

    func start() {
        apps = AudioApp.all()
        var a = HAL.address(kAudioHardwarePropertyDefaultOutputDevice)
        AudioObjectAddPropertyListenerBlock(HAL.system, &a, .main) { [weak self] _, _ in
            // Several notices arrive for one change; let the device settle first.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                MainActor.assumeIsolated {
                    guard let self, self.isOn, HAL.defaultOutput != self.connectedDevice else { return }
                    self.reconnect()
                }
            }
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reconnect() }
        }
        let t = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
        RunLoop.main.add(t, forMode: .common)          // keeps going while a menu is open
        timer = t
        reconnect()
    }

    func shutDown() {
        saveNow()
        attempt += 1
        // While macOS is asking for permission the control queue is stuck until you answer. Do not
        // hang on the way out: if we simply leave, macOS removes the tap and restores the sound.
        let done = DispatchSemaphore(value: 0)
        control.async { [self] in session?.stop(); session = nil; done.signal() }
        _ = done.wait(timeout: .now() + 2)
    }

    func choose(_ app: AudioApp?) {
        guard app?.id != sourceID else { return }
        sourceID = app?.id
        sourceName = app?.name
        save()
        reconnect()
    }

    /// Stands in for a connection when pictures are made for the documentation.
    func pretendToRun(limiting: Bool = false) { self.limiting = limiting; status = .running; deviceName = "MacBook Air Speakers"; delay = 0.023 }

    func useSource(id: String) { sourceID = id; sourceName = id }

    var sourceTitle: String { sourceID == nil ? "All apps" : (sourceName ?? sourceID!) }

    private var sourceIsPlaying: Bool {
        sourceID == nil ? apps.contains { $0.isPlaying } : apps.contains { $0.id == sourceID && $0.isPlaying }
    }

    private var target: TapSession.Target? {
        guard let id = sourceID else { return .everything }
        guard let app = apps.first(where: { $0.id == id }) else { return nil }
        return .processes(app.processes)
    }

    func reconnect() {
        attempt += 1
        let mine = attempt
        needsPermission = false
        isBeingAsked = false
        limiting = false
        stalledTicks = 0
        startedConnecting = Date()
        connectedDevice = 0

        guard isOn, let target else {
            status = isOn ? .waitingForApp : .off
            following = []
            endActivity()
            control.async { [self] in session?.stop(); session = nil }
            return
        }
        if case .processes(let p) = target { following = p } else { following = [] }
        status = .starting
        // Silence the original only once sound has really arrived. Without permission macOS sends
        // silence, and muting then would leave the Mac with no sound at all.
        let mute = hasHeardSound, separate = vocals != 0
        nonisolated(unsafe) let engine = engine
        control.async { [self] in
            session?.stop()
            session = nil
            let result = Result { try TapSession(engine: engine, target: target, mute: mute, vocals: separate) }
            if case .success(let s) = result { session = s }
            DispatchQueue.main.async { MainActor.assumeIsolated { self.connected(mine, result, mute) } }
        }
    }

    private func connected(_ mine: Int, _ result: Result<TapSession, Error>, _ muted: Bool) {
        guard mine == attempt else { return }
        let wasAsked = isBeingAsked
        isBeingAsked = false
        switch result {
        case .success(let s):
            deviceName = s.outputName
            connectedDevice = s.outputDevice
            delay = s.delay
            sampleRate = s.sampleRate
            applyEqualiser()
            listeningSince = Date()
            status = muted ? .running : .listening
            if activity == nil {
                activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiatedAllowingIdleSystemSleep, .latencyCritical],
                                                                 reason: "Equalising live sound")
            }
        case .failure where wasAsked:
            // Core Audio gives up if the permission question stays open too long. Now it has been
            // answered, or will be asked again: either way, simply connect afresh.
            reconnect()
        case .failure(let e):
            status = .failed((e as? AudioFailure)?.message ?? e.localizedDescription)
            endActivity()
        }
    }

    private func endActivity() {
        if let a = activity { ProcessInfo.processInfo.endActivity(a) }
        activity = nil
    }

    private func tick() {
        ticks += 1
        if status == .listening, eq_heard_sound(engine) {
            hasHeardSound = true
            needsPermission = false
            status = .running
            let mine = attempt
            control.async { [self] in
                if session?.startMuting() == true { return }
                DispatchQueue.main.async { MainActor.assumeIsolated { if mine == self.attempt { self.reconnect() } } }
            }
        }
        if status == .starting, !isBeingAsked, Date().timeIntervalSince(startedConnecting) > 2.5 { isBeingAsked = true }
        if ticks % 4 == 0 {
            // With Auto Level on, the limiter only catches the first peaks while the level settles.
            let now = eq_take_limiter_gain(engine) < 0.98 && status == .running && !autoLevel
            if now != limiting { limiting = now }
            readAutoLevel()
            let extra = eq_vocals_delay(engine)
            if extra != vocalsDelay { vocalsDelay = extra }
        }
        if ticks % 20 == 0 { everySecond() }
        options.report(self, tick: ticks)
    }

    func readAutoLevel() {
        let now = Int(eq_auto_reduction(engine).rounded())
        if now != autoReduction { autoReduction = now }
    }

    private func everySecond() {
        let now = AudioApp.all()
        if now != apps { apps = now }
        guard isOn else { return }

        if case .processes(let p)? = target {
            if status == .waitingForApp { reconnect(); return }
            if p != following {
                following = p
                let mine = attempt
                control.async { [self] in
                    if session?.follow(p) == true { return }
                    DispatchQueue.main.async { MainActor.assumeIsolated { if mine == self.attempt { self.reconnect() } } }
                }
            }
        } else if target == nil, status != .waitingForApp {
            reconnect()                                   // the chosen app has quit
            return
        }

        guard status == .listening || status == .running else { return }
        if status == .listening {
            let missing = sourceIsPlaying && Date().timeIntervalSince(listeningSince) > 4
            if missing != needsPermission { needsPermission = missing }
        }
        // The device changed its sample rate, or stopped calling us.
        let frames = eq_frames(engine)
        stalledTicks = frames == lastFrames ? stalledTicks + 1 : 0
        lastFrames = frames
        if stalledTicks >= 3 || (connectedDevice != 0 && HAL.sampleRate(connectedDevice) != sampleRate) { reconnect() }
    }

    func openPrivacySettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AudioCapture")!)
    }

    // MARK: Equaliser

    var isFlat: Bool { gains.allSatisfy { $0 == 0 } }
    /// Whether what is shown differs from what came in.
    var isChangingSound: Bool { vocals != 0 || (!bypass && (!isFlat || level != 0)) }

    func setGain(_ band: Int, _ db: Double) {
        guard gains.indices.contains(band) else { return }
        let v = (min(max(db, EqualiserFit.range.lowerBound), EqualiserFit.range.upperBound) * 10).rounded() / 10
        guard gains[band] != v else { return }
        gains[band] = v
        applyEqualiser()
    }

    func setGains(_ g: [Double]) {
        guard g.count == layout.rawValue else { return }
        gains = g
        applyEqualiser()
    }

    func flatten() { gains = [Double](repeating: 0, count: layout.rawValue); level = 0; applyEqualiser() }

    /// Changes the number of sliders and keeps the shape. Changing back without touching anything
    /// restores the original positions exactly.
    func setLayout(_ new: BandLayout) {
        guard new != layout else { return }
        let old = (layout: layout, gains: gains)
        if let s = setAside, s.layout == new, s.becameGains == gains { gains = s.gains }
        else { gains = Preset.convert(gains, from: layout, to: new) }
        layout = new
        setAside = (old.layout, old.gains, gains)
        applyEqualiser()
    }

    private func applyEqualiser() {
        fit = EqualiserFit(layout: layout, sliders: gains, sampleRate: sampleRate)
        response = isFlat ? [Double](repeating: 0, count: Self.responsePoints)
                          : FrequencyAxis.points(Self.responsePoints).map(fit.responseDB)
        for l in BandLayout.allCases {
            for i in l.filterFrequencies.indices {
                eq_set_filter_gain(engine, Int32(l.firstFilter + i), l == layout ? Float(fit.filterGains[i]) : 0)
            }
        }
        eq_set_preamp(engine, Float(level))
        // It never needs to take off more than the sliders and Level can add.
        eq_set_auto_level(engine, autoLevel ? Float(max(0, response.max()! + level)) : 0)
        eq_set_bypass(engine, bypass)
        save()
    }

    // MARK: Vocals

    private func applyVocals() {
        eq_set_vocals(engine, Float(vocals))
        save()
        guard vocals != 0 else { return }
        // On the control queue, so that it never overlaps with connecting. Does nothing if it is ready.
        nonisolated(unsafe) let engine = engine
        control.async {
            if eq_load_vocals(engine) { return }
            DispatchQueue.main.async { MainActor.assumeIsolated { self.canSeparateVocals = false; self.vocals = 0 } }
        }
    }

    // MARK: Presets

    var currentPreset: Preset? {
        (Preset.builtIn + userPresets).first { $0.gains(for: layout) == gains }
    }

    func apply(_ p: Preset) {
        bypass = false
        if p.layout != layout, userPresets.contains(p) { setLayout(p.layout) }   // your own come back exactly
        setGains(p.gains(for: layout))
    }

    func savePreset(named name: String) {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty else { return }
        userPresets.removeAll { $0.name == n }
        userPresets.append(Preset(name: n, layout: layout, gains: gains))
        userPresets.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        save()
    }

    func deletePreset(_ p: Preset) { userPresets.removeAll { $0 == p }; save() }

    // MARK: Saving

    private func save() {
        guard options.usesSavedSettings else { return }
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            if !Task.isCancelled { self?.saveNow() }
        }
    }

    private func saveNow() {
        guard options.usesSavedSettings else { return }
        let s = SavedSettings(isOn: isOn, sourceID: sourceID, sourceName: sourceName, layout: layout, gains: gains,
                              level: level, autoLevel: autoLevel, bypass: bypass, vocals: vocals, vocalsShownOnly: vocalsShownOnly, view: view, perOctave: perOctave,
                              fall: fall, showOriginal: showOriginal, showPeaks: showPeaks, showTrail: showTrail, showNotes: showNotes, reflect: reflect, barColours: barColours,
                              waterfallDirection: waterfallDirection, meterFace: meterFace, meterZero: meterZero, presets: userPresets)
        if let d = try? JSONEncoder().encode(s) { UserDefaults.standard.set(d, forKey: Self.settingsKey) }
    }
}
