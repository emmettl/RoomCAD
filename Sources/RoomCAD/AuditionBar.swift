import AcousticCore
import AppKit
import Audition
import SwiftUI
import UniformTypeIdentifiers

/// Hearing the room, in one row beneath it: play, the clip, its waveform, and how much of the room is
/// mixed in. Less used choices are in a menu at the end.
struct AuditionBar: View {
    @Bindable var player: AuditionPlayer
    let sampleRate: Int
    /// The response the clip is played through, if any.
    let result: RoomResponse?
    /// Starts playback, generating a response first if there is none.
    let play: () -> Void
    /// Whether Play cannot work: there is no response and none can be generated.
    let busy: Bool

    private var active: Bool { player.isPlaying || player.isPreparing }

    var body: some View {
        HStack(spacing: 14) {
            Button {
                active ? player.pause() : play()
            } label: {
                Label(active ? "Pause" : "Play", systemImage: active ? "pause.fill" : "play.fill")
                    .labelStyle(.iconOnly)
                    .font(.title2)
                    .frame(width: 26, height: 26)
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.circle)
            .disabled(busy && !player.isPlaying)
            .help("Play or pause (Space). A response being updated takes over when it is ready.")
            VStack(alignment: .leading, spacing: 2) {
                // Until one is chosen, the player uses the first clip.
                Picker(
                    "Clip", selection: Binding(get: { player.clip?.id }, set: { player.clipID = $0 })
                ) {
                    ForEach(player.clips) { clip in Text(clip.name).tag(Optional(clip.id)) }
                }
                .labelsHidden()
                if let message = player.message {
                    Text(message).font(.caption).foregroundStyle(.red).lineLimit(2).help(message)
                } else if let clip = player.clip {
                    Text(clip.credit).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        .help(clip.credit)
                }
            }
            .frame(width: 190)
            AuditionWaveform(player: player).frame(minWidth: 120).frame(height: 52)
            VStack(spacing: 0) {
                Slider(value: $player.wetMix, in: 0...1) { Text("Room in the mix") }
                    .labelsHidden()
                HStack {
                    Text("Dry")
                    Spacer()
                    Text("In the room")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            .controlSize(.small)
            .frame(width: 140)
            .help("Balance between the clip as recorded and the clip in the room")
            Menu("Listening Options", systemImage: "ellipsis.circle") {
                Button("Back to Start", systemImage: "backward.end.fill") { player.seek(to: 0) }
                Button("Choose File…") { chooseFile() }
                Divider()
                Toggle("Match Loudness", isOn: $player.matchLoudness)
                Toggle("Loop", isOn: $player.loops)
            }
            .labelStyle(.iconOnly)
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help(
                "Matching loudness gives the dry and wet sounds equal energy. Without it, levels are physical: "
                    + "the dry sound is the source heard 1 m away in open air.")
        }
        .onAppear { player.prepareClips(sampleRate: sampleRate) }
        .onChange(of: sampleRate) { player.prepareClips(sampleRate: sampleRate) }
        .onChange(of: player.clipID) { player.clipSelected(result) }
    }

    private func chooseFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.audio]
        panel.message = "Choose a dry recording. It is mixed to mono and played through the room."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        player.addFile(url, sampleRate: sampleRate)
    }
}
