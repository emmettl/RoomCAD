import AcousticCore
import SwiftUI

/// What a clicked surface is made of, and how much sound it takes in, with a way to change it.
struct SurfaceCard: View {
    let name: String
    /// In square metres.
    let area: Double
    let material: SurfaceMaterial
    let choose: (MaterialPreset) -> Void
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(name).font(.headline)
                Spacer()
                Button("Close", systemImage: "xmark", action: close)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .help("Stop showing this surface")
            }
            Menu(material.name) {
                ForEach(MaterialPresets.categories(of: MaterialPresets.absorption), id: \.self) { category in
                    Menu(category) {
                        ForEach(MaterialPresets.absorption.filter { $0.category == category }) { preset in
                            Button(preset.name) { choose(preset) }
                        }
                    }
                }
            }
            .accessibilityLabel("Material: \(material.name)")
            .help(
                "Give this surface a material with published absorption, and scattering where one is assigned"
            )
            Text("Sound absorbed, by pitch").font(.caption).foregroundStyle(.secondary)
            AbsorptionBars(absorption: material.absorption)
            Text(
                "\(area.formatted(.number.precision(.fractionLength(1)))) m², scattering "
                    + "\(Self.percent(material.scattering[4])) at 1 kHz"
            )
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(12)
        .frame(width: 260)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
    }

    static func percent(_ value: Double) -> String { "\(Int((value * 100).rounded()))%" }
}

/// A material's absorption in each octave band, as bars from nothing to all of the sound.
struct AbsorptionBars: View {
    let absorption: [Double]

    static func label(_ frequency: Int) -> String {
        frequency < 1000 ? "\(frequency)" : "\(frequency / 1000)k"
    }

    var body: some View {
        HStack(alignment: .bottom, spacing: 4) {
            ForEach(Array(zip(OctaveBands.nominalCentres, absorption)), id: \.0) { frequency, share in
                VStack(spacing: 3) {
                    Text("\(Int((share * 100).rounded()))").font(.caption2).monospacedDigit()
                    ZStack(alignment: .bottom) {
                        RoundedRectangle(cornerRadius: 2).fill(.quaternary)
                        RoundedRectangle(cornerRadius: 2).fill(.orange)
                            .frame(height: 56 * min(max(share, 0), 1))
                    }
                    .frame(height: 56)
                    Text(Self.label(frequency)).font(.caption2).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .accessibilityElement()
                .accessibilityLabel("\(frequency) hertz")
                .accessibilityValue("\(Int((share * 100).rounded())) percent absorbed")
            }
        }
    }
}
