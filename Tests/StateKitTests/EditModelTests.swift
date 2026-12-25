import Foundation
import KubeKit
import Testing
@testable import StateKit

@MainActor
@Suite struct EditModelTests {
    private final class ReadOnly { var refusal: String? }
    private let readOnly = ReadOnly()
    private let cluster = DemoCluster()
    private let model: EditModel

    init() async throws {
        let deployments = try #require(DemoCluster.types.first { $0.id == "deployments.apps" })
        let ref = ObjectRef(type: deployments, namespace: "payments", name: "checkout-api")
        let readOnly = readOnly
        model = EditModel(target: ref, yaml: try await cluster.yaml(ref), cluster: cluster) { readOnly.refusal }
    }

    /// Updates the object directly through the cluster client, as another person's change would.
    private func changeElsewhere(_ old: String, to new: String) async throws {
        let current = try await cluster.yaml(model.target)
        _ = try await cluster.update(model.target, yaml: current.replacing(old, with: new), dryRun: false)
    }

    private var review: EditModel.Review? {
        if case .reviewing(let review) = model.phase { review } else { nil }
    }

    private func changed(_ change: LineDiff.Line.Change) -> [String] {
        (review?.diff.hunks ?? []).joined().filter { $0.change == change }.map { $0.text.trimmingCharacters(in: .whitespaces) }
    }

    @Test func checkingShowsADiffAndApplyingSavesIt() async throws {
        #expect(!model.hasChanges)
        model.draft.replace("cpu: 250m", with: "cpu: 500m")
        #expect(model.hasChanges)

        await model.check()
        #expect(changed(.removed) == ["cpu: 250m"])
        #expect(changed(.added) == ["cpu: 500m"])
        #expect(review?.objectChanged == false)
        #expect(try await cluster.yaml(model.target).contains("cpu: 250m"))

        // Applying saves the text that the diff came from.
        model.draft.replace("cpu: 500m", with: "cpu: 900m")
        #expect(await model.apply())
        #expect(try await cluster.yaml(model.target).contains("cpu: 500m"))
        #expect(!model.hasChanges)
        #expect(model.phase == .editing(problem: nil))
    }

    @Test func checkingAnUnchangedDraftReportsNoChanges() async {
        await model.check()
        #expect(model.phase == .editing(problem: "No changes to apply."))
    }

    @Test func aRejectedDraftStaysInTheEditor() async throws {
        model.draft.replace("cpu: 250m", with: "cpu: a: b")
        let draft = model.draft
        let line = try #require(draft.split(separator: "\n").firstIndex { $0.contains("cpu: a: b") }) + 1
        await model.check()
        #expect(model.problemLine == line)
        #expect(model.problem?.contains("isn't valid YAML") == true)
        #expect(model.draft == draft)
    }

    @Test func aDraftWithoutAVersionIsRejected() async {
        model.draft.replace("  resourceVersion: \"48120\"\n", with: "")
        await model.check()
        #expect(model.problem == DraftError.versionChanged(expected: "48120").localizedDescription)
    }

    @Test func cancellingTheReviewKeepsTheDraft() async {
        model.draft.replace("cpu: 250m", with: "cpu: 500m")
        await model.check()
        model.cancelReview()
        #expect(model.phase == .editing(problem: nil))
        #expect(model.draft.contains("cpu: 500m"))
    }

    @Test func aChangeElsewhereBeforeTheCheckShowsADiffAgainstTheCurrentObject() async throws {
        model.draft.replace("cpu: 250m", with: "cpu: 500m")
        try await changeElsewhere("memory: 512Mi", to: "memory: 1Gi")
        await model.check()
        #expect(review?.objectChanged == true)
        // The draft doesn't have the other person's change, so applying it would undo that change.
        #expect(changed(.removed) == ["cpu: 250m", "memory: 1Gi"])
        #expect(changed(.added) == ["cpu: 500m", "memory: 512Mi"])

        // `objectChanged` stays true after the user cancels the review and checks again.
        model.cancelReview()
        await model.check()
        #expect(review?.objectChanged == true)
        #expect(await model.apply())
    }

    @Test func aChangeElsewhereDuringTheReviewShowsANewDiffInsteadOfApplying() async throws {
        model.draft.replace("cpu: 250m", with: "cpu: 500m")
        await model.check()
        try await changeElsewhere("memory: 512Mi", to: "memory: 1Gi")
        #expect(await !model.apply())
        #expect(review?.objectChanged == true)
        #expect(changed(.removed).contains("memory: 1Gi"))
        #expect(try await cluster.yaml(model.target).contains("cpu: 250m"))
    }

    @Test func aStatusChangeElsewhereDoesNotWarn() async throws {
        model.draft.replace("cpu: 250m", with: "cpu: 500m")
        try await changeElsewhere("phase: Running", to: "phase: Pending")
        await model.check()
        #expect(review?.objectChanged == false)
    }

    @Test func aDeletedObjectKeepsTheDraft() async throws {
        model.draft.replace("cpu: 250m", with: "cpu: 500m")
        try await cluster.delete(model.target)
        await model.check()
        #expect(model.problem?.contains("not found") == true)
        #expect(model.draft.contains("cpu: 500m"))
    }

    @Test func turningOnReadOnlyStopsTheCheckAndTheUpdate() async throws {
        model.draft.replace("cpu: 250m", with: "cpu: 500m")
        await model.check()
        readOnly.refusal = "prod-us-east is read-only."
        #expect(await !model.apply())
        #expect(model.problem == "prod-us-east is read-only.")
        await model.check()
        #expect(model.problem == "prod-us-east is read-only.")
        #expect(model.draft.contains("cpu: 500m"))
        #expect(try await cluster.yaml(model.target).contains("cpu: 250m"))
    }
}
