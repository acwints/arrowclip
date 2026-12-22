import AVFoundation
import SwiftUI

struct TrimBar: View {
    let url: URL
    let duration: Double
    let playhead: Double
    @Binding var range: ClosedRange<Double>
    @State private var frames: [UIImage] = []
    @State private var origin: ClosedRange<Double>?
    private static let shortest = 0.5
    private static let handle: CGFloat = 20

    var body: some View {
        GeometryReader { space in
            let track = space.size.width - Self.handle * 2
            let left = position(range.lowerBound, in: track)
            let right = position(range.upperBound, in: track)
            ZStack(alignment: .topLeading) {
                HStack(spacing: 0) {
                    ForEach(frames.indices, id: \.self) { index in
                        Color.clear.overlay { Image(uiImage: frames[index]).resizable().scaledToFill() }.clipped()
                    }
                }
                .frame(width: track, height: space.size.height)
                .background(Theme.nightRaised)
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .offset(x: Self.handle)
                Theme.night.opacity(0.65).frame(width: left).offset(x: Self.handle)
                Theme.night.opacity(0.65).frame(width: track - right).offset(x: Self.handle + right)
                RoundedRectangle(cornerRadius: 8).stroke(Theme.onNight, lineWidth: 3)
                    .frame(width: right - left + Self.handle * 2 - 3, height: space.size.height - 3)
                    .offset(x: left + 1.5, y: 1.5)
                Capsule().fill(Theme.coral).frame(width: 3, height: space.size.height - 10)
                    .offset(x: Self.handle + position(min(max(playhead, range.lowerBound), range.upperBound), in: track) - 1.5, y: 5)
                grip("Start", at: left, height: space.size.height, track: track, isStart: true)
                grip("End", at: right + Self.handle, height: space.size.height, track: track, isStart: false)
            }
        }
        .task(id: url) { await loadFrames() }
    }

    private func position(_ time: Double, in width: CGFloat) -> CGFloat { duration > 0 ? width * time / duration : 0 }

    private func grip(_ name: String, at x: CGFloat, height: CGFloat, track: CGFloat, isStart: Bool) -> some View {
        Image(systemName: isStart ? "chevron.compact.left" : "chevron.compact.right")
            .font(.system(size: 18, weight: .bold))
            .foregroundStyle(Theme.night)
            .frame(width: Self.handle, height: height)
            .background(Theme.onNight, in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle().inset(by: -14))
            .offset(x: x)
            .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .global)
                .onChanged { drag in
                    let base = origin ?? range
                    origin = base
                    move(isStart, to: (isStart ? base.lowerBound : base.upperBound) + drag.translation.width / track * duration)
                }
                .onEnded { _ in origin = nil })
            .accessibilityElement()
            .accessibilityLabel(name)
            .accessibilityValue(clock(isStart ? range.lowerBound : range.upperBound))
            .accessibilityAdjustableAction { direction in
                let step = direction == .increment ? 0.5 : -0.5
                move(isStart, to: (isStart ? range.lowerBound : range.upperBound) + step)
            }
    }

    private func move(_ isStart: Bool, to time: Double) {
        let gap = min(Self.shortest, duration)
        range = isStart ? min(max(0, time), max(0, range.upperBound - gap))...range.upperBound
            : range.lowerBound...max(min(duration, time), min(duration, range.lowerBound + gap))
    }

    private func loadFrames() async {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 160, height: 160)
        var loaded: [UIImage] = []
        for index in 0..<8 {
            let time = CMTime(seconds: duration * (Double(index) + 0.5) / 8, preferredTimescale: 600)
            if let image = try? await generator.image(at: time).image { loaded.append(UIImage(cgImage: image)) }
        }
        frames = loaded
    }
}
