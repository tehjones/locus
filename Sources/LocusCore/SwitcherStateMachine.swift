import Foundation

public enum SwitcherPhase: Equatable {
    case idle
    case choosing
    case activationPending(generation: Int)
    case activating(generation: Int)
}

public enum SelectionRemovalResult: Equatable {
    case reset
    case selectedNext
}

public struct SwitcherStateMachine {
    public private(set) var phase: SwitcherPhase = .idle
    public private(set) var candidates: [CandidateApp] = []
    public private(set) var candidateIDs: [String] = []
    public private(set) var selectedID: String?
    public private(set) var activationGeneration = 0

    public init() {}

    public var isChoosing: Bool {
        phase == .choosing && !candidates.isEmpty
    }

    public mutating func cancelActivation() {
        activationGeneration += 1
        if case .activationPending = phase {
            phase = .idle
        } else if case .activating = phase {
            phase = .idle
        }
    }

    public mutating func startCycle(candidates newCandidates: [CandidateApp], currentID: String?) -> [CandidateApp] {
        let currentIDs = newCandidates.map(\.id)
        let canReuseCycle = !candidateIDs.isEmpty && Set(candidateIDs) == Set(currentIDs)

        if canReuseCycle {
            let candidateByID = Dictionary(uniqueKeysWithValues: newCandidates.map { ($0.id, $0) })
            let frozenCandidates = candidateIDs.compactMap { candidateByID[$0] }
            if frozenCandidates.count > 1 {
                candidates = frozenCandidates
                phase = .choosing
                return frozenCandidates
            }
        }

        candidates = newCandidates
        candidateIDs = currentIDs
        selectedID = currentID.flatMap { id in
            currentIDs.contains(id) ? id : nil
        }
        phase = .choosing
        return newCandidates
    }

    @discardableResult
    public mutating func step(direction: SwitchDirection, currentID: String?) -> CandidateApp? {
        guard !candidates.isEmpty else {
            selectedID = nil
            return nil
        }

        let selectedID = self.selectedID ?? currentID
        let selectedIndex = selectedID.flatMap { id in
            candidates.firstIndex { $0.id == id }
        }

        let targetIndex: Int
        switch direction {
        case .forward:
            targetIndex = selectedIndex.map { ($0 + 1) % candidates.count } ?? 0
        case .backward:
            targetIndex = selectedIndex.map { ($0 - 1 + candidates.count) % candidates.count } ?? candidates.count - 1
        }

        let target = candidates[targetIndex]
        self.selectedID = target.id
        phase = .choosing
        return target
    }

    public mutating func selectCandidate(_ id: String) -> Bool {
        guard candidates.contains(where: { $0.id == id }) else {
            return false
        }

        selectedID = id
        phase = .choosing
        return true
    }

    public func selectedCandidate() -> CandidateApp? {
        guard let selectedID else {
            return nil
        }
        return candidates.first { $0.id == selectedID }
    }

    @discardableResult
    public mutating func removeSelectedCandidate() -> SelectionRemovalResult {
        guard let selectedID,
              let removedIndex = candidates.firstIndex(where: { $0.id == selectedID }) else {
            resetCycle()
            return .reset
        }

        candidates.remove(at: removedIndex)
        candidateIDs = candidates.map(\.id)

        guard candidates.count > 1 else {
            resetCycle()
            return .reset
        }

        let nextIndex = min(removedIndex, candidates.count - 1)
        self.selectedID = candidates[nextIndex].id
        phase = .choosing
        return .selectedNext
    }

    public mutating func resetCycle() {
        candidates = []
        candidateIDs = []
        selectedID = nil
        if case .choosing = phase {
            phase = .idle
        }
    }

    public mutating func beginActivation() -> Int {
        activationGeneration += 1
        phase = .activationPending(generation: activationGeneration)
        return activationGeneration
    }

    public mutating func markActivating(generation: Int) -> Bool {
        guard isCurrentActivation(generation) else {
            return false
        }
        phase = .activating(generation: generation)
        return true
    }

    public mutating func finishActivation(generation: Int) -> Bool {
        guard isCurrentActivation(generation) else {
            return false
        }
        phase = .idle
        return true
    }

    public func isCurrentActivation(_ generation: Int) -> Bool {
        switch phase {
        case .activationPending(let current), .activating(let current):
            return current == generation && activationGeneration == generation
        case .idle, .choosing:
            return false
        }
    }

    public static func ordered(_ candidates: [CandidateApp], recentIDs: [String]) -> [CandidateApp] {
        let rankByID = Dictionary(uniqueKeysWithValues: recentIDs.enumerated().map { ($0.element, $0.offset) })

        return candidates.enumerated().sorted { lhs, rhs in
            let lhsRank = rankByID[lhs.element.id] ?? Int.max
            let rhsRank = rankByID[rhs.element.id] ?? Int.max

            if lhsRank != rhsRank {
                return lhsRank < rhsRank
            }
            return lhs.offset < rhs.offset
        }.map(\.element)
    }
}
