import SwiftUI

/// Takes the singing out of the music, or everything but the singing. In the middle it does nothing at all.
struct VocalsControl: View {
    @Bindable var model: AppModel
    private static let size = CGSize(width: 90, height: 18), thumb = CGSize(width: 9, height: 16)

    var body: some View {
        HStack(spacing: 8) {
            Text("Vocals").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.ink).fixedSize()
            Button { model.vocalsShownOnly.toggle() } label: {
                Image(systemName: model.vocalsShownOnly ? "eye.fill" : "speaker.wave.2.fill").font(.system(size: 12))
                    .foregroundStyle(model.vocalsShownOnly ? Theme.setting : Theme.inkSecond)
                    .frame(width: 18, height: 18).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(model.vocalsShownOnly ? "Changing the display only: the sound is left alone. Click to change the sound as well."
                  : "Changing the sound and the display. Click to change the display only and leave the sound alone.")
            .accessibilityLabel("Vocals on display only").accessibilityValue(model.vocalsShownOnly ? "On" : "Off")
            Canvas { c, size in
                let half = (size.width - Self.thumb.width) / 2, mid = size.width / 2, x = mid + half * model.vocals, y = size.height / 2
                c.fill(Path(roundedRect: CGRect(x: 0, y: y - 1.5, width: size.width, height: 3), cornerRadius: 1.5), with: .color(.white.opacity(0.16)))
                c.fill(Path(CGRect(x: mid - 0.5, y: y - 5, width: 1, height: 10)), with: .color(.white.opacity(0.4)))
                c.fill(Path(CGRect(x: min(mid, x), y: y - 1.5, width: abs(x - mid), height: 3)), with: .color(Theme.setting))
                c.fill(Path(roundedRect: CGRect(x: x - Self.thumb.width / 2, y: y - Self.thumb.height / 2, width: Self.thumb.width, height: Self.thumb.height), cornerRadius: 3),
                       with: .color(model.vocals == 0 ? Color(white: 0.75) : Theme.setting))
            }
            .frame(width: Self.size.width, height: Self.size.height)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { g in
                let half = (Self.size.width - Self.thumb.width) / 2
                set((g.location.x - Self.size.width / 2) / half)
            })
            .simultaneousGesture(TapGesture(count: 2).onEnded { model.vocals = 0 })
            .accessibilityRepresentation {
                Slider(value: Binding(get: { model.vocals }, set: { set($0) }), in: -1...1) { Text("Vocals") }
                    .accessibilityValue(title)
            }
            Text(title).font(.system(size: 12).monospacedDigit()).foregroundStyle(Theme.inkSecond)
                .fixedSize().frame(width: 76, alignment: .leading)
        }
        .fixedSize()
        .disabled(!model.canSeparateVocals).opacity(model.canSeparateVocals ? 1 : 0.4)
        .help(model.canSeparateVocals ? "Left takes the vocals out, right leaves only the vocals. Double-click for normal."
              : "macOS could not start its voice isolation")
    }

    /// Whole steps of 5%, with a wider stop in the middle so that normal is easy to find.
    private func set(_ v: Double) {
        let new = abs(v) < 0.08 ? 0 : (min(max(v, -1), 1) * 20).rounded() / 20
        if new != model.vocals { model.vocals = new }
    }

    private var title: String {
        let v = Int((abs(model.vocals) * 100).rounded())
        return switch model.vocals {
        case 0: "Normal"
        case ...(-1): "No vocals"
        case 1...: "Only vocals"
        case ..<0: "Vocals −\(v)%"
        default: "Music −\(v)%"
        }
    }
}
