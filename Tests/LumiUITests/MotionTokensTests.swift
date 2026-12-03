import Foundation
import Testing
import SwiftUI
import LumiKit
@testable import LumiUI

@Suite("Motion language: springs, policy, tokens (DESIGN-LANGUAGE §6)")
struct MotionTokensTests {
    /// spec/vectors/motion/springs.json: this repo's spec/ submodule, else
    /// the umbrella's spec/ (this repo checked out inside it).
    static func springsVector() throws -> [String: Any]? {
        let repo = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        var specs = [repo, repo.deletingLastPathComponent()].map { $0.appendingPathComponent("spec") }
        if let env = ProcessInfo.processInfo.environment["LUMI_SPEC_DIR"] { specs.insert(URL(fileURLWithPath: env), at: 0) }
        for base in specs {
            let url = base.appendingPathComponent("vectors/motion/springs.json")
            if let data = try? Data(contentsOf: url) {
                return try JSONSerialization.jsonObject(with: data) as? [String: Any]
            }
        }
        return nil
    }

    @Test("the five springs are the canonical table (spec/vectors/motion/springs.json)")
    func canonicalTable() throws {
        guard let vector = try Self.springsVector() else {
            Issue.record("spec/vectors/motion/springs.json not found (spec submodule or umbrella checkout)")
            return
        }
        let tol = try #require(vector["tolerance"] as? [String: Double])
        let springs = try #require(vector["springs"] as? [String: [String: Any]])
        #expect(Set(springs.keys) == Set(LumiSpring.allCases.map(\.rawValue)))
        for s in LumiSpring.allCases {
            let want = try #require(springs[s.rawValue])
            let num = { (key: String) -> Double in (want[key] as? NSNumber)?.doubleValue ?? .nan }
            #expect(s.stiffness == num("stiffness") && s.damping == num("damping"), "\(s)")
            #expect(abs(s.omega - num("omega0")) <= tol["omega0"]!, "\(s): ω0 \(s.omega)")
            #expect(abs(s.dampingRatio - num("zeta")) <= tol["zeta"]!, "\(s): ζ \(s.dampingRatio)")
            #expect(abs(s.overshoot * 100 - num("overshoot_pct")) <= tol["overshoot_pct"]!, "\(s): overshoot \(s.overshoot)")
            #expect(abs(s.rise90 * 1000 - num("rise90_ms")) <= tol["time_ms"]!, "\(s): rise \(s.rise90)")
            #expect(abs(s.settleTime() * 1000 - num("settle_ms")) <= tol["time_ms"]!, "\(s): settle \(s.settleTime())")
            // The AppKit approximation duration is settle rounded up to 10 ms.
            #expect(abs(s.settleDuration * 1000 - (num("settle_ms") / 10).rounded(.up) * 10) < 0.5, "\(s): settleDuration")
        }
    }

    @Test("overshoot stays ≤ 8 % and the closed form agrees with sampling")
    func behaviour() {
        for s in LumiSpring.allCases { #expect(s.overshoot <= 0.08, "\(s)") }
        #expect(LumiSpring.soft.overshoot < 0.002)
        // Sampled peak agrees with the closed form.
        let peak = stride(from: 0.0, through: 0.6, by: 1 / 480).map { LumiSpring.bouncy.value(at: $0) }.max() ?? 0
        #expect(abs((peak - 1) - LumiSpring.bouncy.overshoot) < 0.005)
        #expect(LumiSpring.snappy.settleTime() < LumiSpring.soft.settleTime())
        #expect(LumiSpring.gentle.value(at: 0) == 0)
        #expect(abs(LumiSpring.gentle.value(at: 2) - 1) < 1e-4)
    }

    @Test("Movimento gates every animation: completo, suave (no overshoot), reduzido (instant)")
    func policy() {
        #expect(LumiMotion.full.animation(.bouncy) != nil)
        #expect(LumiMotion.reduced.animation(.bouncy) == nil)
        #expect(LumiMotion.reduced.exit == nil && LumiMotion.reduced.fade == nil)
        #expect(LumiMotion.gentle.animation(.bouncy) != nil)
        // Suave keeps the travel but never overshoots.
        let g = LumiSpring.bouncy.gentled
        #expect(g.damping / (2 * g.stiffness.squareRoot()) >= 0.95)
        let gentlePeak = stride(from: 0.0, through: 0.8, by: 1 / 240).map { LumiMotion.gentle.value(.bouncy, at: $0) }.max() ?? 0
        #expect(gentlePeak <= 1.0005)
        // Reduced renders the final frame at any time.
        #expect(LumiMotion.reduced.value(.soft, at: 0) == 1)
        // Ambient only when completo.
        #expect(LumiMotion.full.ambient && !LumiMotion.gentle.ambient && !LumiMotion.reduced.ambient)
        // System Reduce Motion wins over the setting; the animate toggle too.
        #expect(LumiMotion.resolve(setting: .full, systemReduceMotion: true).level == .reduced)
        #expect(LumiMotion.resolve(setting: .full, systemReduceMotion: false, animationsOn: false).level == .reduced)
        #expect(LumiMotion.resolve(setting: .gentle, systemReduceMotion: false).level == .gentle)
    }

    @Test("stagger is a ripple: 18 ms steps, ≤ 14 items, ≤ 160 ms; none when reduced")
    func stagger() {
        #expect(abs(LumiMotion.full.stagger(1) - 0.018) < 1e-9)
        #expect(LumiMotion.full.stagger(100) <= 0.16)
        #expect(LumiMotion.full.stagger(14) == LumiMotion.full.stagger(40))
        #expect(abs(LumiMotion.gentle.stagger(3) - 0.036) < 1e-9)
        #expect(LumiMotion.reduced.stagger(5) == 0)
        #expect(LumiMotion.full.stagger(-3) == 0)
    }

    @Test("durations: exits faster than entrances; ambient periods ≥ 2.4 s")
    func durations() {
        #expect(LumiDuration.exit < LumiSpring.gentle.settleTime())
        #expect(LumiDuration.exit <= 0.12 && LumiDuration.tap < LumiDuration.fade)
        #expect(LumiDuration.breath >= 2.4 && LumiDuration.ambient >= 2.4)
    }

    @Test("ramps are ordered on every theme: surfaces climb, inks fade, mode colours map", arguments: LumiTheme.allCases)
    func ramps(theme: LumiTheme) {
        let t = theme.tokens
        let r = LumiRamp(t)
        let bg = RGB.of(t.background)
        func d(_ c: Color) -> Double { OKLab.contrast(RGB.of(c), bg) }
        #expect(d(r.surface1) <= d(r.surface2) + 1e-6 && d(r.surface2) <= d(r.surface3) + 1e-6)
        #expect(d(r.ink1) >= d(r.ink2) && d(r.ink2) >= d(r.ink3) && d(r.ink3) >= d(r.ink4))
        #expect(d(r.ink3) >= 2.4, "\(theme.rawValue) ink-3 too faint: \(d(r.ink3))")
        #expect(LumiRamp.modeColor("INSERT", theme: t) == t.accent)
        #expect(LumiRamp.modeColor("VISUAL", theme: t) == t.secondary)
        #expect(LumiRamp.modeColor("REPLACE", theme: t) == t.error)
        #expect(LumiRamp.modeColor("NORMAL", theme: t) == t.primary)
        #expect(LumiElevation.floating.layers.3 > LumiElevation.raised.layers.3)
    }
}
