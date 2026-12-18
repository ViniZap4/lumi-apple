import Foundation
import Testing
@testable import LumiKit

@Suite("Ops: embedded registry")
struct OpsRegistryTests {
    @Test("the embedded registry parses and lists every op once")
    func parses() {
        #expect(OpsRegistry.contract == "lumi-ops/1")
        #expect(OpsRegistry.entries.count >= 46)
        let names = OpsRegistry.entries.map(\.name)
        #expect(Set(names).count == names.count)
        #expect(OpsRegistry.entry("card.move")?.summaryPT.isEmpty == false)
        #expect(OpsRegistry.entry("card.delete")?.destructive == true)
    }

    @Test("planners and registry agree (planner ops have a planner, multi ⇔ scope multi)")
    func plannersMatch() {
        let (single, multi) = Ops.plannerNames()
        let planned = Set(single + multi)
        // Projects v2 (registry 1.7.0) ops with no generic Swift planner yet:
        // the Mac plans issue.create/set/move in LumiKit/Projects2; these run
        // on the server executor until ported (SPEC-PROJECTS-V2 P3/P4).
        // The cycle ops (1.13.0) plan in P2Book on a model-2 book (P2Local,
        // Ops.p2Planner): there is no model-1 planner to list.
        let pendingPort: Set<String> = [
            "cycle.close", "cycle.create", "cycle.plan", "cycle.set", "cycle.summary", "cycle.report",
            "issue.relink", "issue.remap", "issue.rerank", "project.migrate",
            "project.set", "release.create", "release.set",
            // registry 1.8.0 (SPEC-PROJECTS-V2 §7.1, §3.4): executor-only on the Mac for now
            "issue.adopt", "issue.release", "issue.relocate",
        ]
        for e in OpsRegistry.entries where !pendingPort.contains(e.name) {
            if e.executor == "planner" {
                #expect(planned.contains(e.name), "\(e.name) has no Swift planner")
                // SPEC-DATES D1: vault-scope planners are multi-note planners.
                #expect(Ops.isMulti(e.name) == (e.scope == "multi" || e.scope == "vault"), "\(e.name) scope \(e.scope)")
            } else {
                #expect(!planned.contains(e.name), "\(e.name) is a server op")
            }
        }
        for n in planned { #expect(OpsRegistry.entry(n) != nil, "\(n) is not in the registry") }
    }

    @Test("embedded copy equals lumi-spec ops/registry.json (drift)", .enabled(if: OpsSpecDir.url != nil))
    func noDrift() throws {
        let url = try #require(OpsSpecDir.url).appendingPathComponent("registry.json")
        let onDisk = try String(contentsOf: url, encoding: .utf8)
        #expect(onDisk == OpsRegistry.json, "registry drifted: run python3 scripts/gen-ops-registry.py <spec>/ops/registry.json")
    }
}
