import AppKit
import SpectrumCore
import SwiftUI

@main
enum Launcher {
    @MainActor static let options = LaunchOptions(CommandLine.arguments)

    @MainActor static func main() {
        if let f = options.iconFile { exit(AppIcon.save(to: f) ? 0 : 1) }
        if let f = options.snapshotFolder { exit(Snapshot.save(to: f, options: options) ? 0 : 1) }
        SpectrumAnalyserApp.main()
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    @MainActor static var model: AppModel?
    func applicationDidFinishLaunching(_ n: Notification) {
        NSWindow.allowsAutomaticWindowTabbing = false
        MainActor.assumeIsolated { Self.model?.start() }
    }
    func applicationWillTerminate(_ n: Notification) { MainActor.assumeIsolated { Self.model?.shutDown() } }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

struct SpectrumAnalyserApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model: AppModel
    private let renderer: SpectrumRenderer?

    init() {
        let m = AppModel(options: Launcher.options)
        AppDelegate.model = m
        _model = State(initialValue: m)
        renderer = SpectrumRenderer(model: m)
    }

    var body: some Scene {
        Window("Spectrum Analyser", id: "main") { ContentView(model: model, renderer: renderer) }
            .windowStyle(.hiddenTitleBar)
            .defaultSize(width: 1240, height: 780)
            .commands {
                CommandGroup(before: .toolbar) {
                    ForEach(Array(SpectrumView.allCases.enumerated()), id: \.element) { i, v in
                        Button(v.title) { model.view = v }.keyboardShortcut(KeyEquivalent(Character("\(i + 1)")))
                    }
                    Divider()
                    Toggle("Show Notes", isOn: $model.showNotes).keyboardShortcut("n", modifiers: [.command, .shift]).disabled(model.view == .meters)
                    Toggle("Reflect Left and Right", isOn: $model.reflect).keyboardShortcut("r", modifiers: [.command, .shift])
                        .disabled(model.view != .bars && model.view != .curve)
                    Menu("Colours") { if model.view == .meters { MeterFacePicker(model: model) } else { BarColoursPicker(model: model) } }
                    Menu("Waterfall Direction") { WaterfallDirectionPicker(model: model) }
                    Divider()
                    Button(model.fullScreen.isOn ? "Leave Full Screen Spectrum" : "Full Screen Spectrum") { model.fullScreen.toggle() }
                        .keyboardShortcut("f", modifiers: [.command, .shift])
                }
                CommandMenu("Equaliser") {
                    Button(model.isOn ? "Turn Off" : "Turn On") { model.isOn.toggle() }.keyboardShortcut("p", modifiers: [.command, .shift])
                    Button(model.bypass ? "Use Equaliser" : "Bypass Equaliser") { model.bypass.toggle() }.keyboardShortcut("b")
                    Button("Flat") { model.flatten() }.keyboardShortcut("0")
                    Picker("Vocals", selection: $model.vocals) {
                        Text("No Vocals").tag(-1.0); Text("Normal").tag(0.0); Text("Only Vocals").tag(1.0)
                    }.disabled(!model.canSeparateVocals)
                    Toggle("Vocals on Display Only", isOn: $model.vocalsShownOnly).disabled(!model.canSeparateVocals)
                    Divider()
                    ForEach(Preset.builtIn.dropFirst()) { p in Button(p.name) { model.apply(p) } }
                }
                CommandGroup(replacing: .help) {}
            }
    }
}
