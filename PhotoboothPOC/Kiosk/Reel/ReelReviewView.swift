import SwiftUI

/// Step 1 of the party reel: every Composite, GIF and Guestbook Message the Event has, in the order
/// they happened. Tap a tile to leave it out (or put it back); press and hold to look at it properly.
struct ReelReviewView: View {
    let model: ReelModel
    @State private var previewing: ReelSource?

    private let columns = [GridItem(.adaptive(minimum: 170, maximum: 240), spacing: 12)]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                summary
                kindControls
                if model.candidates.isEmpty {
                    Text("This Event has no photos, GIFs or messages yet. Test Sessions are never included.")
                        .foregroundStyle(.secondary)
                } else {
                    LazyVGrid(columns: columns, spacing: 12) {
                        ForEach(model.candidates, id: \.id) { source in
                            tile(source)
                        }
                    }
                    Text("Tap to leave out or put back. Press and hold to preview.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .padding(20)
        }
        .overlay {
            if let previewing {
                ReelItemPreview(source: previewing) { self.previewing = nil }
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.15), value: previewing?.id)
    }

    // MARK: summary

    private var summary: some View {
        let timeline = model.timeline
        return VStack(alignment: .leading, spacing: 4) {
            Text(model.eventName).font(.title2.bold())
            HStack(spacing: 16) {
                Label("\(timeline.photoCount) photos", systemImage: "photo.on.rectangle")
                Label("\(timeline.gifCount) GIFs", systemImage: "livephoto")
                Label("\(timeline.messageCount) messages", systemImage: "video")
                Label(ReelSheet.format(timeline.duration), systemImage: "clock")
                    .accessibilityIdentifier("reelLength")
            }
            .font(.subheadline).monospacedDigit()
            Text("\(model.includedCount) of \(model.candidates.count) in the reel, plus the title card.")
                .font(.footnote).foregroundStyle(.secondary)
                .accessibilityIdentifier("reelIncludedCount")
        }
    }

    private var kindControls: some View {
        VStack(spacing: 0) {
            ForEach(Array(ReelModel.kinds.enumerated()), id: \.offset) { offset, kind in
                let total = model.candidates.filter { $0.kind == kind.kind }.count
                if total > 0 {
                    if offset > 0 { Divider() }
                    HStack {
                        Label(kind.title, systemImage: kind.icon)
                        Spacer()
                        Text("\(model.includedCount(of: kind.kind)) of \(total)")
                            .foregroundStyle(.secondary).monospacedDigit()
                        Button("Select all") { model.setAll(kind.kind, included: true) }
                            .frame(minHeight: 44)
                            .accessibilityIdentifier("selectAll-\(kind.id)")
                        Button("None") { model.setAll(kind.kind, included: false) }
                            .frame(minWidth: 44, minHeight: 44)
                            .accessibilityIdentifier("selectNone-\(kind.id)")
                    }
                    .buttonStyle(.bordered)
                    .padding(.horizontal, 12).padding(.vertical, 4)
                }
            }
        }
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
    }

    // MARK: tiles

    private func tile(_ source: ReelSource) -> some View {
        let included = model.isIncluded(source)
        return ZStack {
            Color.clear.aspectRatio(4 / 3, contentMode: .fit)
                .overlay { ReelThumbnailView(source: source) }
                .clipped()
                .saturation(included ? 1 : 0)
                .opacity(included ? 1 : 0.35)
            VStack {
                HStack(alignment: .top) {
                    badge(ReelModel.kind(of: source.kind))
                    Spacer()
                    Image(systemName: included ? "checkmark.circle.fill" : "xmark.circle.fill")
                        .font(.system(size: 26))
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, included ? Color.yellow : Color.red)
                        .shadow(radius: 2)
                }
                Spacer()
                HStack(alignment: .bottom) {
                    Text(source.date, style: .time).font(.caption2.weight(.medium))
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(.black.opacity(0.55), in: Capsule())
                    Spacer()
                    if source.kind != .photo {
                        Text(Self.clock(source.duration)).font(.caption2.weight(.semibold)).monospacedDigit()
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(.black.opacity(0.55), in: Capsule())
                    }
                }
                .foregroundStyle(.white)
            }
            .padding(8)
        }
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay {
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(included ? Color.yellow : Color.secondary.opacity(0.4), lineWidth: included ? 3 : 1)
        }
        .contentShape(RoundedRectangle(cornerRadius: 10))
        .onTapGesture { model.toggle(source) }
        .onLongPressGesture(minimumDuration: 0.4) { previewing = source }
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel("\(ReelModel.kind(of: source.kind).single), \(included ? "in the reel" : "left out")")
        .accessibilityHint("Double-tap to \(included ? "leave out" : "put back")")
        .accessibilityIdentifier("reelTile")
    }

    private func badge(_ kind: ReelModel.KindInfo) -> some View {
        Label(kind.single, systemImage: kind.icon)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 7).padding(.vertical, 3)
            .background(.black.opacity(0.55), in: Capsule())
    }

    private static func clock(_ seconds: Double) -> String {
        let total = Int(seconds.rounded())
        return "\(total / 60):" + String(format: "%02d", total % 60)
    }
}
