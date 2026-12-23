import SwiftUI
import LumiKit

/// The mark of a sign-in provider, from this app's own drawings: nothing is
/// fetched. Each brand's own colours; GitHub's and the key follow the text.
/// Decorative: the provider's name is always beside it.
public struct ProviderMarkView: View {
    private let mark: SSO.ProviderMark
    private let size: CGFloat
    private let text: Color

    public init(_ mark: SSO.ProviderMark, size: CGFloat = 18, text: Color) {
        (self.mark, self.size, self.text) = (mark, size, text)
    }

    public var body: some View {
        Canvas { ctx, size in
            guard let art = Self.art[mark] else { return }
            ctx.scaleBy(x: size.width / art.box, y: size.height / art.box)
            for shape in art.shapes {
                if let hex = shape.hex {
                    ctx.fill(shape.path, with: .color(Color(red: Double(hex >> 16 & 0xff) / 255, green: Double(hex >> 8 & 0xff) / 255, blue: Double(hex & 0xff) / 255)))
                } else if art.isLine {
                    ctx.stroke(shape.path, with: .color(text), style: StrokeStyle(lineWidth: 1.25, lineCap: .round, lineJoin: .round))
                } else {
                    ctx.fill(shape.path, with: .color(text))
                }
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    struct Art {
        /// The side of the square it is drawn in.
        var box: CGFloat
        var isLine = false
        /// `hex` nil: the colour of the text.
        var shapes: [(hex: Int?, path: Path)]

        init(box: CGFloat, isLine: Bool = false, _ paths: [(Int?, String)]) {
            (self.box, self.isLine) = (box, isLine)
            shapes = paths.compactMap { p in SVGPath.parse(p.1).map { (p.0, $0) } }
        }
    }

    /// As the web's `provider-marks.ts`; GitLab's and Okta's are only here.
    @MainActor static let art: [SSO.ProviderMark: Art] = [
        .microsoft: Art(box: 21, [
            (0xf25022, "M1 1h9v9H1z"), (0x7fba00, "M11 1h9v9h-9z"), (0x00a4ef, "M1 11h9v9H1z"), (0xffb900, "M11 11h9v9h-9z"),
        ]),
        .google: Art(box: 48, [
            (0xea4335, "M24 9.5c3.54 0 6.71 1.22 9.21 3.6l6.85-6.85C35.9 2.38 30.47 0 24 0 14.62 0 6.51 5.38 2.56 13.22l7.98 6.19C12.43 13.72 17.74 9.5 24 9.5z"),
            (0x4285f4, "M46.98 24.55c0-1.57-.15-3.09-.38-4.55H24v9.02h12.94c-.58 2.96-2.26 5.48-4.78 7.18l7.73 6c4.51-4.18 7.09-10.36 7.09-17.65z"),
            (0xfbbc05, "M10.53 28.59c-.48-1.45-.76-2.99-.76-4.59s.27-3.14.76-4.59l-7.98-6.19C.92 16.46 0 20.12 0 24c0 3.88.92 7.54 2.56 10.78l7.97-6.19z"),
            (0x34a853, "M24 48c6.48 0 11.93-2.13 15.89-5.81l-7.73-6c-2.15 1.45-4.92 2.3-8.16 2.3-6.26 0-11.57-4.22-13.47-9.91l-7.98 6.19C6.51 42.62 14.62 48 24 48z"),
        ]),
        .github: Art(box: 16, [
            (nil, "M8 0C3.58 0 0 3.58 0 8c0 3.54 2.29 6.53 5.47 7.59.4.07.55-.17.55-.38 0-.19-.01-.82-.01-1.49-2.01.37-2.53-.49-2.69-.94-.09-.23-.48-.94-.82-1.13-.28-.15-.68-.52-.01-.53.63-.01 1.08.58 1.23.82.72 1.21 1.87.87 2.33.66.07-.52.28-.87.51-1.07-1.78-.2-3.64-.89-3.64-3.95 0-.87.31-1.59.82-2.15-.08-.2-.36-1.02.08-2.12 0 0 .67-.21 2.2.82.64-.18 1.32-.27 2-.27.68 0 1.36.09 2 .27 1.53-1.04 2.2-.82 2.2-.82.44 1.1.16 1.92.08 2.12.51.56.82 1.27.82 2.15 0 3.07-1.87 3.75-3.65 3.95.29.25.54.73.54 1.48 0 1.07-.01 1.93-.01 2.2 0 .21.15.46.55.38A8.013 8.013 0 0 0 16 8c0-4.42-3.58-8-8-8z"),
        ]),
        .gitlab: Art(box: 24, [
            (0xfc6d26, "m23.6004 9.5927-.0337-.0862L20.3.9814a.851.851 0 0 0-.3362-.405.8748.8748 0 0 0-.9997.0539.8748.8748 0 0 0-.29.4399l-2.2055 6.748H7.5375l-2.2057-6.748a.8573.8573 0 0 0-.29-.4412.8748.8748 0 0 0-.9997-.0537.8585.8585 0 0 0-.3362.4049L.4332 9.5015l-.0325.0862a6.0657 6.0657 0 0 0 2.0119 7.0105l.0113.0087.03.0213 4.976 3.7264 2.462 1.8633 1.4995 1.1321a1.0085 1.0085 0 0 0 1.2197 0l1.4995-1.1321 2.4619-1.8633 5.006-3.7489.0125-.01a6.0682 6.0682 0 0 0 2.0094-7.003z"),
        ]),
        .okta: Art(box: 24, [
            (0x007dc1, "M12 0C5.389 0 0 5.35 0 12s5.35 12 12 12 12-5.35 12-12S18.611 0 12 0zm0 18c-3.325 0-6-2.675-6-6s2.675-6 6-6 6 2.675 6 6-2.675 6-6 6z"),
        ]),
        .generic: Art(box: 16, isLine: true, [
            (nil, "M10 6.2a3 3 0 1 1-6 0 3 3 0 0 1 6 0 M8.8 8.6l4.2 4.2 M11 10.8l1.2-1.2"),
        ]),
    ]
}

/// The part of SVG's path language that the marks use: `M L H V C S A Z`,
/// relative or not, with arcs that are not rotated.
enum SVGPath {
    /// nil when it holds anything else.
    static func parse(_ d: String) -> Path? {
        var r = Reader(d), path = Path(), at = CGPoint.zero, start = CGPoint.zero
        // The end control point of the curve before, for `S`.
        var control: CGPoint?
        var command: Character?
        while !r.isAtEnd {
            if let c = r.command() { command = c } else if command == nil || command == "z" || command == "Z" { return nil }
            guard let c = command else { return nil }
            let relative = c.isLowercase
            func point() -> CGPoint? {
                guard let x = r.number(), let y = r.number() else { return nil }
                return relative ? CGPoint(x: at.x + x, y: at.y + y) : CGPoint(x: x, y: y)
            }
            var next: CGPoint?
            switch c.lowercased() {
            case "m":
                guard let p = point() else { return nil }
                path.move(to: p)
                (at, start) = (p, p)
                // More points after a move are lines.
                command = relative ? "l" : "L"
            case "l":
                guard let p = point() else { return nil }
                path.addLine(to: p)
                at = p
            case "h":
                guard let x = r.number() else { return nil }
                at.x = relative ? at.x + x : x
                path.addLine(to: at)
            case "v":
                guard let y = r.number() else { return nil }
                at.y = relative ? at.y + y : y
                path.addLine(to: at)
            case "c", "s":
                let first: CGPoint
                if c.lowercased() == "c" {
                    guard let p = point() else { return nil }
                    first = p
                } else {
                    first = control.map { CGPoint(x: 2 * at.x - $0.x, y: 2 * at.y - $0.y) } ?? at
                }
                guard let second = point(), let p = point() else { return nil }
                path.addCurve(to: p, control1: first, control2: second)
                (at, next) = (p, second)
            case "a":
                guard let rx = r.number(), let ry = r.number(), let turn = r.number(), turn == 0,
                      let large = r.flag(), let sweep = r.flag(), let p = point() else { return nil }
                arc(&path, from: at, to: p, rx: abs(rx), ry: abs(ry), large: large, sweep: sweep)
                at = p
            case "z":
                path.closeSubpath()
                at = start
            default:
                return nil
            }
            control = next
        }
        return path.isEmpty ? nil : path
    }

    /// SVG 1.1 F.6.5, then one curve for each quarter turn at most.
    private static func arc(_ path: inout Path, from a: CGPoint, to b: CGPoint, rx: CGFloat, ry: CGFloat, large: Bool, sweep: Bool) {
        if a == b { return }
        guard rx > 0, ry > 0 else { return path.addLine(to: b) }
        let dx = (a.x - b.x) / 2, dy = (a.y - b.y) / 2
        let short = (dx * dx) / (rx * rx) + (dy * dy) / (ry * ry)
        // Too small to reach: as large as it has to be.
        let grow = max(1, short.squareRoot()), rx = rx * grow, ry = ry * grow
        let reach = (dx * dx) / (rx * rx) + (dy * dy) / (ry * ry)
        let k = max(0, 1 / reach - 1).squareRoot() * (large == sweep ? -1 : 1)
        let cx = k * rx * dy / ry + (a.x + b.x) / 2, cy = -k * ry * dx / rx + (a.y + b.y) / 2
        let from = atan2((a.y - cy) / ry, (a.x - cx) / rx)
        var turn = atan2((b.y - cy) / ry, (b.x - cx) / rx) - from
        if sweep, turn < 0 { turn += 2 * .pi }
        if !sweep, turn > 0 { turn -= 2 * .pi }
        let count = max(1, Int((abs(turn) / (.pi / 2) - 1e-6).rounded(.up))), step = turn / CGFloat(count), pull = 4 / 3 * tan(step / 4)
        for i in 0..<count {
            let t = from + step * CGFloat(i), u = t + step
            path.addCurve(to: i == count - 1 ? b : CGPoint(x: cx + rx * cos(u), y: cy + ry * sin(u)),
                          control1: CGPoint(x: cx + rx * (cos(t) - pull * sin(t)), y: cy + ry * (sin(t) + pull * cos(t))),
                          control2: CGPoint(x: cx + rx * (cos(u) + pull * sin(u)), y: cy + ry * (sin(u) - pull * cos(u))))
        }
    }

    private struct Reader {
        private let text: [Character]
        private var i = 0

        init(_ d: String) {
            text = Array(d)
            skip()
        }

        var isAtEnd: Bool { i == text.count }

        private mutating func skip() {
            while i < text.count, text[i] == " " || text[i] == "," || text[i] == "\n" { i += 1 }
        }

        mutating func command() -> Character? {
            guard i < text.count, text[i].isLetter else { return nil }
            defer { i += 1; skip() }
            return text[i]
        }

        mutating func flag() -> Bool? {
            guard i < text.count, text[i] == "0" || text[i] == "1" else { return nil }
            defer { i += 1; skip() }
            return text[i] == "1"
        }

        mutating func number() -> CGFloat? {
            let from = i
            var hasDot = false
            while i < text.count {
                let c = text[i]
                if c == "-", i == from { i += 1; continue }
                if c == ".", !hasDot { hasDot = true; i += 1; continue }
                guard c.isASCII, c.isNumber else { break }
                i += 1
            }
            guard let v = Double(String(text[from..<i])) else { return nil }
            skip()
            return CGFloat(v)
        }
    }
}
