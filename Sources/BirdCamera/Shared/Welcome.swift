import SwiftUI

/// What the app is for, in three screens: at the first start, and again from the settings.
struct Welcome: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Opened from the settings, by someone who has seen it.
    var isAgain = false
    let onEnd: () -> Void
    @State private var page = 0
    /// How far a finger has taken the page.
    @GestureState(resetTransaction: Transaction(animation: .snappy(duration: 0.35))) private var pull: CGFloat = 0
    private static let count = 3
    private var isLast: Bool { page == Self.count - 1 }

    var body: some View {
        VStack(spacing: 0) {
            GeometryReader { place in
                let edges = place.safeAreaInsets, width = place.size.width + edges.leading + edges.trailing
                // Placed by their number rather than scrolled: whole again at once when the device is turned.
                HStack(spacing: 0) {
                    ForEach(0..<Self.count, id: \.self) { index in
                        WelcomePage(index: index, isCurrent: index == page, size: place.size, edges: edges)
                            .frame(width: width, height: place.size.height + edges.top)
                            .accessibilityHidden(index != page)
                    }
                }
                .offset(x: pull - CGFloat(page) * width)
                .frame(width: width, alignment: .leading).clipped().contentShape(.rect)
                .simultaneousGesture(swipe(width))
                .ignoresSafeArea(edges: [.top, .horizontal])
            }
            bar
        }
        #if os(macOS)
        .frame(width: 600, height: 550)
        #else
        .background(Color(.systemBackground))
        .overlay(alignment: .topTrailing) {
            if !isLast || isAgain { Button(isAgain ? "Close" : "Skip", action: onEnd).buttonStyle(.glass).dynamicTypeSize(...DynamicTypeSize.accessibility1).padding(.horizontal, 20).padding(.top, 8) }
        }
        #endif
    }

    private func swipe(_ width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 14)
            .updating($pull) { drag, pull, _ in
                let (x, y) = (drag.translation.width, drag.translation.height)
                guard pull != 0 || abs(x) > abs(y) else { return }  // up and down is for the text
                pull = (x > 0 && page == 0) || (x < 0 && isLast) ? x / 4 : x
            }
            .onEnded { drag in
                let x = drag.predictedEndTranslation.width
                guard abs(drag.translation.width) > abs(drag.translation.height), abs(x) > width * 0.35 else { return }
                withAnimation(.snappy(duration: 0.35)) { page = min(max(page + (x < 0 ? 1 : -1), 0), Self.count - 1) }
            }
    }

    private func goOn() {
        if isLast { onEnd() } else { withAnimation(reduceMotion ? nil : .snappy(duration: 0.45)) { page += 1 } }
    }

    private var title: String { !isLast ? "Continue" : isAgain ? "Done" : "Get Started" }

    private var dots: some View {
        HStack(spacing: 8) {
            ForEach(0..<Self.count, id: \.self) { Circle().fill($0 == page ? Color.primary : Color.secondary.opacity(0.35)).frame(width: 7, height: 7) }
        }
        .accessibilityElement().accessibilityLabel("Page \(page + 1) of \(Self.count)")
    }

    private var bar: some View {
        #if os(macOS)
        ZStack {
            dots
            HStack {
                if !isLast || isAgain { Button(isAgain ? "Close" : "Skip", role: .cancel, action: onEnd).keyboardShortcut(.cancelAction) }
                Spacer()
                Button(title, action: goOn).keyboardShortcut(.defaultAction)
            }
        }
        .controlSize(.large).padding(20)
        #else
        VStack(spacing: 18) {
            dots
            Button(action: goOn) { Text(title).font(.headline).frame(maxWidth: 340).padding(.vertical, 8) }.buttonStyle(.glassProminent)
        }
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
        .padding(.horizontal, 24).padding(.top, 10).padding(.bottom, 12)
        #endif
    }
}

private struct WelcomePage: View {
    @Environment(\.dynamicTypeSize) private var textSize
    let index: Int
    let isCurrent: Bool
    let size: CGSize
    /// The picture goes up behind the clock, and to the sides of an iPhone on its side.
    let edges: EdgeInsets

    var body: some View {
        // On an iPhone on its side, the picture goes next to the text.
        if size.width > size.height * 1.3, size.height < 420 {
            HStack(spacing: 0) { scene.frame(width: edges.leading + size.width * 0.5); words.padding(.top, edges.top + 20).padding(.trailing, edges.trailing) }
        } else {
            VStack(spacing: 0) { scene.frame(height: edges.top + size.height * (textSize.isAccessibilitySize ? 0.3 : index == 2 ? 0.5 : 0.58)); words }
        }
    }

    @ViewBuilder private var scene: some View {
        Group {
            switch index {
            case 0: VisitorsScene(isCurrent: isCurrent)
            case 1: CaptureScene(isCurrent: isCurrent)
            default: ConnectScene(isCurrent: isCurrent)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity).clipped()
    }

    private var words: some View {
        ScrollView {
            VStack(alignment: index == 2 ? .leading : .center, spacing: 12) {
                Text(title).font((isRoomy ? Font.largeTitle : .title).bold()).multilineTextAlignment(.center).frame(maxWidth: .infinity).accessibilityAddTraits(.isHeader)
                switch index {
                case 0:
                    Text("Birds rarely wait while you fetch a camera. Yours takes the photos and videos by itself, and this app shows them on your \(deviceName).").modifier(Explains())
                case 1:
                    Text("Your camera is a small Raspberry Pi with free software, My Naturewatch Camera. When something moves, it takes a picture. This app brings it over your Wi\u{2011}Fi, never through the internet.").modifier(Explains())
                    Text(deviceName == "Mac" ? "Click the bird to try it." : "Tap the bird to try it.").fontWeight(.medium)
                default:
                    step("powerplug", "Turn on your camera. It needs about two minutes to start.")
                    step("wifi", "Use the same Wi\u{2011}Fi as the camera.")
                    step("hand.raised", "If your \(deviceName) asks about devices on your network, choose Allow. That's how the app reaches the camera.")
                    Link("No camera yet? See how to build one", destination: URL(string: "https://mynaturewatch.net/make")!).frame(maxWidth: .infinity).padding(.top, 4)
                }
            }
            .font(isRoomy ? .title3 : .body).frame(maxWidth: isRoomy ? 600 : 480).padding(.horizontal, 28).padding(.top, 24).padding(.bottom, 8).frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    /// An iPad's whole screen.
    private var isRoomy: Bool { size.width > 700 && size.height > 700 }

    private var title: String { ["See Who Came to Visit", "Something Moves, and Click!", "Ready for the First Bird?"][index] }

    private func step(_ symbol: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            Image(systemName: symbol).foregroundStyle(.tint).frame(width: 26).accessibilityHidden(true)
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
    }

    private struct Explains: ViewModifier {
        func body(content: Content) -> some View { content.foregroundStyle(.secondary).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true) }
    }
}

// MARK: The three pictures

/// Places things from the middle, in the same unit whatever the size of the picture.
private struct Scene<Content: View>: View {
    let season: GardenBackdrop.Season
    @ViewBuilder let content: (CGFloat) -> Content

    var body: some View {
        GeometryReader { place in
            ZStack { content(min(place.size.width / 390, place.size.height / 330)) }
                .frame(width: place.size.width, height: place.size.height)
                .background { GardenBackdrop(season: season) }
        }
    }
}

private struct Branch: View {
    let unit: CGFloat
    var body: some View {
        Capsule().fill(LinearGradient(colors: [Color(hex: 0x6b5240), Color(hex: 0x3f2f23)], startPoint: .top, endPoint: .bottom)).frame(height: 13 * unit).accessibilityHidden(true)
    }
}

/// Three birds on a branch: each says its name when it's tapped.
private struct VisitorsScene: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let isCurrent: Bool
    @State private var landed: Set<DrawnBird> = []
    @State private var named: DrawnBird?
    @State private var hops: [DrawnBird: Int] = [:]
    private static let birds: [(bird: DrawnBird, x: CGFloat, size: CGFloat, looksLeft: Bool)] = [(.great, -118, 112, false), (.robin, 4, 124, false), (.blue, 126, 100, true)]

    var body: some View {
        Scene(season: .autumn) { unit in
            Branch(unit: unit).rotationEffect(.degrees(-2)).offset(y: 92 * unit).padding(.horizontal, -20)
            ForEach(Self.birds, id: \.bird) { one in
                let here = landed.contains(one.bird), y = 90 - one.x * 0.035
                Button { greet(one.bird) } label: {
                    BirdFigure(bird: one.bird).frame(width: one.size * unit).scaleEffect(x: one.looksLeft ? -1 : 1).contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(one.bird.name)
                .modifier(Hop(count: hops[one.bird, default: 0], height: reduceMotion ? 0 : 20 * unit))
                .overlay(alignment: .top) {
                    if named == one.bird {
                        Text(one.bird.name).font(.callout.weight(.semibold)).foregroundStyle(Color(hex: 0x3a2a1c)).fixedSize()
                            .padding(.horizontal, 12).padding(.vertical, 6).background(.white.opacity(0.92), in: .capsule)
                            .offset(y: -44).transition(.scale(scale: 0.7, anchor: .bottom).combined(with: .opacity)).accessibilityHidden(true)
                    }
                }
                .offset(x: (one.x + (here || reduceMotion ? 0 : one.looksLeft ? 260 : -360)) * unit, y: (y - one.size / BirdFigure.ratio / 2 - (here || reduceMotion ? 0 : 190)) * unit)
                .opacity(here ? 1 : 0)
            }
        }
        .task {
            for one in Self.birds {
                try? await Task.sleep(for: .milliseconds(260))
                withAnimation(.spring(duration: 0.8, bounce: 0.18)) { _ = landed.insert(one.bird) }
            }
            try? await Task.sleep(for: .milliseconds(900))
            if named == nil, !Task.isCancelled { greet(.robin) }
        }
    }

    private func greet(_ bird: DrawnBird) {
        hops[bird, default: 0] += 1
        withAnimation(.spring(duration: 0.35, bounce: 0.4)) { named = bird }
    }
}

private struct Hop: ViewModifier {
    let count: Int
    let height: CGFloat
    func body(content: Content) -> some View {
        content.keyframeAnimator(initialValue: CGFloat(0), trigger: count) { view, y in view.offset(y: y) } keyframes: { _ in
            CubicKeyframe(-height, duration: 0.16)
            CubicKeyframe(0, duration: 0.16)
            CubicKeyframe(-height * 0.35, duration: 0.1)
            CubicKeyframe(0, duration: 0.1)
        }
    }
}

/// The bird moves, the camera takes its picture, and the picture goes to the device.
private struct CaptureScene: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private enum Step { case waiting, taking, sending, arriving }
    let isCurrent: Bool
    @State private var visitor = 0
    @State private var isHere = true
    @State private var hops = 0
    @State private var step = Step.waiting
    @State private var taken: [DrawnBird] = []
    @State private var playing: Task<Void, Never>?
    private var bird: DrawnBird { DrawnBird.allCases[visitor % DrawnBird.allCases.count] }

    var body: some View {
        Scene(season: .spring) { unit in
            Rectangle().fill(LinearGradient(colors: [Color(hex: 0x4a3829), Color(hex: 0x715844), Color(hex: 0x3f2f23)], startPoint: .leading, endPoint: .trailing))
                .frame(width: 74 * unit).offset(x: 104 * unit).accessibilityHidden(true)
            Branch(unit: unit).frame(width: 900 * unit).offset(x: -360 * unit, y: 84 * unit)
            CameraBox(unit: unit, isTaking: step == .taking).offset(x: 104 * unit, y: -58 * unit)
            DeviceFigure(unit: unit, pictures: taken).offset(x: 104 * unit, y: 84 * unit)
            Button(action: play) { BirdFigure(bird: bird).frame(width: 150 * unit).contentShape(.rect) }
                .buttonStyle(.plain).modifier(Hop(count: hops, height: reduceMotion ? 0 : 22 * unit))
                .offset(x: (isHere || reduceMotion ? -96 : -360) * unit, y: (80 - 150 / BirdFigure.ratio / 2 - (isHere || reduceMotion ? 0 : 150)) * unit)
                .opacity(isHere ? 1 : 0)
                .accessibilityLabel("\(bird.name), take its picture")
            if step == .sending || step == .arriving {
                Snapshot(bird: bird, width: 62 * unit).shadow(radius: 4 * unit, y: 2 * unit)
                    .scaleEffect(step == .arriving ? 0.45 : 1)
                    .offset(x: (step == .arriving ? 104 : 30) * unit, y: (step == .arriving ? 70 : -40) * unit)
                    .transition(.asymmetric(insertion: .scale(scale: 0.2).combined(with: .opacity), removal: .opacity))
                    .accessibilityHidden(true).allowsHitTesting(false)
            }
        }
        .task(id: isCurrent) {
            guard isCurrent, taken.isEmpty else { return }
            try? await Task.sleep(for: .milliseconds(900))
            if !Task.isCancelled { play() }
        }
        .onDisappear { playing?.cancel() }
    }

    private func play() {
        guard step == .waiting, isHere else { return }
        hops += 1
        playing = Task {
            func wait(_ time: Int) async { try? await Task.sleep(for: .milliseconds(time)) }
            await wait(280)
            withAnimation(.easeOut(duration: 0.12)) { step = .taking }
            await wait(260)
            withAnimation(.spring(duration: 0.4, bounce: 0.3)) { step = .sending }
            await wait(750)
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.55)) { step = .arriving }
            await wait(reduceMotion ? 50 : 520)
            let arrived = bird
            withAnimation(.easeOut(duration: 0.2)) { step = .waiting; taken = (taken + [arrived]).suffix(6) }
            await wait(500)
            // The next one comes: there are six to meet.
            withAnimation(.easeIn(duration: 0.3)) { isHere = false }
            await wait(380)
            visitor += 1
            withAnimation(.spring(duration: 0.7, bounce: 0.15)) { isHere = true }
        }
    }
}

/// What's left to do: the camera and the device, on the same Wi-Fi.
private struct ConnectScene: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let isCurrent: Bool

    var body: some View {
        Scene(season: .winter) { unit in
            Group {
                Branch(unit: unit).offset(y: 92 * unit).padding(.horizontal, -20)
                CameraBox(unit: unit, isTaking: false).offset(x: -104 * unit, y: 48 * unit)
                BirdFigure(bird: .robin).frame(width: 92 * unit).offset(x: -108 * unit, y: -18 * unit)
                Image(systemName: "wifi").font(.system(size: 54 * unit, weight: .semibold)).foregroundStyle(.white)
                    .symbolEffect(.variableColor.iterative, options: .repeating, isActive: isCurrent && !reduceMotion).offset(y: 24 * unit)
                DeviceFigure(unit: unit, pictures: [.robin, .great, .blue, .gold]).offset(x: 108 * unit, y: (88 - DeviceFigure.height / 2) * unit)
            }
            .accessibilityHidden(true)
        }
    }
}

/// The home-made camera: a green box with an eye.
private struct CameraBox: View {
    let unit: CGFloat
    let isTaking: Bool

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 12 * unit).fill(LinearGradient(colors: [Color(hex: 0x3d8560), Color(hex: 0x28573f)], startPoint: .top, endPoint: .bottom))
            Circle().fill(Color(hex: 0x14181b)).frame(width: 46 * unit)
            Circle().fill(RadialGradient(colors: [Color(hex: 0x6fa8d6), Color(hex: 0x1b2c3d)], center: UnitPoint(x: 0.35, y: 0.3), startRadius: 0, endRadius: 16 * unit)).frame(width: 28 * unit)
            Circle().fill(.white.opacity(0.85)).frame(width: 6 * unit).offset(x: -6 * unit, y: -6 * unit)
            Circle().fill(Color(hex: 0xff5a4e)).frame(width: 7 * unit).offset(x: 36 * unit, y: -26 * unit)
            Circle().strokeBorder(.white, lineWidth: 4 * unit).frame(width: 60 * unit).opacity(isTaking ? 1 : 0).scaleEffect(isTaking ? 1 : 0.7)
        }
        .frame(width: 96 * unit, height: 76 * unit).compositingGroup().shadow(color: .black.opacity(0.3), radius: 5 * unit, y: 3 * unit)
        .accessibilityHidden(true)
    }
}

/// An iPhone, an iPad or a Mac: the one this runs on, with the pictures it has received.
private struct DeviceFigure: View {
    let unit: CGFloat
    let pictures: [DrawnBird]

    @MainActor private static var size: CGSize {
        switch deviceName {
        case "Mac": CGSize(width: 138, height: 92)
        case "iPad": CGSize(width: 98, height: 126)
        default: CGSize(width: 74, height: 136)
        }
    }
    @MainActor static var height: CGFloat { size.height }
    @MainActor private static var columns: Int { deviceName == "Mac" ? 3 : 2 }

    var body: some View {
        let size = Self.size, columns = Self.columns, gap: CGFloat = 4
        let width = (size.width - 18 - gap * CGFloat(columns - 1)) / CGFloat(columns)
        RoundedRectangle(cornerRadius: (deviceName == "Mac" ? 8 : 14) * unit).fill(Color(hex: 0x16181b))
            .overlay {
                RoundedRectangle(cornerRadius: (deviceName == "Mac" ? 4 : 10) * unit).fill(Color(hex: 0xf4f5f2)).padding(4 * unit)
            }
            .overlay(alignment: .topLeading) {
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(width * unit), spacing: gap * unit), count: columns), alignment: .leading, spacing: gap * unit) {
                    ForEach(0..<6, id: \.self) { i in
                        if i < pictures.count { Snapshot(bird: pictures[i], width: width * unit) } else {
                            RoundedRectangle(cornerRadius: 3 * unit).fill(.black.opacity(0.07)).frame(width: width * unit, height: width * unit * 0.72)
                        }
                    }
                }
                .padding(.horizontal, 9 * unit).padding(.top, 12 * unit)
            }
            .frame(width: size.width * unit, height: size.height * unit)
            .overlay(alignment: .bottom) {
                if deviceName == "Mac" { Capsule().fill(Color(hex: 0xb9bec2)).frame(width: (size.width + 26) * unit, height: 7 * unit).offset(y: 5 * unit) }
            }
            .compositingGroup().shadow(color: .black.opacity(0.35), radius: 8 * unit, y: 4 * unit)
            .accessibilityElement(children: .ignore).accessibilityLabel("\(pictures.count) \(pictures.count == 1 ? "picture" : "pictures") on this \(deviceName)")
    }
}

private struct Snapshot: View {
    let bird: DrawnBird
    let width: CGFloat

    var body: some View {
        LinearGradient(colors: [Color(hex: 0xb7d08a), Color(hex: 0x6f9656)], startPoint: .top, endPoint: .bottom)
            .overlay { BirdFigure(bird: bird).padding(width * 0.1) }
            .frame(width: width, height: width * 0.72)
            .clipShape(.rect(cornerRadius: width * 0.07))
            .overlay { RoundedRectangle(cornerRadius: width * 0.07).strokeBorder(.white, lineWidth: max(1, width * 0.035)) }
    }
}

/// In the settings, to see it again.
struct WelcomeAgain: View {
    @State private var shows = false

    var body: some View {
        Button("How Bird Camera Works…") { shows = true }
            .sheet(isPresented: $shows) { Welcome(isAgain: true) { shows = false } }
    }
}
