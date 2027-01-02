import AcousticCore
import AppKit
import RoomDocument
import SwiftUI
import UniformTypeIdentifiers

/// How a window shows its room.
enum RoomView: String, CaseIterable {
    case whole, seat, plan

    var title: String {
        switch self {
        case .whole: "Whole Room"
        case .seat: "From the Seat"
        case .plan: "Plan and Section"
        }
    }
}

/// One document window: the room, with listening controls beneath it. The inspector and the response's
/// charts and figures open from the toolbar.
struct RoomEditorView: View {
    @Binding var document: RoomCADFile
    let fileURL: URL?
    @State private var editor = RoomEditor()
    @State private var player = AuditionPlayer()
    /// Play as soon as a response arrives; set when Play is pressed before there is one.
    @State private var playWhenGenerated = false
    @State private var spaceKey = SpaceKeyMonitor()
    @State private var chart = Chart.envelope
    @State private var view = RoomView.whole
    @AppStorage("showsInspector") private var showsInspector = false
    @AppStorage("showsResponse") private var showsResponse = false
    /// The piece of air chosen in the inspector, outlined in the 3D view.
    @State private var selectedPiece: UUID?

    enum Chart { case envelope, spectrum, early }

    private var project: RoomProject { document.project }

    /// How long the inputs must stay the same before a preview is refined to full quality.
    static let refinementDelay = Duration.seconds(1.5)

    private struct Refinement: Equatable {
        var settings: RoomResponseSettings
        var needed: Bool
    }

    var body: some View {
        VStack(spacing: 0) {
            room.frame(maxWidth: .infinity, minHeight: 280, maxHeight: .infinity)
            if showsResponse {
                Divider()
                response.frame(height: 310)
            }
            Divider()
            listening
        }
        .frame(minWidth: 760)
        .inspector(isPresented: $showsInspector) {
            RoomInspector(project: $document.project, selectedPiece: $selectedPiece)
                .inspectorColumnWidth(min: 300, ideal: 340, max: 440)
        }
        .focusedSceneValue(\.roomView, $view)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Picker("View", selection: $view) {
                    ForEach(RoomView.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }
            ToolbarItemGroup {
                if editor.isGenerating {
                    ProgressView().controlSize(.small)
                    if let text = editor.progressText {
                        Text(text).font(.callout).monospacedDigit().foregroundStyle(.secondary)
                    }
                    Button("Cancel", systemImage: "stop.fill") { editor.cancel() }
                        .keyboardShortcut(".", modifiers: .command)
                } else {
                    Button("Generate", systemImage: "waveform") { generate() }
                        .keyboardShortcut("r", modifiers: .command)
                        .disabled(validationMessage != nil)
                }
                Button("Export WAV…", systemImage: "square.and.arrow.up") { exportWAV() }
                    .keyboardShortcut("e", modifiers: .command)
                    .disabled(project.result == nil)
                Toggle("Response", systemImage: "chart.xyaxis.line", isOn: $showsResponse)
                    .keyboardShortcut("r", modifiers: [.command, .option])
                    .help("Show or hide the response's charts and decay times")
                Toggle("Inspector", systemImage: "sidebar.trailing", isOn: $showsInspector)
                    .keyboardShortcut("i", modifiers: [.command, .option])
                    .help("Show or hide every setting of the room")
            }
        }
        .background(WindowReader(monitor: spaceKey))
        .onAppear { spaceKey.start { togglePlayback() } }
        .onDisappear {
            spaceKey.stop()
            editor.cancel()
            player.stop()
        }
        // Keep the response up to date: a quick preview shortly after the inputs change, then, once they
        // have stayed the same for a moment, the full-quality response.
        .task(id: project.settings) {
            guard !project.isResultCurrent else { return }
            await editor.regenerate(
                project.settings, quality: .preview, needed: { !project.isResultCurrent }, deliver: deliver)
        }
        .task(
            id: Refinement(
                settings: project.settings, needed: project.isResultCurrent && !project.isResultFinal)
        ) {
            guard project.isResultCurrent, !project.isResultFinal else { return }
            await editor.regenerate(
                project.settings, quality: .full, after: Self.refinementDelay,
                needed: { project.isResultCurrent && !project.isResultFinal }, deliver: deliver)
        }
        // Show the clip through the current room as soon as there is one.
        .task(id: project.result?.settings) {
            if let result = project.result { player.prepare(result) }
        }
        .task(id: project.result?.response.metadata.frameCount) {
            if editor.summary == nil { editor.summarize(project.result) }
        }
    }

    private var validationMessage: String? {
        do {
            try project.settings.validate()
            try project.export.validate()
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    @ViewBuilder
    private var room: some View {
        switch view {
        case .whole, .seat:
            RoomView3D(
                settings: $document.project.settings, place: view == .seat ? .seat : .outside,
                highlightedPiece: selectedPiece)
        case .plan:
            HStack(spacing: 0) {
                drawing(.plan)
                Divider()
                drawing(.elevation)
            }
        }
    }

    private var listening: some View {
        VStack(alignment: .leading, spacing: 6) {
            AuditionBar(
                player: player, sampleRate: project.settings.sampleRate, result: project.result,
                play: audition, busy: project.result == nil && validationMessage != nil)
            if let message = validationMessage ?? editor.message {
                Label(message, systemImage: "exclamationmark.circle").foregroundStyle(.red).font(.callout)
            } else {
                status.font(.caption).lineLimit(1)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private func drawing(_ projection: RoomProjection) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(projection.title).font(.caption.bold()).foregroundStyle(.secondary).padding(
                [.top, .leading], 8)
            RoomDrawing(settings: $document.project.settings, projection: projection)
        }
    }

    /// The response's charts, decay times and diagnostics.
    private var response: some View {
        Group {
            if let result = project.result, let summary = editor.summary {
                HStack(alignment: .top, spacing: 16) {
                    VStack(alignment: .leading, spacing: 4) {
                        Picker("Chart", selection: $chart) {
                            Text("Envelope").tag(Chart.envelope)
                            Text("Spectrum").tag(Chart.spectrum)
                            Text("Early").tag(Chart.early)
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .fixedSize()
                        switch chart {
                        case .envelope: EnvelopeChart(summary: summary)
                        case .spectrum:
                            SpectrumChart(summary: summary, crossover: result.diagnostics.waveCrossover)
                        case .early: EarlyChart(summary: summary)
                        }
                    }
                    .frame(minWidth: 260)
                    ScrollView {
                        VStack(alignment: .leading, spacing: 10) {
                            DecayTable(summary: summary, diagnostics: result.diagnostics)
                            DiagnosticsList(result: result)
                        }
                    }
                    .frame(width: 330)
                }
            } else if project.result == nil {
                Text("Generate a response to see its envelope and decay.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(12)
    }

    @ViewBuilder
    private var status: some View {
        if editor.isGenerating {
            Text(project.result == nil ? "Working out how the room sounds…" : "Updating the sound…")
                .foregroundStyle(.secondary)
        } else if project.result != nil {
            HStack(spacing: 12) {
                if project.isResultFinal {
                    Text("The sound is up to date").foregroundStyle(.secondary)
                } else if project.isResultCurrent {
                    Text("Preview quality; the full response follows when editing pauses").foregroundStyle(
                        .secondary)
                } else {
                    Text("Out of date: the inputs have changed since it was generated").foregroundStyle(
                        .orange)
                }
                if !project.retainsResult {
                    Text("Too large to keep in the document").foregroundStyle(.secondary)
                }
            }
        } else {
            Text("Press Play to hear the room").foregroundStyle(.secondary)
        }
    }

    private func generate() {
        editor.generate(project.settings, deliver: deliver)
    }

    private func deliver(_ result: RoomResponse) {
        document.project.result = result
        // Keeps playing, from the same point, with the new room.
        player.prepare(result, thenPlay: playWhenGenerated)
        playWhenGenerated = false
    }

    /// Space bar: pause if playing, otherwise play.
    private func togglePlayback() {
        if player.isPlaying || player.isPreparing {
            player.pause()
        } else if validationMessage == nil || project.result != nil {
            audition()
        }
    }

    /// Plays at once with the latest response, even while a newer one is generated; it takes over
    /// when it arrives.
    private func audition() {
        if let result = project.result {
            player.prepare(result, thenPlay: true)
        } else {
            playWhenGenerated = true
            if !editor.isGenerating { generate() }
        }
    }

    /// Exports the full-quality response, generating it first if the current one is a preview or out of
    /// date.
    private func exportWAV() {
        guard let result = project.result else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.wav]
        let base = fileURL?.deletingPathExtension().lastPathComponent ?? "Room"
        let suffix = result.settings.content == .reflectionsOnly ? "reflections" : "response"
        panel.nameFieldStringValue = "\(base) \(suffix).wav"
        panel.message = "The response's description is saved beside it as JSON."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let write = { (result: RoomResponse) in
            do {
                try project.export.conditioned(result).write(wav: url)
            } catch {
                editor.message = "Export failed: \(error.localizedDescription)"
            }
        }
        if project.isResultFinal {
            write(result)
        } else {
            editor.generate(project.settings, quality: .full) { result in
                deliver(result)
                write(result)
            }
        }
    }
}

extension FocusedValues {
    /// The front window's choice of view, for the View menu.
    @Entry var roomView: Binding<RoomView>?
}

/// The three views in the View menu, as Command-1 to Command-3.
struct RoomViewCommands: Commands {
    @FocusedValue(\.roomView) private var view

    var body: some Commands {
        CommandGroup(before: .toolbar) {
            ForEach(Array(RoomView.allCases.enumerated()), id: \.element) { index, choice in
                Button(choice.title) { view?.wrappedValue = choice }
                    .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: .command)
                    .disabled(view == nil)
            }
            Divider()
        }
    }
}
