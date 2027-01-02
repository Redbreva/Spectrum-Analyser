import SpectrumCore
import SwiftUI

/// The list of colour schemes, shared by the window and the View menu.
struct BarColoursPicker: View {
    @Bindable var model: AppModel
    var body: some View {
        Picker("Colours", selection: $model.barColours) {
            ForEach(BarColours.allCases, id: \.self) { c in
                Label { Text(c.title) } icon: { Image(nsImage: c.swatch) }.tag(c)
            }
        }.pickerStyle(.inline).labelsHidden()
    }
}

struct MeterFacePicker: View {
    @Bindable var model: AppModel
    var body: some View {
        Picker("Meter Colours", selection: $model.meterFace) {
            ForEach(MeterFace.allCases, id: \.self) { f in Label { Text(f.title) } icon: { Image(nsImage: f.swatch) }.tag(f) }
        }.pickerStyle(.inline).labelsHidden()
    }
}

struct WaterfallDirectionPicker: View {
    @Bindable var model: AppModel
    var body: some View {
        Picker("Waterfall Direction", selection: $model.waterfallDirection) {
            ForEach(WaterfallDirection.allCases, id: \.self) { Text($0.title).tag($0) }
        }.pickerStyle(.inline).labelsHidden()
    }
}

struct ContentView: View {
    @Bindable var model: AppModel
    let renderer: SpectrumRenderer?
    var still: CGImage?
    @State private var naming = false
    @State private var newName = ""

    var body: some View {
        let full = model.fullScreen
        VStack(spacing: 10) {
            if !full.isOn { soundBar }
            SpectrumPanel(model: model, renderer: renderer, still: still)
            if !full.isOn {
                equaliserBar
                EqualiserPanel(model: model).frame(minHeight: 190, idealHeight: 230, maxHeight: 280)
            }
        }
        .padding(full.isOn ? EdgeInsets() : EdgeInsets(top: 8, leading: 14, bottom: 14, trailing: 14))
        .frame(minWidth: 960, minHeight: 600)
        .overlay(alignment: .top) {
            if full.isOn && full.showsControls {
                soundBar.padding(.horizontal, 14).frame(height: FullScreenSpectrum.barHeight)
                    .background(Theme.window)
                    .overlay(alignment: .bottom) { Rectangle().fill(Theme.edge).frame(height: 1) }
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.2), value: full.showsControls)
        .background(Theme.window)
        .background(WindowFinder { full.attach($0) })
        .ignoresSafeArea()
        .preferredColorScheme(.dark)
        .tint(Theme.sound)
        .alert("Save Preset", isPresented: $naming) {
            TextField("Name", text: $newName)
            Button("Save") { model.savePreset(named: newName) }
            Button("Cancel", role: .cancel) {}
        } message: { Text("A preset with the same name is replaced.") }
    }

    // MARK: Sound

    private var soundBar: some View {
        HStack(spacing: 12) {
            Button { model.isOn.toggle() } label: {
                Image(systemName: "power").font(.system(size: 13, weight: .bold))
                    .foregroundStyle(model.isOn ? Theme.window : Theme.inkSecond)
                    .frame(width: 26, height: 26)
                    .background(model.isOn ? Theme.sound : Color.white.opacity(0.1), in: Circle())
            }
            .buttonStyle(.plain)
            .help(model.isOn ? "Turn off and leave the Mac’s sound untouched" : "Turn on")
            .accessibilityLabel(model.isOn ? "Turn off" : "Turn on")

            Menu {
                Button { model.choose(nil) } label: { Label("All apps", systemImage: "speaker.wave.2.fill") }
                let playing = model.apps.filter(\.isPlaying), quiet = model.apps.filter { !$0.isPlaying }
                if !playing.isEmpty { Section("Playing now") { ForEach(playing) { appButton($0) } } }
                if !quiet.isEmpty { Section("Open") { ForEach(quiet) { appButton($0) } } }
            } label: { Text(model.sourceTitle) }
            .fixedSize()
            .help("Which app to listen to and equalise")

            // Drops the less important parts when the window is narrow, instead of cutting a word short.
            ViewThatFits(in: .horizontal) {
                ForEach((1...statusParts.count).reversed(), id: \.self) { n in
                    Text(statusParts.prefix(n).joined(separator: "  ·  ")).lineLimit(1)
                }
            }
            .font(.system(size: 12).monospacedDigit()).foregroundStyle(Theme.inkSecond)
            Spacer(minLength: 8)

            if model.view == .bars {
                Picker("Detail", selection: $model.perOctave) {
                    Text("10 bars").tag(1); Text("31 bars").tag(3); Text("62 bars").tag(6); Text(model.showNotes ? "1 per note" : "124 bars").tag(12)
                }.fixedSize().labelsHidden().help("How finely the spectrum is divided")
            }
            let isMeters = model.view == .meters, colours = isMeters ? model.meterFace.title : model.barColours.title
            if !isMeters {
                Toggle(isOn: $model.showNotes) { Image(systemName: "pianokeys") }
                    .toggleStyle(.button)
                    .help(model.showNotes ? "Hide the notes (⇧⌘N)" : "Show where the notes are, with A4 at 440 Hz (⇧⌘N)")
                    .accessibilityLabel("Show notes")
            }
            Menu {
                if isMeters { MeterFacePicker(model: model) } else { BarColoursPicker(model: model) }
            } label: { Image(nsImage: isMeters ? model.meterFace.swatch : model.barColours.swatch) }
            .fixedSize().menuIndicator(.hidden)
            .help("Colours: \(colours)")
            .accessibilityLabel("Colours")
            .accessibilityValue(colours)
            Menu {
                if model.view == .waterfall {
                    Section("Time Runs") { WaterfallDirectionPicker(model: model) }
                } else if isMeters {
                    Picker("0 VU Is", selection: $model.meterZero) { ForEach(MeterZero.allCases, id: \.self) { Text($0.title).tag($0) } }.pickerStyle(.inline)
                } else {
                    Picker("Fall", selection: $model.fall) { ForEach(FallSpeed.allCases, id: \.self) { Text($0.title).tag($0) } }.pickerStyle(.inline)
                    Toggle("Show Original", isOn: $model.showOriginal)
                }
                if model.view == .curve { Toggle("Show Trail", isOn: $model.showTrail) }
                if model.view == .bars || model.view == .curve { Toggle("Reflect Left and Right", isOn: $model.reflect) }
                Toggle("Show Peak Hold", isOn: $model.showPeaks).disabled(model.fullScreen.isOn && !isMeters)
            } label: { Image(systemName: "slider.horizontal.3") }
            .fixedSize().menuIndicator(.hidden)
            .help(model.view == .waterfall ? "Which way time runs, and whether to show peak hold lines on the meters"
                  : isMeters ? "Which level reads 0 VU, and whether to show the second needle at the highest level lately"
                  : model.view == .curve ? "How fast the curve falls, and whether to show the original sound, the trail, peak hold lines, and left and right separately"
                  : "How fast the bars fall, and whether to show the original sound, peak hold lines, and left and right separately")
            .accessibilityLabel("Display options")
            Picker("View", selection: $model.view) {
                ForEach(SpectrumView.allCases, id: \.self) { Text($0.shortTitle).tag($0) }
            }.pickerStyle(.segmented).labelsHidden().fixedSize()
            Button { model.fullScreen.toggle() } label: {
                Image(systemName: model.fullScreen.isOn ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
            }
            .help(model.fullScreen.isOn ? "Back to the whole window (Esc)" : "Fill the screen with just the spectrum (⇧⌘F)")
            .accessibilityLabel(model.fullScreen.isOn ? "Leave full screen spectrum" : "Full screen spectrum")
        }
        .padding(.leading, 74)                    // clear of the window's own buttons
        .frame(height: 30)
    }

    private func appButton(_ app: AudioApp) -> some View {
        Button { model.choose(app) } label: {
            if let icon = app.icon { Label { Text(app.name) } icon: { Image(nsImage: Self.small(icon)) } } else { Text(app.name) }
        }
    }

    private static func small(_ icon: NSImage) -> NSImage {
        let i = icon.copy() as! NSImage
        i.size = NSSize(width: 16, height: 16)
        return i
    }

    private var statusParts: [String] {
        switch model.status {
        case .off: return ["Off"]
        case .starting: return ["Connecting…"]
        case .waitingForApp: return ["Waiting"]
        case .failed: return ["Not connected"]
        case .listening, .running:
            let rate = (model.sampleRate / 1000).formatted(.number.precision(.fractionLength(0...1)))
            return [model.deviceName, "\(rate) kHz", "\(Int(((model.delay + model.vocalsDelay) * 1000).rounded())) ms delay"]
        }
    }

    // MARK: Equaliser

    /// The two sides share the width equally, so the vocals stay put however the words beside them change.
    private var equaliserBar: some View {
        HStack(spacing: 12) {
            equaliserChoices.frame(maxWidth: .infinity, alignment: .leading)
            VocalsControl(model: model)
            levelChoices.frame(maxWidth: .infinity, alignment: .trailing)
        }
        .frame(height: 26)
    }

    private var equaliserChoices: some View {
        HStack(spacing: 12) {
            Toggle("Equaliser", isOn: Binding(get: { !model.bypass }, set: { model.bypass = !$0 }))
                .toggleStyle(.switch).controlSize(.small).tint(Theme.setting)
                .font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.ink)
                .help("Compare with the unequalised sound (⌘B)").fixedSize()

            Menu {
                Section("Presets") { ForEach(Preset.builtIn) { presetButton($0) } }
                if !model.userPresets.isEmpty {
                    Section("Yours") { ForEach(model.userPresets) { presetButton($0) } }
                    Menu("Delete") { ForEach(model.userPresets) { p in Button(p.name) { model.deletePreset(p) } } }
                }
                Divider()
                Button("Save As Preset…") { newName = ""; naming = true }
            } label: { Text(presetTitle) }
            .fixedSize().help("Presets")

            Button("Flat") { model.flatten() }.disabled(model.isFlat && model.level == 0).help("Return every slider to 0 (⌘0)").fixedSize()
        }
    }

    private var levelChoices: some View {
        HStack(spacing: 12) {
            if model.limiting {
                ViewThatFits(in: .horizontal) {
                    Label("Limiting peaks", systemImage: "exclamationmark.triangle.fill").fixedSize()
                    Label("Limiting peaks", systemImage: "exclamationmark.triangle.fill").labelStyle(.iconOnly)
                }
                    .font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.warning)
                    .help("The sound is louder than full scale, so peaks are being held back. Lower Level, or turn on Auto Level.")
            }
            Toggle(model.autoLevel && model.autoReduction > 0 && !model.bypass ? "Auto Level −\(model.autoReduction) dB" : "Auto Level", isOn: $model.autoLevel)
                .toggleStyle(.checkbox).fixedSize().font(.system(size: 12).monospacedDigit()).foregroundStyle(Theme.inkSecond)
                .help("Turns the sound down only when your settings would make it distort, and only as far as needed")
            Picker("Sliders", selection: Binding(get: { model.layout }, set: { model.setLayout($0) })) {
                ForEach(BandLayout.allCases, id: \.self) { Text($0.title).tag($0) }
            }.pickerStyle(.segmented).labelsHidden().fixedSize()
        }
    }

    /// Shortened if need be: a menu does not shorten its own title.
    private var presetTitle: String {
        let name = model.currentPreset?.name ?? "Custom"
        return name.count > 15 ? name.prefix(14).trimmingCharacters(in: .whitespaces) + "…" : name
    }

    private func presetButton(_ p: Preset) -> some View {
        Button { model.apply(p) } label: {
            if model.currentPreset == p { Label(p.name, systemImage: "checkmark") } else { Text(p.name) }
        }
    }
}
