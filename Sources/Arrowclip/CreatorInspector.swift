import AVFoundation
import Combine
import ArrowclipCore
import SwiftUI

struct CreatorInspector: View {
    @Binding var edit: CreatorEdit
    let original: CreatorEdit
    let duration: Double
    let player: AVPlayer
    let preview: (CreatorEdit) -> Void
    let finish: (Bool) -> Void

    @State private var playhead = 0.0
    @State private var insertionError = false
    @FocusState private var focused: UUID?
    private let ticks = Timer.publish(every: 0.15, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Background").font(ArrowclipTheme.body(15, weight: .semibold))
                Picker("Background", selection: $edit.background) {
                    ForEach(CreatorEdit.Background.allCases, id: \.self) { Text($0.rawValue.capitalized) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .accessibilityLabel("Background")
                Divider()
                HStack {
                    Toggle("Captions", isOn: $edit.captionsEnabled)
                        .font(ArrowclipTheme.body(15, weight: .semibold)).toggleStyle(.switch).controlSize(.small)
                    Spacer()
                    Button("Add", systemImage: "plus", action: insert)
                        .help("Add caption at playhead")
                }
                Group {
                    Picker("Style", selection: $edit.style) {
                        ForEach(CreatorEdit.Style.allCases, id: \.self) { Text($0.rawValue.capitalized) }
                    }
                    Picker("Position", selection: $edit.position) {
                        ForEach(CreatorEdit.Position.allCases, id: \.self) { Text($0.rawValue.capitalized) }
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .disabled(!edit.captionsEnabled)
            }
            .padding(14)
            Divider()
            ScrollViewReader { scroll in
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach($edit.cues) { $cue in
                            row($cue).id(cue.id)
                        }
                    }
                    .padding(12)
                }
                .onChange(of: focused) { _, id in
                    guard let id, let cue = edit.cues.first(where: { $0.id == id }) else { return }
                    scroll.scrollTo(id, anchor: .center)
                    seek(cue)
                }
            }
            .overlay {
                if edit.cues.isEmpty {
                    ContentUnavailableView("No Captions", systemImage: "captions.bubble")
                }
            }
            Divider()
            VStack(alignment: .leading, spacing: 8) {
                if !edit.isValid(duration: duration) {
                    Text("Enter text and non-overlapping times between 0 and \(duration, specifier: "%.3f") seconds.")
                        .font(.caption).foregroundStyle(.red)
                } else if insertionError {
                    Text("Move the playhead into a gap or inside a caption to split it.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                HStack {
                    Button("Reset") { edit = original }.buttonStyle(.plain).disabled(edit == original)
                    Spacer()
                    Button("Cancel") { finish(false) }.buttonStyle(.plain)
                    Button("Save") { finish(true) }
                        .buttonStyle(ArrowclipActionStyle())
                        .disabled(!edit.isValid(duration: duration))
                }
            }
            .padding(12)
        }
        .onReceive(ticks) { _ in
            let seconds = player.currentTime().seconds
            if seconds.isFinite { playhead = seconds }
        }
        .onChange(of: edit) { _, new in
            insertionError = false
            if new.isValid(duration: duration) { preview(new) }
        }
    }

    private func seek(_ cue: CaptionCue) {
        guard cue.start >= 0, cue.start < duration else { return }
        player.pause()
        player.seek(to: CMTime(seconds: cue.start, preferredTimescale: 60000),
                    toleranceBefore: .zero, toleranceAfter: .zero)
    }

    private func row(_ binding: Binding<CaptionCue>) -> some View {
        let cue = binding.wrappedValue
        let active = cue.start <= playhead && playhead < cue.end
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Button {
                    seek(cue)
                } label: {
                    Image(systemName: active ? "play.circle.fill" : "play.circle")
                        .foregroundStyle(active ? ArrowclipTheme.signalText : ArrowclipTheme.muted)
                }
                .help("Go to caption")
                .disabled(cue.start < 0 || cue.start >= duration)
                timeField("Start", value: binding.start)
                Image(systemName: "arrow.right").font(.caption2).foregroundStyle(.secondary)
                timeField("End", value: binding.end)
                Text("s").foregroundStyle(.secondary)
                Spacer()
                Button {
                    edit.cues.removeAll { $0.id == cue.id }
                } label: { Image(systemName: "trash") }
                .help("Delete caption")
            }
            .buttonStyle(.borderless)
            TextField("Caption", text: binding.text, axis: .vertical)
                .font(ArrowclipTheme.body(14))
                .textFieldStyle(.plain)
                .lineLimit(1...5)
                .focused($focused, equals: cue.id)
        }
        .padding(10)
        .background(active ? ArrowclipTheme.selection : ArrowclipTheme.paper, in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).stroke(active ? ArrowclipTheme.coral : ArrowclipTheme.rule))
    }

    private func timeField(_ title: String, value: Binding<Double>) -> some View {
        TextField(title, value: value, format: .number.precision(.fractionLength(0...3)).grouping(.never))
            .font(.system(.caption, design: .monospaced))
            .frame(width: 72)
            .accessibilityLabel("\(title) in seconds")
    }

    private func insert() {
        player.pause()
        let time = player.currentTime().seconds
        guard let id = edit.insertCaption(at: time, duration: duration) else {
            insertionError = true
            return
        }
        edit.captionsEnabled = true
        focused = id
    }
}
