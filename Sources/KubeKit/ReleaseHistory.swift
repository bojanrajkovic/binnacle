import Foundation
import Yams

/// The revision that the History tab compares the selected revision with.
public enum ComparisonBase: Sendable, Hashable, CaseIterable {
    /// The newest revision that's older than the selected one.
    case previous
    /// The release's newest revision. This comparison shows what a rollback would change.
    case current
}

extension [ReleaseRevision] {
    /// Returns the revision to compare `revision` with. Returns nil for the oldest revision that Helm
    /// kept, and when comparing the newest revision with itself.
    public func base(for revision: ReleaseRevision, _ base: ComparisonBase) -> ReleaseRevision? {
        switch base {
        case .previous: self.filter { $0.number < revision.number }.max { $0.number < $1.number }
        case .current: self.max { $0.number < $1.number }.flatMap { $0.number == revision.number ? nil : $0 }
        }
    }
}

extension Release {
    /// The reason that the release's page can't show Helm history, or nil when it can.
    public var historyProblem: String? {
        if manager == .argoCD { return "Argo CD manages this release and doesn't keep Helm history." }
        if case .latest = history { return nil }
        return "Binnacle can't find Helm's records. You may not be allowed to list Secrets, or Helm may store its records somewhere else."
    }

    /// The reason that the user can't copy a rollback command, or nil when they can.
    public var rollbackRefusal: String? {
        manager == .helm ? nil : "\(manager.rawValue) manages this release and may undo a manual rollback."
    }

    /// Returns the `helm` command that rolls the release back to a revision.
    public func rollbackCommand(to revision: ReleaseRevision, context: String) -> String {
        ["helm", "rollback", id.name, String(revision.number), "--namespace", id.namespace, "--kube-context", context]
            .map(Self.shellQuoted).joined(separator: " ")
    }

    /// Quotes a word for the shell when it has any character that a shell could interpret.
    private static func shellQuoted(_ word: String) -> String {
        word.wholeMatch(of: /[A-Za-z0-9_@%+=:,.\/-]+/) == nil ? "'\(word.replacing("'", with: "'\\''"))'" : word
    }
}

extension ClusterClient {
    /// Lists the revisions that Helm kept, newest first. Returns an empty list when the release has
    /// no Helm history.
    public func revisions(of release: Release) async throws -> [ReleaseRevision] {
        guard case .latest(let known) = release.history else { return [] }
        let records = try await table(
            .secret, namespace: known.record.namespace, labelSelector: "owner=helm,name=\(release.id.name)", fieldSelector: nil)
        return records.rows.compactMap(ReleaseRevision.init).sorted { $0.number > $1.number }
    }

    /// Downloads and decodes a revision's record.
    public func record(of revision: ReleaseRevision) async throws -> HelmRecord {
        try HelmRecord(secret: try await object(revision.record))
    }
}

extension JSONValue {
    /// Converts the value to YAML. Sorts the keys alphabetically, so a change in key order doesn't
    /// appear in a diff.
    var yaml: String {
        get throws { try Yams.serialize(node: try node, allowUnicode: true, sortKeys: true) }
    }

    private var node: Node {
        get throws {
            switch self {
            case .null: Node("null")
            case .bool(let value): Node(value ? "true" : "false")
            case .integer(let value): Node(String(value))
            // Yams would write 0.5 as `5e-1`.
            case .number(let value): Node(String(value))
            case .string(let value) where value.contains("\n"): Node(value, Tag(.str), .literal)
            // Yams quotes a string that would otherwise read as another type, such as "9".
            case .string(let value): try value.represented()
            case .array(let values): .sequence(Node.Sequence(try values.map { try $0.node }))
            case .object(let members): .mapping(Node.Mapping(try members.map { (try $0.key.represented(), try $0.value.node) }))
            }
        }
    }
}
