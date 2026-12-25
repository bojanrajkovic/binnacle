import Foundation
import KubeKit
import Observation

/// Edits one object's YAML. The model asks the server to check the draft, builds a diff for the user
/// to confirm, and then saves the draft.
///
/// The server rejects a draft if the object changed after the edit started. The model then fetches the
/// current object, sets the draft's `metadata.resourceVersion` to the current version, and checks the
/// draft again.
@Observable @MainActor
public final class EditModel {
    /// What applying the draft would change.
    public struct Review: Equatable, Sendable {
        /// The difference between the server's current object and the object that it would save.
        public let diff: LineDiff
        /// Whether the object changed after the edit started, apart from its status. When it's true,
        /// the diff can remove someone else's changes, because the draft doesn't include them.
        public let objectChanged: Bool
    }

    public enum Phase: Equatable, Sendable {
        /// `problem` is the reason that the last check or update failed.
        case editing(problem: String?)
        case checking
        case reviewing(Review)
        case applying(Review)
    }

    public let target: ObjectRef
    /// The context's name, for the confirmation.
    public let context: String
    public var draft: String
    public private(set) var phase: Phase = .editing(problem: nil)

    /// The line of a YAML syntax error in the draft, counting from 1.
    public private(set) var problemLine: Int?
    /// The number of checks and saves that have failed. A view compares this count to detect a new
    /// failure on the same line.
    public private(set) var failures = 0

    /// The server's YAML for the version in the draft's `metadata.resourceVersion`.
    private var original: String
    /// The text that the server checked, which is the text to save.
    private var reviewed = ""
    private var objectChanged = false
    private let cluster: any ClusterClient
    private let refusal: @MainActor () -> String?

    /// - Parameters:
    ///   - yaml: The object's current YAML, which the draft starts from.
    ///   - refusal: Returns the reason that the context is read-only, or nil when changes are allowed.
    ///     The model calls this before each check and update, because the setting can change during an
    ///     edit.
    public init(target: ObjectRef, yaml: String, cluster: any ClusterClient, refusal: @escaping @MainActor () -> String?) {
        self.target = target
        self.cluster = cluster
        self.refusal = refusal
        context = cluster.context.name
        original = yaml
        draft = yaml
    }

    /// Whether the draft has changes that closing the editor would discard.
    public var hasChanges: Bool { !draft.utf8.elementsEqual(original.utf8) }

    /// Whether the user can change the draft. It's false while the server checks or saves the draft,
    /// and while the diff is open.
    public var isEditing: Bool {
        if case .editing = phase { true } else { false }
    }

    /// The diff to confirm. It's nil while the user edits or the server checks the draft, and it
    /// stays set while the server saves the draft.
    public var review: Review? {
        switch phase {
        case .reviewing(let review), .applying(let review): review
        case .editing, .checking: nil
        }
    }

    public var problem: String? {
        if case .editing(let problem) = phase { problem } else { nil }
    }

    /// Asks the server to check the draft without saving it, and shows the diff if the check
    /// passes.
    public func check() async {
        guard case .editing = phase else { return }
        if let refusal = refusal() {
            phase = .editing(problem: refusal)
            return
        }
        phase = .checking
        problemLine = nil
        await dryRun(retryingConflict: true)
    }

    /// Closes the diff and goes back to editing the draft.
    public func cancelReview() {
        if case .reviewing = phase { phase = .editing(problem: nil) }
    }

    /// Sends the reviewed draft to the server. Returns whether the server saved it. If the object
    /// changed while the diff was open, the model shows a new diff instead.
    public func apply() async -> Bool {
        guard case .reviewing(let review) = phase else { return false }
        if let refusal = refusal() {
            phase = .editing(problem: refusal)
            return false
        }
        phase = .applying(review)
        do {
            original = try await cluster.update(target, yaml: reviewed, dryRun: false)
            draft = original
            objectChanged = false
            phase = .editing(problem: nil)
            return true
        } catch TransportError.status(409, _) {
            phase = .checking
            await updateVersionAndCheck()
        } catch {
            fail(error)
        }
        return false
    }

    /// - Parameter retryingConflict: Whether to update the draft's version and check again after a 409.
    ///   The second check passes false, because an object can change constantly during a rollout.
    private func dryRun(retryingConflict: Bool) async {
        do {
            reviewed = draft
            try checkResourceVersion(ofDraft: reviewed, matches: original)
            let result = try await cluster.update(target, yaml: reviewed, dryRun: true)
            let diff = await Self.diff(from: original, to: result)
            phase = diff.hunks.isEmpty
                ? .editing(problem: "No changes to apply.")
                : .reviewing(Review(diff: diff, objectChanged: objectChanged))
        } catch TransportError.status(409, _) where retryingConflict {
            await updateVersionAndCheck()
        } catch {
            fail(error)
        }
    }

    private func fail(_ error: Error) {
        failures += 1
        if case .invalidYAML(_, let line) = error as? DraftError { problemLine = line }
        phase = .editing(problem: error.localizedDescription)
    }

    /// Runs off the main actor, because comparing two large objects can take a while.
    @concurrent private static nonisolated func diff(from old: String, to new: String) async -> LineDiff {
        LineDiff(from: old, to: new)
    }

    /// Fetches the current object, sets the draft's version to match, and checks the draft again.
    private func updateVersionAndCheck() async {
        do {
            let current = try await cluster.yaml(target)
            guard let version = try resourceVersion(inYAML: current), let updated = replacingResourceVersion(inYAML: draft, with: version) else {
                phase = .editing(problem: "This object changed while you were editing. Put metadata.resourceVersion on its own line, indented two spaces, and apply again.")
                return
            }
            if try differsOutsideStatus(original, current) { objectChanged = true }
            original = current
            draft = updated
            await dryRun(retryingConflict: false)
        } catch {
            fail(error)
        }
    }
}
