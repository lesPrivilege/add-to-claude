import Foundation

// Compile with native/Delivery.swift and native/Composer.swift, using swiftc -O -parse-as-library.
// Add -D REUSE_SCOPE_CACHE when compiling the version with DeliveryLog.scopeAnalysis.
// A synthetic conversation and receipt exercise the same scope analysis used to render the bar.
@main enum BenchmarkScope {
    static func main() {
        for count in [100, 5000] {
            let turns = (1...count).map { position in
                TurnInfo(id: "6acb722f-383c-4444-8444-\(String(format: "%012d", position))",
                         role: position.isMultiple(of: 2) ? "assistant" : "user", position: position,
                         preview: "Synthetic turn", sha256: String(repeating: "a", count: 64), files: [])
            }
            let target = TargetIdentity(app: "com.example.composer", conversation: "synthetic", confidence: .verified)
            let log = DeliveryLog(file: nil, remember: { false }, retentionDays: { 30 })
            let id = log.begin(source: "synthetic", target: target, mode: "all", turns: turns, attachments: [])
            precondition(log.move(id, to: .insertionAttempted) && log.move(id, to: .composerInserted))
            let revision = UUID()
            for reuse in [false, true] {
                var samples: [Double] = []
                for round in 0..<24 {
                    let key = reuse ? revision : UUID()
                    let start = DispatchTime.now().uptimeNanoseconds
                    #if REUSE_SCOPE_CACHE
                    let result = log.scopeAnalysis(revision: key, turns: turns, source: "synthetic", target: target)
                    #else
                    let result = analyzeScope(turns: turns, source: "synthetic", target: target, records: log.records)
                    #endif
                    let milliseconds = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
                    precondition(result.lastBatch == turns && result.newTurns.isEmpty && result.added.count == turns.count)
                    if round >= 3 { samples.append(milliseconds) }
                }
                print("\(count) turns (\(reuse ? "same capture" : "fresh capture")): \(String(format: "%.5f", samples.sorted()[samples.count / 2])) ms")
            }
        }
    }
}
