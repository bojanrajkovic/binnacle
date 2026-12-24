import AsyncAlgorithms
import Foundation
import KubeKit
import Observation

/// The log view's state: which pods and container to read, and the lines read so far.
@Observable @MainActor
public final class LogsModel {
    /// The object the logs come from: a pod, or a workload or service whose pods' logs are merged.
    public private(set) var target: ObjectRef?
    public private(set) var pods: [PodInfo] = []
    public private(set) var buffer = LogBuffer()
    public private(set) var problem: String?
    public private(set) var isStreaming = false

    /// The pod to read. Nil reads every pod of the workload, merged.
    public var pod: PodInfo.ID? { didSet { if pod != oldValue { restart() } } }
    /// The container to read. Nil reads the pod's first container.
    public var container: String? { didSet { if container != oldValue { restart() } } }
    public var previous = false { didSet { if previous != oldValue { restart() } } }
    public var follow = true { didSet { if follow != oldValue { restart() } } }

    public var wrap = true
    public var showTimestamps = false
    public var filter = ""

    private var cluster: (any ClusterClient)?
    private var streams: [Task<Void, Never>] = []
    /// Incremented each time the streams stop. A cancelled stream can still deliver lines it had
    /// buffered, so each stream appends only while its number is current.
    private var run = 0
    /// How long lines collect before they're appended. Short enough that following feels live.
    private static let batchInterval = Duration.milliseconds(100)

    public init() {}

    public var lines: [LogLine] { buffer.filtered(by: filter) }
    /// Container names of the pods being read, for the picker.
    public var containers: [String] {
        var seen = Set<String>()
        return activePods.flatMap(\.containers).filter { seen.insert($0).inserted }
    }
    /// True when lines come from more than one pod, so each needs its pod's name.
    public var showsPodNames: Bool { activePods.count > 1 }

    private var activePods: [PodInfo] {
        pod.map { id in pods.filter { $0.id == id } } ?? pods
    }

    /// Finds the object's pods and starts reading them.
    public func open(_ ref: ObjectRef, cluster: any ClusterClient) async {
        stop()
        self.cluster = cluster
        target = ref
        pods = []
        pod = nil
        container = nil
        previous = false
        let run = run
        var found: [PodInfo] = []
        var failure: String?
        do {
            found = try await cluster.pods(for: ref)
            if found.isEmpty { failure = "\(ref.title) has no pods." }
        } catch {
            failure = error.localizedDescription
        }
        // A later open or stop replaced this one while it waited.
        guard run == self.run else { return }
        pods = found
        problem = failure
        restart()
    }

    public func stop() {
        run += 1
        for stream in streams { stream.cancel() }
        streams = []
        isStreaming = false
    }

    /// Reads the logs again after the app was in the background, where iOS closes its connections. A
    /// log that isn't being followed was read in full, so it stays as it is.
    public func resume() {
        if follow, target != nil { restart() }
    }

    /// Stops reading and clears `target`, so the next `open` starts a new stream, even for the
    /// same object.
    public func close() {
        stop()
        target = nil
        pods = []
        problem = nil
        buffer.removeAll()
    }

    public func clear() {
        buffer.removeAll()
    }

    /// The lines as plain text, for copying or saving.
    public func text() -> String {
        lines.map { line in
            [showsPodNames ? line.pod : nil, showTimestamps ? line.timestamp : nil, line.text].compactMap(\.self).joined(separator: " ")
        }.joined(separator: "\n")
    }

    private func restart() {
        stop()
        buffer.removeAll()
        guard let cluster, !activePods.isEmpty else { return }
        problem = nil
        isStreaming = true
        let options = LogOptions(container: container, previous: previous, follow: follow, tailLines: activePods.count > 1 ? 200 : 1000)
        var remaining = activePods.count
        let run = run

        streams = activePods.map { pod in
            Task { [weak self] in
                let name = options.container ?? pod.containers.first ?? ""
                do {
                    var options = options
                    options.container = name.isEmpty ? nil : name
                    // The API server sends the backlog all at once. Appending it line by line redraws
                    // and scrolls the view once per line, so lines are appended in batches instead.
                    let batches = try await cluster.logs(pod: pod, options: options)
                        .chunked(by: .repeating(every: Self.batchInterval))
                    for try await batch in batches {
                        guard let self, run == self.run else { return }
                        for line in batch { self.buffer.append(raw: line, pod: pod.name, container: name) }
                    }
                } catch {
                    // A cancelled stream reports an error too, and that isn't a problem to show.
                    if let self, run == self.run { self.problem = error.localizedDescription }
                }
                guard let self, run == self.run else { return }
                remaining -= 1
                if remaining == 0 { self.isStreaming = false }
            }
        }
    }
}
