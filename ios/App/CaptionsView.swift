import ArrowclipCore
import SwiftUI

struct CaptionsView: View {
    @Binding var edit: CreatorEdit
    let clip: Clip
    let playback: Playback
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: CaptionCue.ID?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Toggle("Show Captions", isOn: $edit.captionsEnabled)
                    if edit.captionsEnabled {
                        Picker("Style", selection: $edit.style) {
                            ForEach(CreatorEdit.Style.allCases, id: \.self) { Text($0.rawValue.capitalized) }
                        }
                        Picker("Position", selection: $edit.position) {
                            ForEach(CreatorEdit.Position.allCases, id: \.self) { Text($0.rawValue.capitalized) }
                        }
                    }
                }
                if edit.captionsEnabled {
                    Section("Text") {
                        if edit.cues.isEmpty { Text("No speech found").foregroundStyle(Theme.onNightMuted) }
                        ForEach($edit.cues) { $cue in row($cue) }
                            .onDelete { edit.cues.remove(atOffsets: $0) }
                        if edit.cues != clip.info.originalEdit.cues {
                            Button("Reset Text") { edit.cues = clip.info.originalEdit.cues }
                        }
                    }
                }
            }
            .font(Theme.body())
            .scrollContentBackground(.hidden)
            .navigationTitle("Captions")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .onChange(of: focused) { _, id in
                if let cue = edit.cues.first(where: { $0.id == id }) { playback.preview(at: cue.start + 0.05) }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationBackground(Theme.nightRaised)
        .presentationBackgroundInteraction(.enabled(upThrough: .medium))
    }

    private func row(_ cue: Binding<CaptionCue>) -> some View {
        let active = cue.wrappedValue.start <= playback.time && playback.time < cue.wrappedValue.end
        return HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(clock(cue.wrappedValue.start)).font(.system(.footnote)).monospacedDigit().foregroundStyle(Theme.onNightMuted)
            TextField("Caption", text: cue.text, axis: .vertical).focused($focused, equals: cue.id)
        }
        .listRowBackground(active ? Theme.selection : nil)
    }
}
