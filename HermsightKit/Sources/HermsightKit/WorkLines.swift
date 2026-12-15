import Foundation

/// One line in the list of what Hermes did between two things that were said.
public enum WorkLine: Identifiable, Hashable, Sendable {
    case thought(id: String, text: String, streaming: Bool)
    case step(id: String, ToolRun, started: Date?)
    /// Commands run one after another read as one line, with each of them a tap away.
    case commands(id: String, [ToolRun], started: Date?)

    public var id: String {
        switch self {
        case .thought(let id, _, _), .step(let id, _, _), .commands(let id, _, _): id
        }
    }

    public static func lines(_ items: [ChatItem]) -> [WorkLine] {
        var out: [WorkLine] = []
        var batch: [(ChatItem, ToolRun)] = []
        func close() {
            if batch.count == 1 {
                out.append(.step(id: batch[0].0.id, batch[0].1, started: batch[0].0.date))
            } else if let first = batch.first {
                out.append(.commands(id: "c" + first.0.id, batch.map(\.1), started: batch.last?.0.date))
            }
            batch = []
        }
        for i in items {
            switch i.content {
            case .tool(let r) where r.kind == .terminal:
                batch.append((i, r))
            case .tool(let r):
                close()
                out.append(.step(id: i.id, r, started: i.date))
            case .thought(let t, let streaming):
                close()
                out.append(.thought(id: i.id, text: t, streaming: streaming))
            default:
                close()
            }
        }
        close()
        return out
    }

    /// "Ran cat .env.example + 4 commands".
    public static func title(_ runs: [ToolRun]) -> String {
        guard let first = runs.first else { return "" }
        let more = runs.count - 1
        let name = first.detail.isEmpty ? "a command" : first.detail
        return "Ran \(name)" + (more == 0 ? "" : more == 1 ? " + 1 command" : " + \(more) commands")
    }

    /// How a group of commands stands: still going, one of them failed, or all done.
    public static func state(_ runs: [ToolRun]) -> ToolRun.State {
        if runs.contains(where: { $0.state == .running }) { return .running }
        return runs.contains { $0.state == .failed } ? .failed : .done
    }

    /// The time the finished ones took together, when Hermes said.
    public static func seconds(_ runs: [ToolRun]) -> Double? {
        let known = runs.compactMap(\.seconds)
        return known.isEmpty ? nil : known.reduce(0, +)
    }
}
