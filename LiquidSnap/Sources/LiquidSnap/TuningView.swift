import AppKit
import SnapCore
import SwiftUI

struct TuningView: View {
    @State var tuning: Tuning
    let onChange: (Tuning) -> Void
    @State private var copied = false

    var body: some View {
        Form {
            slider("Bridge distance", $tuning.bridgeDistance, 30...250)
            slider("Blend strength", $tuning.blendStrength, 1...60)
            slider("Rim width", $tuning.rimWidth, 1...16)
            slider("Glow", $tuning.glow, 0...1.5)
            slider("Corner radius", $tuning.cornerRadius, 0...30)
            slider("Gap", $tuning.gap, 0...30)
            slider("Spring response", $tuning.springResponse, 0.1...1)
            slider("Spring damping", $tuning.springDamping, 0.3...1)
            slider("Crossfade", $tuning.crossfade, 0...0.5)
            HStack {
                Button("Reset") { tuning = Tuning() }
                Button(copied ? "Copied" : "Copy as Swift Defaults") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(tuning.swiftDefaults, forType: .string)
                    copied = true
                }
            }
        }
        .padding()
        .frame(width: 440)
        .onChange(of: tuning) { _, new in copied = false; onChange(new) }
    }

    private func slider(_ name: String, _ value: Binding<Double>, _ range: ClosedRange<Double>) -> some View {
        LabeledContent(name) {
            HStack {
                Slider(value: value, in: range).accessibilityLabel(name)
                Text(value.wrappedValue, format: .number.precision(.fractionLength(2))).monospacedDigit().frame(width: 56, alignment: .trailing)
            }
        }
    }
}
