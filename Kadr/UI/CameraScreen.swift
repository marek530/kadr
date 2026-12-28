import SwiftUI

struct CameraScreen: View {
    @EnvironmentObject private var model: CameraModel
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var store: ShotStore
    @Environment(\.scenePhase) private var scenePhase

    /// Off only in tests, which have no camera.
    private let startsCamera: Bool

    @State private var showsReview = false
    @State private var showsSettings = false
    @State private var showsExposure = false

    init(startsCamera: Bool = true) {
        self.startsCamera = startsCamera
    }

    var body: some View {
        VStack(spacing: 0) {
            topBar
            viewfinder
            Spacer(minLength: 8)
            LensPicker()
            Spacer(minLength: 8)
            bottomBar
        }
        .padding(.bottom, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.black)
        .overlay(alignment: .bottom) { notice }
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .task { await start() }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active: if !showsReview { Task { await start() } }
            case .background: model.stop()
            default: break
            }
        }
        .onChange(of: showsReview) { _, isShown in
            if isShown { model.stop() } else { Task { await start() } }
        }
        .fullScreenCover(isPresented: $showsReview) { ReviewScreen() }
        .sheet(isPresented: $showsSettings) { SettingsScreen() }
    }

    private func start() async {
        if startsCamera { await model.start() }
    }

    // MARK: Bars

    private var turn: Double { model.orientation.interfaceRotation }

    private var topBar: some View {
        HStack {
            if model.facts.hasFlash {
                IconButton(
                    symbol: model.flash.symbol, label: "Flash \(model.flash.rawValue)",
                    tint: model.flash == .off ? .white : Theme.action, rotation: turn
                ) { model.flash = model.flash.next }
            } else {
                Color.clear.frame(width: 44, height: 44)
            }
            Spacer()
            Button {
                withAnimation(.snappy) { showsExposure.toggle() }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "plusminus")
                    Text(model.bias, format: .number.precision(.fractionLength(1)).sign(strategy: .always(includingZero: false)))
                        .monospacedDigit()
                    if settings.autoExposure && !model.biasIsManual {
                        Text("Auto").foregroundStyle(.white.opacity(0.6))
                    }
                }
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(model.biasIsManual ? Theme.action : .white)
                .padding(.horizontal, 14)
                .frame(height: 44)
            }
            .buttonStyle(PressableStyle())
            .accessibilityLabel("Exposure")
            Spacer()
            IconButton(symbol: "gearshape.fill", label: "Settings", rotation: turn) { showsSettings = true }
        }
        .padding(.horizontal, 10)
        .frame(height: 50)
    }

    private var bottomBar: some View {
        HStack {
            LatestShotButton(rotation: turn) { showsReview = true }
            Spacer()
            ShutterButton(isReady: model.guidance.kind == .good, isBusy: model.isCapturing) { model.takePhoto() }
                .disabled(model.access != .ready)
            Spacer()
            Button { model.toggleCoach() } label: {
                VStack(spacing: 3) {
                    Image(systemName: "viewfinder")
                        .font(.system(size: 22, weight: .semibold))
                    Text(settings.coachOn ? "Coach on" : "Coach off")
                        .font(.system(size: 11, weight: .semibold))
                }
                .foregroundStyle(settings.coachOn ? Theme.ready : .white.opacity(0.7))
                .rotationEffect(.degrees(turn))
                .frame(width: 64, height: 56)
            }
            .buttonStyle(PressableStyle())
            .accessibilityLabel("Live coach")
            .accessibilityValue(settings.coachOn ? "On" : "Off")
        }
        .padding(.horizontal, 22)
        .frame(height: 88)
    }

    // MARK: Viewfinder

    private var viewfinder: some View {
        GeometryReader { proxy in
            ZStack {
                CameraPreview(
                    session: model.camera.session,
                    onLayer: { model.attach($0) },
                    onHardwareShutter: { model.takePhoto() }
                )
                .gesture(
                    SpatialTapGesture().onEnded { tap in
                        model.focus(atPreview: CGPoint(
                            x: tap.location.x / proxy.size.width, y: tap.location.y / proxy.size.height
                        ))
                    }
                )
                .simultaneousGesture(
                    MagnifyGesture()
                        .onChanged { model.pinch($0.magnification) }
                        .onEnded { _ in model.endPinch() }
                )
                .accessibilityLabel("Viewfinder")
                .accessibilityHint("Double tap to focus")

                if settings.showsGrid {
                    ThirdsGrid().stroke(.white.opacity(0.22), lineWidth: 0.7).allowsHitTesting(false)
                }
                if settings.coachOn { LevelLine(level: model.level) }
                focusMarks(in: proxy.size)
                GuidanceOverlay(guidance: model.guidance, orientation: model.orientation)
                Color.black.opacity(model.shutterBlink ? 1 : 0).allowsHitTesting(false)
                if settings.showsReadout, !model.readout.isEmpty { readout }
                statusCover
            }
            .overlay(alignment: .bottom) {
                if showsExposure { exposureSlider.padding(12).transition(.move(edge: .bottom).combined(with: .opacity)) }
            }
        }
        .aspectRatio(3.0 / 4, contentMode: .fit)
        .clipped()
    }

    @ViewBuilder
    private func focusMarks(in size: CGSize) -> some View {
        if let reticle = model.reticle {
            FocusMark(caption: reticle.canFocus ? nil : "Fixed focus at 0.5×", size: 78)
                .position(x: reticle.point.x * size.width, y: reticle.point.y * size.height)
                .id(reticle.id)
                .transition(.scale(scale: 1.35).combined(with: .opacity))
        } else if let point = model.autoFocusPoint {
            FocusMark(caption: nil, size: 54)
                .position(x: point.x * size.width, y: point.y * size.height)
                .transition(.opacity)
        }
    }

    private var readout: some View {
        Text(model.readout)
            .font(.system(size: 11, weight: .medium).monospacedDigit())
            .foregroundStyle(.white)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(.black.opacity(0.5), in: Capsule())
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            .padding(10)
            .allowsHitTesting(false)
    }

    private var exposureSlider: some View {
        HStack(spacing: 12) {
            Image(systemName: "sun.min.fill")
            Slider(
                value: Binding(get: { model.bias }, set: { model.setManualBias($0) }),
                in: -2...2
            )
            .tint(Theme.action)
            .accessibilityLabel("Exposure compensation")
            Image(systemName: "sun.max.fill")
            Button("Auto") { model.returnToAutomaticBias() }
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(model.biasIsManual ? Theme.action : .white.opacity(0.5))
                .disabled(!model.biasIsManual)
                .frame(minWidth: 40, minHeight: 44)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 16)
        .controlSurface(Capsule())
    }

    @ViewBuilder
    private var statusCover: some View {
        switch model.access {
        case .denied:
            StatusMessage(
                symbol: "camera.fill", title: "Camera access is off",
                message: "Kadr needs the camera to guide you and take photos."
            ) {
                Button("Open Settings") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                }
                .buttonStyle(.borderedProminent)
                .tint(Theme.action)
                .foregroundStyle(.black)
            }
        case .failed(let reason):
            StatusMessage(symbol: "exclamationmark.triangle.fill", title: "Camera unavailable", message: reason) {
                Button("Try again") { Task { await model.start() } }.buttonStyle(.bordered)
            }
        case .checking, .ready:
            if let problem = model.problem {
                StatusMessage(symbol: "pause.circle.fill", title: problem, message: nil) { EmptyView() }
            }
        }
    }

    @ViewBuilder
    private var notice: some View {
        if let text = model.notice {
            Text(text)
                .font(.system(size: 14, weight: .medium))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 18)
                .padding(.vertical, 12)
                .background(Theme.panel, in: RoundedRectangle(cornerRadius: 16))
                .padding(.horizontal, 24)
                .padding(.bottom, 108)
                .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }
}

private struct StatusMessage<Actions: View>: View {
    let symbol: String
    let title: String
    let message: String?
    @ViewBuilder let actions: Actions

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: symbol).font(.system(size: 34)).foregroundStyle(.white.opacity(0.7))
            Text(title).font(.title3.weight(.semibold))
            if let message {
                Text(message).font(.subheadline).foregroundStyle(.white.opacity(0.7))
            }
            actions.padding(.top, 6)
        }
        .multilineTextAlignment(.center)
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.panel)
    }
}

private struct FocusMark: View {
    let caption: String?
    let size: CGFloat

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.2)
            .stroke(.white.opacity(0.9), lineWidth: 1.5)
            .frame(width: size, height: size)
            .shadow(color: .black.opacity(0.5), radius: 2)
            .overlay(alignment: .bottom) {
                if let caption {
                    Text(caption)
                        .font(.system(size: 12, weight: .semibold))
                        .fixedSize()
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(.black.opacity(0.6), in: Capsule())
                        .offset(y: 30)
                }
            }
            .allowsHitTesting(false)
    }
}

/// The two real lenses, plus the reason when the other one would do better.
struct LensPicker: View {
    @EnvironmentObject private var model: CameraModel

    private var lenses: [Lens] { model.facts.hasUltraWide ? [.ultraWide, .wide] : [.wide] }
    private var active: Lens { model.zoom < 0.95 && model.facts.hasUltraWide ? .ultraWide : .wide }
    private var isBetween: Bool { abs(model.zoom - active.rawValue) > 0.04 }

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 8) {
                ForEach(lenses) { lens in
                    let isActive = lens == active
                    let isAdvised = model.lensAdvice?.lens == lens
                    Button { model.select(lens) } label: {
                        Text(caption(lens, isActive: isActive))
                            .font(.system(size: isActive ? 15 : 13, weight: .bold).monospacedDigit())
                            .foregroundStyle(isActive ? .black : .white)
                            .rotationEffect(.degrees(model.orientation.interfaceRotation))
                            .frame(width: 42, height: 42)
                            .background(isActive ? Color.white : Theme.panel, in: Circle())
                            .overlay { if isAdvised { Circle().stroke(Theme.action, lineWidth: 2.5).padding(-4) } }
                            .frame(width: 52, height: 52)
                    }
                    .buttonStyle(PressableStyle())
                    .accessibilityLabel(lens == .ultraWide ? "Ultra-wide lens, 0.5" : "Main lens, 1")
                    .accessibilityAddTraits(isActive ? .isSelected : [])
                }
            }
            Text(model.lensAdvice.map { "\($0.lens.label)×  \($0.reason)" } ?? (model.zoom > 1.05 ? "Digital zoom" : " "))
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(model.lensAdvice == nil ? .white.opacity(0.6) : Theme.action)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .padding(.horizontal, 20)
        }
    }

    private func caption(_ lens: Lens, isActive: Bool) -> String {
        guard isActive else { return lens.label }
        return isBetween ? String(format: "%.1f×", model.zoom) : "\(lens.label)×"
    }
}

struct ShutterButton: View {
    let isReady: Bool
    let isBusy: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle().stroke(isReady ? Theme.ready : .white, lineWidth: 4).frame(width: 76, height: 76)
                Circle().fill(isReady ? Theme.ready : .white).frame(width: 62, height: 62)
                    .scaleEffect(isBusy ? 0.86 : 1)
            }
            .animation(.snappy(duration: 0.2), value: isReady)
            .animation(.snappy(duration: 0.15), value: isBusy)
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel("Take photo")
    }
}

private struct LatestShotButton: View {
    @EnvironmentObject private var store: ShotStore
    let rotation: Double
    let action: () -> Void
    @State private var image: CGImage?

    private var shot: Shot? { store.shots.first }

    var body: some View {
        Button(action: action) {
            ZStack {
                RoundedRectangle(cornerRadius: 12).fill(Theme.panel)
                if let image, shot != nil {
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 54, height: 54)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                }
                if shot?.status == .enhancing {
                    RoundedRectangle(cornerRadius: 12).fill(.black.opacity(0.45))
                    ProgressView().tint(.white)
                }
            }
            .frame(width: 54, height: 54)
            .rotationEffect(.degrees(rotation))
            .frame(width: 64, height: 56)
        }
        .buttonStyle(PressableStyle())
        .disabled(shot == nil)
        .accessibilityLabel(shot?.status == .enhancing ? "Latest photo, enhancing" : "Latest photo")
        .task(id: "\(shot?.id.uuidString ?? "")\(shot?.enhancedName ?? "")") {
            guard let shot else { return }
            image = await ImageLoader.image(at: store.enhancedURL(shot) ?? store.originalURL(shot), longSide: 220)
        }
    }
}
