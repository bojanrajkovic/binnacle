import Foundation

/// How a table row is doing, read from its Status and Ready cells. The UI colors rows by it.
public enum Health: Sendable, Equatable {
    case healthy
    /// Not ready yet, or on its way out: Pending, ContainerCreating, Terminating, 1/2 ready.
    case pending
    /// Failed: CrashLoopBackOff, ImagePullBackOff, Error, Evicted, NotReady.
    case failing
    /// Finished on purpose: Completed, Succeeded.
    case finished
    /// The row has no cell this function understands.
    case unknown

    public init(row: ResourceTable.Row, in table: ResourceTable) {
        let status = ["Status", "Phase"].lazy.compactMap { table.index(ofColumn: $0) }.first
            .flatMap { row.cells[safe: $0]?.text }.flatMap { $0.isEmpty ? nil : $0 }
        let ready = table.index(ofColumn: "Ready").flatMap { row.cells[safe: $0]?.text }.flatMap { $0.isEmpty ? nil : $0 }

        if let status, let known = Health(status: status), known != .healthy {
            self = known
        } else if let ready, let fraction = Health.fraction(ready), fraction.ready < fraction.wanted {
            self = .pending
        } else if ready?.lowercased() == "false" {
            self = .failing
        } else if status != nil || ready != nil {
            self = .healthy
        } else {
            self = .unknown
        }
    }

    /// Classifies a status word. Nil means the word is one this function doesn't know, which the
    /// caller treats as healthy when the row has a status at all.
    public init?(status: String) {
        let word = status.lowercased()
        let failing = ["backoff", "error", "err", "failed", "evicted", "oomkilled", "notready", "unknown", "lost", "invalid", "crash", "unschedulable", "missing"]
        let pending = ["pending", "creating", "terminating", "uninstalling", "init", "waiting", "progressing", "released", "schedulingdisabled"]

        if ["completed", "succeeded", "complete"].contains(word) {
            self = .finished
        } else if ["no access", "not served"].contains(word) {
            // The table of a release's objects shows these when Binnacle can't list the object's
            // type.
            self = .unknown
        } else if failing.contains(where: word.contains) {
            self = .failing
        } else if pending.contains(where: word.contains) {
            self = .pending
        } else if ["running", "ready", "active", "bound", "available", "true", "healthy"].contains(word) {
            self = .healthy
        } else {
            return nil
        }
    }

    /// Parses a "ready/wanted" cell such as `1/2`.
    static func fraction(_ text: String) -> (ready: Int, wanted: Int)? {
        let parts = text.split(separator: "/")
        guard parts.count == 2, let ready = Int(parts[0]), let wanted = Int(parts[1]) else { return nil }
        return (ready, wanted)
    }
}

extension ResourceTable {
    /// Whether any row is failing or is a Warning event. When it's true, the sidebar highlights
    /// the type's count.
    public var needsAttention: Bool {
        let type = index(ofColumn: "Type")
        return rows.contains { row in
            Health(row: row, in: self) == .failing || type.flatMap { row.cells[safe: $0]?.text } == "Warning"
        }
    }
}
