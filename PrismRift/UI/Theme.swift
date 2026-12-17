import SwiftUI

enum Theme {
    static let navy = Color(hex: 0x0A1838)
    static let navy2 = Color(hex: 0x15336F)
    static let accent = Color(hex: 0x7CFF4F)
    static let play = Color(hex: 0x1FA65A)
    static let play2 = Color(hex: 0x15873F)
    static let gold = Color(hex: 0xFFD23C)
    static let text2 = Color.white.opacity(0.68)

    /// Heavy italic display type, like a sports broadcast.
    static func display(_ size: CGFloat) -> Font { .system(size: size, weight: .black, design: .default).italic().width(.expanded) }
    static func label(_ size: CGFloat, _ w: Font.Weight = .bold) -> Font { .system(size: size, weight: w).width(.expanded) }
    static func body(_ size: CGFloat) -> Font { .system(size: size, weight: .medium) }
}

/// A parallelogram: the game's button and card shape.
struct Slant: Shape {
    var skew: CGFloat = 14
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.minX + skew, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX - skew, y: r.maxY))
        p.addLine(to: CGPoint(x: r.minX, y: r.maxY))
        p.closeSubpath()
        return p
    }
}

/// Big slanted action button with a pressed state and a UI tick.
struct SlantButton: View {
    let title: String
    var colors: [Color] = [Theme.play, Theme.play2]
    var height: CGFloat = 58
    var font: Font = Theme.display(26)
    var enabled = true
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Text(title)
                .font(font)
                .foregroundStyle(enabled ? Color.black.opacity(0.82) : Color.white.opacity(0.4))
                .lineLimit(1).minimumScaleFactor(0.5)
                .padding(.horizontal, 28)
                .frame(maxWidth: .infinity, minHeight: height, maxHeight: height)
                .background(Slant().fill(enabled ? LinearGradient(colors: colors, startPoint: .top, endPoint: .bottom)
                                                 : LinearGradient(colors: [Color.white.opacity(0.12)], startPoint: .top, endPoint: .bottom)))
                .overlay(Slant().stroke(Color.white.opacity(enabled ? 0.35 : 0.1), lineWidth: 1.5))
        }
        .buttonStyle(PressScale())
        .disabled(!enabled)
    }
}

struct GhostButton: View {
    let title: String
    var height: CGFloat = 44
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Text(title).font(Theme.label(14, .heavy)).foregroundStyle(.white)
                .lineLimit(1).minimumScaleFactor(0.6)
                .padding(.horizontal, 18)
                .frame(minHeight: height)
                .background(Slant(skew: 10).fill(Color.white.opacity(0.10)))
                .overlay(Slant(skew: 10).stroke(Color.white.opacity(0.28), lineWidth: 1))
        }
        .buttonStyle(PressScale())
    }
}

struct PressScale: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.95 : 1)
            .brightness(configuration.isPressed ? 0.08 : 0)
            .animation(.spring(response: 0.18, dampingFraction: 0.55), value: configuration.isPressed)
    }
}

/// Deep blue backdrop with diagonal light beams, hairlines and a city skyline: an original take on a
/// modern shooter's home screen.
struct GameBackground: View {
    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            ZStack {
                LinearGradient(colors: [Theme.navy, Theme.navy2, Color(hex: 0x0D2350)], startPoint: .topLeading, endPoint: .bottomTrailing)
                Canvas { ctx, size in
                    // skyline
                    var rng = Rng(seed: 99)
                    var x: CGFloat = 0
                    while x < size.width {
                        let bw = CGFloat(rng.range(24, 70)), bh = CGFloat(rng.range(0.18, 0.55)) * size.height
                        let r = CGRect(x: x, y: size.height - bh, width: bw, height: bh)
                        ctx.fill(Path(r), with: .color(Color(hex: 0x0B1F4A).opacity(0.85)))
                        var wy = r.minY + 8
                        while wy < size.height - 6 {
                            var wx = r.minX + 5
                            while wx < r.maxX - 6 {
                                if rng.next() < 0.22 { ctx.fill(Path(CGRect(x: wx, y: wy, width: 3, height: 4)), with: .color(Color(hex: 0x6FA8FF).opacity(0.35))) }
                                wx += 8
                            }
                            wy += 10
                        }
                        x += bw + CGFloat(rng.range(2, 10))
                    }
                    // diagonal hairlines
                    for i in 0..<14 {
                        let x0 = size.width * 0.52 + CGFloat(i) * 9
                        var p = Path(); p.move(to: CGPoint(x: x0 + size.height * 0.55, y: 0)); p.addLine(to: CGPoint(x: x0, y: size.height))
                        ctx.stroke(p, with: .color(.white.opacity(0.10)), lineWidth: 1)
                    }
                }
                // two broad light beams
                Slant(skew: h * 0.5).fill(LinearGradient(colors: [Color(hex: 0x3F7BFF).opacity(0.35), .clear], startPoint: .top, endPoint: .bottom))
                    .frame(width: w * 0.34).offset(x: -w * 0.08)
                Slant(skew: h * 0.5).fill(LinearGradient(colors: [Color(hex: 0x5AA0FF).opacity(0.22), .clear], startPoint: .top, endPoint: .bottom))
                    .frame(width: w * 0.16).offset(x: w * 0.26)
                LinearGradient(colors: [.clear, Theme.navy.opacity(0.7)], startPoint: .center, endPoint: .bottom)
            }
        }
        .ignoresSafeArea()
    }
}

/// The game's logo mark: a split prism.
struct PrismMark: View {
    var size: CGFloat = 34
    var body: some View {
        ZStack {
            Triangle().fill(LinearGradient(colors: [Color(hex: 0xFF5FD2), Color(hex: 0x2E9BFF)], startPoint: .topLeading, endPoint: .bottomTrailing))
            Triangle().stroke(Color.white.opacity(0.8), lineWidth: 1.5)
            Path { p in p.move(to: CGPoint(x: size * 0.5, y: size * 0.12)); p.addLine(to: CGPoint(x: size * 0.5, y: size * 0.92)) }
                .stroke(Color.white.opacity(0.7), lineWidth: 1.5)
        }
        .frame(width: size, height: size)
    }
}

struct Triangle: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.midX, y: r.minY + r.height * 0.08))
        p.addLine(to: CGPoint(x: r.maxX, y: r.maxY - r.height * 0.08))
        p.addLine(to: CGPoint(x: r.minX, y: r.maxY - r.height * 0.08))
        p.closeSubpath()
        return p
    }
}

struct StatBar: View {
    let label: String
    let value: Float
    var body: some View {
        HStack(spacing: 10) {
            Text(label).font(Theme.label(11, .heavy)).foregroundStyle(Theme.text2).frame(width: 70, alignment: .leading)
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Slant(skew: 4).fill(Color.white.opacity(0.12))
                    Slant(skew: 4).fill(LinearGradient(colors: [Theme.gold, Color(hex: 0xFF8A1F)], startPoint: .leading, endPoint: .trailing))
                        .frame(width: g.size.width * CGFloat(max(0.04, value)))
                }
            }
            .frame(height: 8)
        }
    }
}
