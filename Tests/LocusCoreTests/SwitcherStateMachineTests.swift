import Darwin
import LocusCore

@main
struct LocusCoreTestRunner {
    static func main() throws {
        let tests = SwitcherStateMachineTests()
        try tests.testStepsForwardAndBackwardFromCurrentApp()
        try tests.testCycleOrderStaysFrozenWhenCandidateSetIsTheSame()
        try tests.testRemovingSelectedCandidateSelectsNextCandidate()
        try tests.testActivationGenerationRejectsStaleWork()
        try tests.testResetCycleDoesNotCancelPendingActivation()
        try tests.testOrderingUsesRecentRankAndPreservesInputOrderForTies()
        print("LocusCoreTests: 6 passed")
    }
}

private struct SwitcherStateMachineTests {
    func testStepsForwardAndBackwardFromCurrentApp() throws {
        var state = SwitcherStateMachine()
        _ = state.startCycle(candidates: apps("a", "b", "c"), currentID: "a")

        try expectEqual(state.step(direction: .forward, currentID: "a")?.id, "b")
        try expectEqual(state.selectedID, "b")
        try expectEqual(state.step(direction: .backward, currentID: "a")?.id, "a")
        try expectEqual(state.selectedID, "a")
    }

    func testCycleOrderStaysFrozenWhenCandidateSetIsTheSame() throws {
        var state = SwitcherStateMachine()
        _ = state.startCycle(candidates: apps("a", "b", "c"), currentID: "a")

        let reused = state.startCycle(candidates: apps("c", "a", "b"), currentID: "a")

        try expectEqual(reused.map(\.id), ["a", "b", "c"])
        try expectEqual(state.candidateIDs, ["a", "b", "c"])
    }

    func testRemovingSelectedCandidateSelectsNextCandidate() throws {
        var state = SwitcherStateMachine()
        _ = state.startCycle(candidates: apps("a", "b", "c"), currentID: "a")
        try expectTrue(state.selectCandidate("b"))

        try expectEqual(state.removeSelectedCandidate(), .selectedNext)

        try expectEqual(state.candidates.map(\.id), ["a", "c"])
        try expectEqual(state.selectedID, "c")
        try expectEqual(state.phase, .choosing)
    }

    func testActivationGenerationRejectsStaleWork() throws {
        var state = SwitcherStateMachine()
        let staleGeneration = state.beginActivation()
        try expectTrue(state.isCurrentActivation(staleGeneration))

        state.cancelActivation()
        try expectFalse(state.isCurrentActivation(staleGeneration))

        let currentGeneration = state.beginActivation()
        try expectFalse(state.markActivating(generation: staleGeneration))
        try expectTrue(state.markActivating(generation: currentGeneration))
        try expectTrue(state.finishActivation(generation: currentGeneration))
        try expectEqual(state.phase, .idle)
    }

    func testResetCycleDoesNotCancelPendingActivation() throws {
        var state = SwitcherStateMachine()
        _ = state.startCycle(candidates: apps("a", "b"), currentID: "a")
        _ = state.step(direction: .forward, currentID: "a")

        let generation = state.beginActivation()
        state.resetCycle()

        try expectTrue(state.isCurrentActivation(generation))
        try expectEqual(state.phase, .activationPending(generation: generation))
    }

    func testOrderingUsesRecentRankAndPreservesInputOrderForTies() throws {
        let ordered = SwitcherStateMachine.ordered(
            apps("a", "b", "c", "d"),
            recentIDs: ["c", "a"]
        )

        try expectEqual(ordered.map(\.id), ["c", "a", "b", "d"])
    }

    private func apps(_ ids: String...) -> [CandidateApp] {
        ids.enumerated().map { offset, id in
            CandidateApp(
                id: id,
                name: id.uppercased(),
                bundleID: "test.\(id)",
                pid: pid_t(offset + 1),
                windows: []
            )
        }
    }

    private func expectTrue(_ condition: @autoclosure () -> Bool, file: StaticString = #fileID, line: UInt = #line) throws {
        guard condition() else {
            throw TestFailure(message: "expected true", file: file, line: line)
        }
    }

    private func expectFalse(_ condition: @autoclosure () -> Bool, file: StaticString = #fileID, line: UInt = #line) throws {
        guard !condition() else {
            throw TestFailure(message: "expected false", file: file, line: line)
        }
    }

    private func expectEqual<T: Equatable>(
        _ actual: @autoclosure () -> T,
        _ expected: @autoclosure () -> T,
        file: StaticString = #fileID,
        line: UInt = #line
    ) throws {
        let actualValue = actual()
        let expectedValue = expected()
        guard actualValue == expectedValue else {
            throw TestFailure(message: "expected \(expectedValue), got \(actualValue)", file: file, line: line)
        }
    }
}

private struct TestFailure: Error, CustomStringConvertible {
    let message: String
    let file: StaticString
    let line: UInt

    var description: String {
        "\(file):\(line): \(message)"
    }
}
