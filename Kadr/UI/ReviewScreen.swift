import SwiftUI

/// Original against enhanced, with redo, save and share.
struct ReviewScreen: View {
    @EnvironmentObject private var model: CameraModel
    @EnvironmentObject private var store: ShotStore
    @Environment(\.dismiss) private var dismiss

    @State private var selection: Shot.ID?
    @State private var original: CGImage?
    @State private var enhanced: CGImage?
    @State private var asksToDelete = false

    private var shot: Shot? {
        if let selection, let match = store.shot(selection) { return match }
        return store.shots.first
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            comparison
            if let shot { details(shot) }
            filmstrip
            if let shot { actions(shot) }
        }
        .background(.black)
        .overlay(alignment: .top) {
            if let text = model.notice {
                Text(text)
                    .font(.system(size: 14, weight: .medium))
                    .multilineTextAlignment(.center)
                    .padding(14)
                    .background(Theme.panel, in: RoundedRectangle(cornerRadius: 16))
                    .padding(.top, 56)
                    .padding(.horizontal, 24)
            }
        }
        .preferredColorScheme(.dark)
        .task(id: "\(shot?.id.uuidString ?? "")\(shot?.enhancedName ?? "")") { await loadImages() }
        .confirmationDialog("Delete this photo from Kadr?", isPresented: $asksToDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) { deleteCurrent() }
        } message: {
            Text("Copies already saved to Photos stay there.")
        }
    }

    private func loadImages() async {
        guard let shot else { return }
        async let before = ImageLoader.image(at: store.originalURL(shot), longSide: 1800)
        var after: CGImage?
        if let url = store.enhancedURL(shot) { after = await ImageLoader.image(at: url, longSide: 1800) }
        let loaded = await before
        guard !Task.isCancelled else { return }
        original = loaded
        enhanced = after
    }

    private func deleteCurrent() {
        guard let shot else { return }
        let index = store.shots.firstIndex(of: shot) ?? 0
        store.delete(shot.id)
        if store.shots.isEmpty {
            dismiss()
        } else {
            selection = store.shots[min(index, store.shots.count - 1)].id
        }
    }

    // MARK: Parts

    private var header: some View {
        HStack {
            IconButton(symbol: "chevron.left", label: "Back to camera") { dismiss() }
            Spacer()
            if let shot {
                VStack(spacing: 1) {
                    Text(shot.scene.title).font(.system(size: 16, weight: .semibold))
                    Text(shot.date, format: .dateTime.day().month().hour().minute())
                        .font(.system(size: 12))
                        .foregroundStyle(.white.opacity(0.6))
                }
            }
            Spacer()
            IconButton(symbol: "trash", label: "Delete") { asksToDelete = true }
        }
        .padding(.horizontal, 10)
        .frame(height: 52)
    }

    @ViewBuilder
    private var comparison: some View {
        ZStack {
            if let original, let enhanced {
                CompareView(original: original, enhanced: enhanced)
            } else if let original {
                Image(decorative: original, scale: 1).resizable().scaledToFit()
            }
            if shot?.status == .enhancing {
                VStack(spacing: 10) {
                    ProgressView().tint(.white)
                    Text("Enhancing").font(.system(size: 14, weight: .semibold))
                }
                .padding(20)
                .background(.black.opacity(0.65), in: RoundedRectangle(cornerRadius: 18))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func details(_ shot: Shot) -> some View {
        VStack(spacing: 3) {
            Text(shot.status == .failed ? "Enhancement failed" : "\(shot.style.title) edit")
                .font(.system(size: 15, weight: .semibold))
            Text(shot.status == .failed ? "The original is safe. Try again below." : shot.changes.joined(separator: " · "))
                .font(.system(size: 13))
                .foregroundStyle(.white.opacity(0.7))
                .multilineTextAlignment(.center)
                .lineLimit(2, reservesSpace: true)
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 12)
    }

    private var filmstrip: some View {
        ScrollView(.horizontal) {
            LazyHStack(spacing: 6) {
                ForEach(store.shots) { item in
                    Button { selection = item.id } label: { FilmFrame(shot: item, isSelected: item.id == shot?.id) }
                        .buttonStyle(PressableStyle())
                }
            }
            .padding(.horizontal, 16)
        }
        .scrollIndicators(.hidden)
        .frame(height: 60)
    }

    private func actions(_ shot: Shot) -> some View {
        let isBusy = shot.status == .enhancing
        return HStack(spacing: 10) {
            Button {
                let style = shot.status == .failed ? shot.style : shot.style.next
                Task { await model.enhance(shot.id, style: style) }
            } label: {
                Label(shot.status == .failed ? "Try again" : "Redo as \(shot.style.next.title)",
                      systemImage: "arrow.triangle.2.circlepath")
                    .frame(maxWidth: .infinity, minHeight: 50)
            }
            .disabled(isBusy)

            Button {
                Task {
                    await model.saveOriginal(shot.id)
                    await model.saveEnhanced(shot.id)
                }
            } label: {
                let isSaved = shot.isCurrentStyleInPhotos && shot.originalInPhotos
                Label(isSaved ? "In Photos" : "Save", systemImage: isSaved ? "checkmark" : "square.and.arrow.down")
                    .frame(maxWidth: .infinity, minHeight: 50)
                    .foregroundStyle(isSaved ? Theme.ready : .white)
            }
            .disabled(isBusy || shot.status == .failed && shot.originalInPhotos
                      || shot.isCurrentStyleInPhotos && shot.originalInPhotos)

            if let url = store.enhancedURL(shot) {
                ShareLink(item: url) {
                    Image(systemName: "square.and.arrow.up").frame(width: 50, height: 50)
                }
                .accessibilityLabel("Share")
            }
        }
        .font(.system(size: 15, weight: .semibold))
        .labelStyle(.titleAndIcon)
        .buttonStyle(ActionStyle())
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }
}

private struct ActionStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .foregroundStyle(.white)
            .background(Theme.panel, in: Capsule())
            .opacity(configuration.isPressed ? 0.6 : isEnabled ? 1 : 0.75)
    }
}

private struct FilmFrame: View {
    @EnvironmentObject private var store: ShotStore
    let shot: Shot
    let isSelected: Bool
    @State private var image: CGImage?

    var body: some View {
        ZStack {
            Rectangle().fill(Theme.panel)
            if let image {
                Image(decorative: image, scale: 1).resizable().scaledToFill()
            }
        }
        .frame(width: 48, height: 48)
        .clipShape(RoundedRectangle(cornerRadius: 9))
        .overlay {
            RoundedRectangle(cornerRadius: 9).stroke(.white, lineWidth: isSelected ? 2.5 : 0)
        }
        .padding(2)
        .accessibilityLabel(Text("\(shot.scene.title), \(shot.date.formatted(date: .abbreviated, time: .shortened))"))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .task(id: shot.enhancedName) {
            image = await ImageLoader.image(at: store.enhancedURL(shot) ?? store.originalURL(shot), longSide: 180)
        }
    }
}

/// Drag anywhere to move the divider between the two versions.
struct CompareView: View {
    let original: CGImage
    let enhanced: CGImage
    @State private var split: CGFloat = 0.5

    var body: some View {
        GeometryReader { proxy in
            let size = fittedSize(in: proxy.size)
            ZStack(alignment: .leading) {
                Image(decorative: enhanced, scale: 1).resizable().frame(width: size.width, height: size.height)
                Image(decorative: original, scale: 1).resizable().frame(width: size.width, height: size.height)
                    .mask(alignment: .leading) { Rectangle().frame(width: size.width * split) }
                Rectangle()
                    .fill(.white)
                    .frame(width: 2, height: size.height)
                    .overlay {
                        Image(systemName: "arrow.left.and.right")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(.black)
                            .frame(width: 34, height: 34)
                            .background(.white, in: Circle())
                    }
                    .shadow(color: .black.opacity(0.4), radius: 3)
                    .offset(x: size.width * split - 1)
            }
            .frame(width: size.width, height: size.height)
            .overlay(alignment: .topLeading) { tag("Original").opacity(split > 0.22 ? 1 : 0) }
            .overlay(alignment: .topTrailing) { tag("Enhanced").opacity(split < 0.78 ? 1 : 0) }
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0).onChanged { drag in
                    split = (drag.location.x / size.width).clamped(0, 1)
                }
            )
            .position(x: proxy.size.width / 2, y: proxy.size.height / 2)
        }
        .accessibilityElement()
        .accessibilityLabel("Comparison of original and enhanced photo")
        .accessibilityValue("\(Int(split * 100)) percent original")
        .accessibilityAdjustableAction { direction in
            split = (split + (direction == .increment ? 0.25 : -0.25)).clamped(0, 1)
        }
    }

    private func fittedSize(in space: CGSize) -> CGSize {
        let width = CGFloat(enhanced.width)
        let height = CGFloat(enhanced.height)
        let scale = min(space.width / width, space.height / height)
        return CGSize(width: width * scale, height: height * scale)
    }

    private func tag(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(.black.opacity(0.55), in: Capsule())
            .padding(10)
            .animation(.easeOut(duration: 0.15), value: split)
    }
}
