import SwiftUI

/// The birds of the welcome, drawn here so that they stay sharp at any size. The same ones as in Tools/draw-birds.py.
enum DrawnBird: CaseIterable {
    case great, robin, blue, gold, bull, black

    var name: String {
        switch self {
        case .great: "Great Tit"
        case .robin: "Robin"
        case .blue: "Blue Tit"
        case .gold: "Goldfinch"
        case .bull: "Bullfinch"
        case .black: "Blackbird"
        }
    }

    fileprivate struct Colors { let cap, face, cheek, back, belly, wing, bar, tail, beak: UInt32 }

    fileprivate var colors: Colors {
        switch self {
        case .great: Colors(cap: 0x15181d, face: 0x15181d, cheek: 0xf7f6ee, back: 0x7e8d4a, belly: 0xf2cf3e, wing: 0x5f7d95, bar: 0xeef2f2, tail: 0x46596b, beak: 0x23262b)
        case .blue: Colors(cap: 0x3f8fd2, face: 0xf5f5ee, cheek: 0xf5f5ee, back: 0x7f9a5c, belly: 0xf5d755, wing: 0x3a82c4, bar: 0xf3f6f6, tail: 0x3a7cba, beak: 0x33383e)
        case .robin: Colors(cap: 0x80654a, face: 0xe8702a, cheek: 0xe8702a, back: 0x80654a, belly: 0xf0e7da, wing: 0x6d553e, bar: 0x8b7057, tail: 0x6a523c, beak: 0x2c241d)
        case .black: Colors(cap: 0x1d1d21, face: 0x1d1d21, cheek: 0x1d1d21, back: 0x1d1d21, belly: 0x26262b, wing: 0x131316, bar: 0x1d1d21, tail: 0x131316, beak: 0xf49a1c)
        case .gold: Colors(cap: 0x17171a, face: 0xc9202b, cheek: 0xf6f1e8, back: 0xb98a58, belly: 0xf1e6d6, wing: 0x17171a, bar: 0xf6c51f, tail: 0x17171a, beak: 0xecd6c0)
        case .bull: Colors(cap: 0x16171b, face: 0x16171b, cheek: 0xe2604f, back: 0x8b96a3, belly: 0xe2604f, wing: 0x1b1d23, bar: 0xdfe3e6, tail: 0x16171b, beak: 0x1a1a1d)
        }
    }
}

/// Looks to the right, and stands on the bottom edge of its frame.
struct BirdFigure: View {
    let bird: DrawnBird
    static let ratio: CGFloat = 330 / 204

    var body: some View {
        Canvas { context, size in
            let scale = size.width / 330
            context.scaleBy(x: scale, y: scale)
            context.translateBy(x: 0, y: -41)
            draw(in: &context)
        }
        .aspectRatio(Self.ratio, contentMode: .fit)
    }

    private func draw(in context: inout GraphicsContext) {
        let c = bird.colors
        func fill(_ path: String, _ color: UInt32) { context.fill(Path(drawn: path), with: .color(Color(hex: color))) }
        func circle(_ x: CGFloat, _ y: CGFloat, _ rx: CGFloat, _ ry: CGFloat? = nil) -> Path { let ry = ry ?? rx; return Path(ellipseIn: CGRect(x: x - rx, y: y - ry, width: 2 * rx, height: 2 * ry)) }
        context.stroke(Path(drawn: "M170 205 L176 242 M196 205 L204 242 M164 243 L188 243 M192 243 L218 243"), with: .color(Color(hex: 0x4a3f38)), style: StrokeStyle(lineWidth: 5, lineCap: .round))
        fill("M12 226 L108 158 L132 188 L34 244 Z", c.tail)
        context.stroke(Path(drawn: "M20 230 L110 172"), with: .color(.black.opacity(0.25)), lineWidth: 3)
        context.drawLayer { body in
            body.clip(to: Path(drawn: "M84 190 C92 138 150 92 214 74 C262 64 296 84 292 122 C288 172 236 218 172 216 C128 216 92 212 84 190 Z"))
            body.fill(Path(CGRect(x: 0, y: 0, width: 400, height: 300)), with: .color(Color(hex: c.back)))
            body.fill(Path(drawn: "M96 214 C150 188 196 150 226 112 L320 110 L300 240 L90 240 Z"), with: .color(Color(hex: c.belly)))
            if bird == .robin { body.fill(Path(drawn: "M196 196 C186 150 214 112 262 104 L290 112 C292 150 262 196 214 206 Z"), with: .color(Color(hex: 0xe8702a))) }
            if bird == .great { body.fill(Path(drawn: "M206 196 C196 176 214 142 262 128 L250 118 C206 128 178 160 190 206 Z"), with: .color(Color(hex: 0x15181d).opacity(0.9))) }
            body.fill(circle(196, 222, 130, 34), with: .color(.black.opacity(0.16)))
        }
        context.fill(circle(248, 96, 45), with: .color(Color(hex: c.face)))
        fill("M203 98 C202 60 232 46 256 50 C280 54 292 72 293 88 C262 80 230 84 203 98 Z", c.cap)
        context.fill(circle(244, 112, 25, 17), with: .color(Color(hex: c.cheek)))
        if bird == .blue { fill("M214 84 L292 94 L290 100 L212 92 Z", 0x20344f) }
        fill("M289 86 L\(bird == .black || bird == .gold ? 322 : 314) 100 L288 109 Z", c.beak)
        if bird == .black { context.fill(circle(266, 88, 8.5), with: .color(Color(hex: 0xf49a1c))) }
        context.fill(circle(266, 88, 6.5), with: .color(Color(hex: 0x0c0c0e)))
        context.fill(circle(268.5, 85.5, 2.2), with: .color(.white))
        fill("M212 134 C176 112 112 140 52 210 C112 216 186 206 216 168 C222 156 220 142 212 134 Z", c.wing)
        fill("M196 140 C168 146 140 164 118 190 L134 192 C152 172 176 158 202 152 Z", c.bar)
        context.stroke(Path(drawn: "M70 206 C116 186 160 184 204 172 M88 208 C128 198 164 196 196 186"), with: .color(.black.opacity(0.28)), lineWidth: 3)
    }
}

/// A garden out of focus.
struct GardenBackdrop: View {
    enum Season { case spring, autumn, winter }
    let season: Season

    private var colors: (sky: UInt32, ground: UInt32, lights: [UInt32]) {
        switch season {
        case .spring: (0xb7d08a, 0x5c8247, [0x8fbf6a, 0xcfe39a, 0x5d8f4e])
        case .autumn: (0xe9bd6c, 0x9a6638, [0xf3c667, 0xd98a3d, 0xfbe3a4])
        case .winter: (0xc9dbe7, 0x7f98ab, [0xdfeaf3, 0xb4c8d8, 0x8ea7ba])
        }
    }

    var body: some View {
        let colors = colors
        Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .linearGradient(Gradient(colors: [Color(hex: colors.sky), Color(hex: colors.ground)]), startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
            let unit = max(size.width, size.height)
            context.addFilter(.blur(radius: unit * 0.02))
            var seed: UInt64 = 7  // scattered, and the same at each drawing
            func chance() -> CGFloat { seed = (seed &* 1_103_515_245 &+ 12_345) % 2_147_483_648; return CGFloat(seed >> 8 & 0xffff) / 65_536 }
            for i in 0..<34 {
                let x = chance() * size.width, y = chance() * size.height, radius = unit * (0.025 + chance() * 0.055)
                context.fill(Path(ellipseIn: CGRect(x: x - radius, y: y - radius, width: 2 * radius, height: 2 * radius)),
                             with: .color(Color(hex: colors.lights[i % 3]).opacity(0.2 + chance() * 0.3)))
            }
        }
        .accessibilityHidden(true)
    }
}

extension Color {
    init(hex: UInt32) { self.init(red: Double(hex >> 16 & 0xff) / 255, green: Double(hex >> 8 & 0xff) / 255, blue: Double(hex & 0xff) / 255) }
}

private extension Path {
    /// The few commands the drawings need, as in an SVG: M, L, C and Z, in absolute coordinates.
    init(drawn text: String) {
        self.init()
        var command: Character = "M", numbers: [CGFloat] = []
        for word in text.split(separator: " ") {
            var word = word
            if let first = word.first, first.isLetter { command = first; numbers = []; word = word.dropFirst() }
            if command == "Z" { closeSubpath(); continue }
            guard let number = Double(word) else { continue }
            numbers.append(number)
            guard numbers.count == (command == "C" ? 6 : 2) else { continue }
            let points = stride(from: 0, to: numbers.count, by: 2).map { CGPoint(x: numbers[$0], y: numbers[$0 + 1]) }
            switch command {
            case "M": move(to: points[0])
            case "L": addLine(to: points[0])
            default: addCurve(to: points[2], control1: points[0], control2: points[1])
            }
            numbers = []
        }
    }
}
