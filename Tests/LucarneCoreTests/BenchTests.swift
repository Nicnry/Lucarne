import Foundation
import Testing
@testable import LucarneCore

/// LUCARNE_BENCH=/dossier swift test -c release -Xswiftc -enable-testing --filter bench
@Test(.enabled(if: ProcessInfo.processInfo.environment["LUCARNE_BENCH"] != nil))
func benchIndex() async {
    func memory() -> Int {
        var i = task_vm_info_data_t(), n = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / 4)
        _ = withUnsafeMutablePointer(to: &i) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(n)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &n) } }
        return Int(i.phys_footprint) / 1_048_576
    }
    let before = memory(), t = Date()
    let index = FileIndex(roots: [ProcessInfo.processInfo.environment["LUCARNE_BENCH"]!])
    await withCheckedContinuation { c in index.start { c.resume() } }
    print("BENCH entrées \(index.count) · parcours \(Int(Date().timeIntervalSince(t) * 1000)) ms · mémoire +\(memory() - before) Mo")
    for q in ["f", "facture", "fact client", "budget 2024", "rpt", "zzzz"] {
        var times: [Double] = []
        for _ in 0..<15 { let s = Date(); _ = index.search(q, limit: 25); times.append(Date().timeIntervalSince(s) * 1000) }
        print("BENCH « \(q) » médiane \(String(format: "%.1f", times.sorted()[7])) ms")
    }
}
