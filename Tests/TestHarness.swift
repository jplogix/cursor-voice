import Foundation

/// Lightweight, zero-dependency async Swift test harness for CursorVoice.
struct TestFailure: Error, CustomStringConvertible {
    let message: String
    let file: String
    let line: Int

    var description: String {
        "\((file as NSString).lastPathComponent):\(line) — \(message)"
    }
}

func expect(_ condition: @autoclosure () -> Bool,
            _ message: String = "Assertion failed",
            file: String = #fileID,
            line: Int = #line) throws {
    if !condition() {
        throw TestFailure(message: message, file: file, line: line)
    }
}

func expectEqual<T: Equatable>(_ actual: T,
                               _ expected: T,
                               _ message: String = "",
                               file: String = #fileID,
                               line: Int = #line) throws {
    if actual != expected {
        let detail = message.isEmpty ? "Expected \(expected), got \(actual)" : "\(message) (expected \(expected), got \(actual))"
        throw TestFailure(message: detail, file: file, line: line)
    }
}

actor TestSuiteRunner {
    struct Case {
        let name: String
        let body: @Sendable () async throws -> Void
    }

    private var cases: [Case] = []

    func add(_ name: String, _ body: @escaping @Sendable () async throws -> Void) {
        cases.append(Case(name: name, body: body))
    }

    func runAll() async -> Bool {
        var passed = 0
        var failed = 0
        let startAll = ContinuousClock.now

        for testCase in cases {
            let t0 = ContinuousClock.now
            do {
                try await testCase.body()
                let elapsed = ContinuousClock.now - t0
                passed += 1
                print("  [PASS] \(testCase.name) (\(elapsed))")
            } catch {
                failed += 1
                print("  [FAIL] \(testCase.name): \(error)")
            }
        }

        let totalElapsed = ContinuousClock.now - startAll
        print("\nSummary: \(passed) passed, \(failed) failed in \(totalElapsed)")
        return failed == 0
    }
}
