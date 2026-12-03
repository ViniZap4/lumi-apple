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
        for e in OpsRegistry.entries {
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
