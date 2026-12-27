import KubeKit
import Observation

/// The state of one managed release's page. It contains the release's Helm history, a comparison of
/// two revisions, and the latest revision's record.
@Observable @MainActor
public final class ReleaseModel {
    /// The part of a Helm record that the History tab compares.
    public enum Part: String, CaseIterable, Sendable, Identifiable {
        case values = "Values"
        case manifest = "Manifest"

        public var id: String { rawValue }
    }

    /// Helm's message for the selected revision, and the diff between that revision and another
    /// one.
    public struct Comparison: Equatable, Sendable {
        public let revision: ReleaseRevision
        public let message: String
        /// Nil when there's no other revision to compare with.
        public let base: ReleaseRevision?
        public let diff: LineDiff?
    }

    /// What the user chose to compare.
    private struct Choice: Equatable {
        let revision: ReleaseRevision
        let base: ReleaseRevision?
        let part: Part
    }

    public private(set) var release: Release
    /// The revisions that Helm kept, newest first.
    public private(set) var revisions: [ReleaseRevision] = []
    /// The latest revision's record, which the Values, Manifest, and Notes tabs show.
    public private(set) var latest: HelmRecord?
    /// Nil until the records for the current choices load.
    public private(set) var comparison: Comparison?
    /// The reason that there's no history to show.
    public private(set) var problem: String?
    /// The reason that the latest revision's record can't be shown.
    public private(set) var latestProblem: String?
    /// The reason that Binnacle can't compare the chosen revisions.
    public private(set) var comparisonProblem: String?

    /// The selected revision's number.
    public var selection: Int? { didSet { if selection != oldValue { startComparing() } } }
    public var part = Part.values { didSet { if part != oldValue { startComparing() } } }
    public var base = ComparisonBase.previous { didSet { if base != oldValue { startComparing() } } }

    private let cluster: any ClusterClient
    private let context: String
    /// The finished and unfinished downloads of records. `record(of:)` reuses them, so it downloads
    /// each record only once.
    private var records: [ReleaseRevision: Task<HelmRecord, any Error>] = [:]
    private var choice: Choice?
    private var comparing: Task<Void, Never>?
    /// The number of times that each kind of load has started. A load checks this number before it
    /// stores its result, so a slow response can't replace a newer one.
    private var loadCount = 0
    private var compareCount = 0

    init(release: Release, cluster: any ClusterClient, context: String) {
        self.release = release
        self.cluster = cluster
        self.context = context
        problem = release.historyProblem
    }

    public var selectedRevision: ReleaseRevision? { revisions.first { $0.number == selection } }

    /// Whether the user can compare the selected revision with the current one. False when the
    /// newest revision is selected, because that's the current revision.
    public var canCompareWithCurrent: Bool { selection != revisions.first?.number }

    /// Lists the revisions, then loads the comparison and the latest revision's record. If the
    /// newest revision was selected and Helm has added another one, selects the added revision.
    func load(_ release: Release) async throws {
        self.release = release
        problem = release.historyProblem
        guard problem == nil else { return }
        loadCount += 1
        let load = loadCount
        let found = try await cluster.revisions(of: release)
        guard load == loadCount else { return }
        guard let newest = found.first else {
            problem = "Helm has no records for this release. Someone may have uninstalled it."
            return
        }
        let followsNewest = selection == nil || selection == revisions.first?.number || !found.contains { $0.number == selection }
        revisions = found
        if followsNewest { selection = newest.number }
        startComparing()
        await loadLatest(newest, load: load)
        await comparing?.value
    }

    private func loadLatest(_ newest: ReleaseRevision, load: Int) async {
        do {
            let record = try await record(of: newest)
            if load == loadCount { (latest, latestProblem) = (record, nil) }
        } catch {
            if load == loadCount { (latest, latestProblem) = (nil, error.localizedDescription) }
        }
    }

    /// Compares the revisions that the user chose. If the choice is the same as before, leaves the
    /// comparison on screen.
    private func startComparing() {
        let choice = selectedRevision.map {
            Choice(revision: $0, base: revisions.base(for: $0, canCompareWithCurrent ? base : .previous), part: part)
        }
        guard choice != self.choice || comparisonProblem != nil else { return }
        self.choice = choice
        compareCount += 1
        let count = compareCount
        comparison = nil
        comparisonProblem = nil
        guard let choice else { return }
        comparing = Task {
            do {
                let selected = try await record(of: choice.revision)
                var diff: LineDiff?
                if let other = choice.base {
                    let old = try await record(of: other)
                    diff = await Self.diff(from: old[choice.part], to: selected[choice.part])
                }
                guard count == compareCount else { return }
                comparison = Comparison(revision: choice.revision, message: selected.message, base: choice.base, diff: diff)
            } catch {
                if count == compareCount { comparisonProblem = error.localizedDescription }
            }
        }
    }

    /// Compares two texts off the main actor, because a manifest can have tens of thousands of lines.
    @concurrent private nonisolated static func diff(from old: String, to new: String) async -> LineDiff {
        LineDiff(from: old, to: new)
    }

    private func record(of revision: ReleaseRevision) async throws -> HelmRecord {
        let download = records[revision] ?? Task { [cluster] in try await cluster.record(of: revision) }
        records[revision] = download
        do {
            return try await download.value
        } catch {
            // Remove the failed download, so the next request downloads the record again.
            records[revision] = nil
            throw error
        }
    }

    /// Returns the reason that the user can't copy a rollback command, or nil when they can.
    public func rollbackRefusal(for revision: ReleaseRevision) -> String? {
        release.rollbackRefusal ?? (revision.number == revisions.first?.number ? "This is the current revision. Select an older one." : nil)
    }

    public func rollbackCommand(to revision: ReleaseRevision) -> String {
        release.rollbackCommand(to: revision, context: context)
    }
}

extension HelmRecord {
    fileprivate subscript(part: ReleaseModel.Part) -> String {
        switch part {
        case .values: values
        case .manifest: manifest
        }
    }
}
