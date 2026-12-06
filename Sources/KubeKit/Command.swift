import Foundation

/// What a line typed into the command field asks for, following k9s:
///
/// - `pods`, `po`, or `deploy kube-system` shows a resource type, optionally in a namespace.
/// - `ctx staging` switches context, and `ns payments` switches namespace. `ns all` shows every namespace.
/// - `pf` shows the port-forwards.
public enum Command: Sendable, Equatable {
    case resource(ResourceType, namespace: NamespaceChoice?)
    case context(String)
    case namespace(NamespaceChoice)
    case forwards
    /// The text names nothing Binnacle knows. The associated value is the message to show.
    case unknown(String)

    public static func parse(_ text: String, types: [ResourceType]) -> Command {
        let words = text.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        guard let head = words.first?.lowercased() else { return .unknown("Type a resource name, such as pods.") }
        let argument = words.count > 1 ? words[1] : nil

        switch head {
        case "ctx", "context", "contexts":
            return argument.map(Command.context) ?? .unknown("Name a context: ctx <name>.")
        case "pf", "portforward", "port-forward", "portforwards":
            return .forwards
        default:
            // `ns payments` switches namespace. A bare `ns` lists the namespaces, like any other type.
            if let argument, ["ns", "namespace"].contains(head) { return .namespace(NamespaceChoice(argument)) }
            guard let type = ResourceType.named(head, in: types) else { return .unknown("No resource type is called \(head).") }
            return .resource(type, namespace: argument.map(NamespaceChoice.init))
        }
    }

    /// The types to offer while the user types, best match first: exact names and short names,
    /// then names that start with the text, then names that contain it.
    public static func completions(for text: String, types: [ResourceType]) -> [ResourceType] {
        let query = text.split(separator: " ").first.map { $0.lowercased() } ?? ""
        guard !query.isEmpty else { return [] }

        func rank(_ type: ResourceType) -> Int? {
            let names = [type.resource, type.kind.lowercased()] + type.shortNames
            if names.contains(query) { return 0 }
            if names.contains(where: { $0.hasPrefix(query) }) { return 1 }
            if type.resource.contains(query) || type.group.contains(query) { return 2 }
            return nil
        }

        return types
            .compactMap { type in rank(type).map { (type, $0) } }
            .sorted { ($0.1, $0.0.group.contains(".") ? 1 : 0, $0.0.resource) < ($1.1, $1.0.group.contains(".") ? 1 : 0, $1.0.resource) }
            .map(\.0)
    }
}

/// A namespace selection: one namespace, or all of them.
public enum NamespaceChoice: Sendable, Hashable {
    case all
    case named(String)

    /// `all`, `*`, and `-A` mean every namespace.
    public init(_ text: String) {
        self = ["all", "*", "-a"].contains(text.lowercased()) ? .all : .named(text)
    }

    /// The namespace for an API path. Nil lists across namespaces.
    public var name: String? {
        if case .named(let name) = self { name } else { nil }
    }

    public var title: String { name ?? "All namespaces" }
}

extension ResourceType {
    /// Finds a type by plural name, short name, kind, or `resource.group`, ignoring case.
    /// When two groups share a name, a built-in group wins over a custom one.
    public static func named(_ name: String, in types: [ResourceType]) -> ResourceType? {
        let wanted = name.lowercased()
        let matches = types.filter {
            $0.id == wanted || $0.resource == wanted || $0.kind.lowercased() == wanted || $0.shortNames.contains(wanted)
        }
        return matches.first { !$0.group.contains(".") || $0.group.hasSuffix(".k8s.io") } ?? matches.first
    }
}
