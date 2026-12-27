import Foundation

/// What a line typed into the command palette asks for, following k9s:
///
/// - `pods`, `po`, or `deploy kube-system` shows a resource type, optionally in a namespace.
/// - `ctx staging` switches context, and `ns payments` switches namespace. `ns all` shows every namespace.
/// - `pf` shows the port-forwards.
/// - `helm` or `charts` shows the managed releases. `flux` and `argocd` show only that tool's releases.
/// - `owner Deployment/checkout-api` jumps to one of the selected row's owners.
public enum Command: Sendable, Equatable {
    case resource(ResourceType, namespace: NamespaceChoice?)
    case context(String)
    case namespace(NamespaceChoice)
    case forwards
    /// The Managed Releases table, with this text in the filter field.
    case releases(filter: String, namespace: NamespaceChoice?)
    /// An owner's `Kind/name`, or the empty string when the line has no name.
    case owner(String)
    /// The text names nothing Binnacle knows. The associated value is the message to show.
    case unknown(String)

    /// The commands that open the Managed Releases table, with the filter text that each one sets.
    /// A command takes precedence over a resource type with the same name, so `argocd` opens this
    /// table and `argocds` opens the Argo CD operator's `ArgoCD` type. Each pattern matches a whole
    /// cell, so `flux` leaves out a Helm release in the `flux-system` namespace.
    public static let releaseFilters = ["helm": "", "charts": "", "flux": "^flux$", "argocd": "^argo cd$"]

    public static func parse(_ text: String, types: [ResourceType]) -> Command {
        let words = text.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        guard let head = words.first?.lowercased() else { return .unknown("Type a resource name, such as pods.") }
        let argument = words.count > 1 ? words[1] : nil

        switch head {
        case "ctx", "context", "contexts":
            // A context's name can contain spaces.
            let name = words.dropFirst().joined(separator: " ")
            return name.isEmpty ? .unknown("Name a context: ctx <name>.") : .context(name)
        case "pf", "portforward", "port-forward", "portforwards":
            return .forwards
        case "owner":
            return .owner(argument ?? "")
        case let head where releaseFilters[head] != nil:
            return .releases(filter: releaseFilters[head] ?? "", namespace: argument.map(NamespaceChoice.init))
        default:
            // `ns payments` switches namespace. A bare `ns` lists the namespaces, like any other type.
            if let argument, ["ns", "namespace"].contains(head) { return .namespace(NamespaceChoice(argument)) }
            guard let type = ResourceType.named(head, in: types) else { return .unknown("No resource type is called \(head).") }
            return .resource(type, namespace: argument.map(NamespaceChoice.init))
        }
    }

    /// Returns the completions to show while the user types. The first word determines
    /// which completions it returns:
    ///
    /// - `owner`: the owners whose `Kind/name` contains the rest of the text, controller first.
    /// - `ns` and a space: the namespaces whose names contain the rest of the text.
    /// - `ctx`: the contexts whose names contain the rest of the text.
    /// - Anything else: the types and the managed releases commands that match the word.
    ///
    /// Types, namespaces, and contexts are sorted by how well they match. Exact names and short
    /// names come first, then names that start with the text, then names that contain it.
    public static func completions(
        for text: String, types: [ResourceType], owners: [OwnerReference], namespaces: [String] = [], contexts: [String] = []
    ) -> [Completion] {
        let words = text.split(separator: " ")
        let query = words.first.map { $0.lowercased() } ?? ""
        guard !query.isEmpty else { return [] }

        if query == "owner" {
            let name = words.dropFirst().joined(separator: " ").lowercased()
            let matches = owners.filter { name.isEmpty || $0.commandName.lowercased().contains(name) }
            return (matches.filter(\.controller) + matches.filter { !$0.controller }).map(Completion.owner)
        }

        let argument = words.dropFirst().joined(separator: " ").lowercased()
        func matches(_ names: [String]) -> [String] {
            func rank(_ name: String) -> Int {
                name.lowercased() == argument ? 0 : name.lowercased().hasPrefix(argument) ? 1 : 2
            }
            return names.filter { argument.isEmpty || $0.lowercased().contains(argument) }.sorted { (rank($0), $0) < (rank($1), $1) }
        }
        if ["ns", "namespace"].contains(query), text.contains(" ") {
            let all = "all".hasPrefix(argument) && !namespaces.contains(argument) ? [Completion.namespace(.all)] : []
            return all + matches(namespaces).map { .namespace(.named($0)) }
        }
        if ["ctx", "context", "contexts"].contains(query) { return matches(contexts).map(Completion.context) }

        func rank(_ type: ResourceType) -> Int? {
            let names = [type.resource, type.kind.lowercased()] + type.shortNames
            if names.contains(query) { return 0 }
            if names.contains(where: { $0.hasPrefix(query) }) { return 1 }
            if type.resource.contains(query) || type.group.contains(query) { return 2 }
            return nil
        }

        let matchingTypes = types.compactMap { type in
            rank(type).map { (completion: Completion.type(type), rank: $0, group: type.group.contains(".") ? 1 : 0, name: type.resource) }
        }
        // An exact command comes first, because Return runs it. A partly typed one comes after the
        // types that match equally well, so `:c` still completes to a type.
        let commands = releaseFilters.keys.filter { $0.hasPrefix(query) }.map { word in
            (completion: Completion.releases(word), rank: word == query ? -1 : 1, group: 2, name: word)
        }
        return (matchingTypes + commands)
            .sorted { ($0.rank, $0.group, $0.name) < ($1.rank, $1.group, $1.name) }
            .map(\.completion)
    }
}

/// One row the command palette offers under its field.
public enum Completion: Sendable, Hashable, Identifiable {
    case type(ResourceType)
    /// A command that shows managed releases, such as `helm`.
    case releases(String)
    case owner(OwnerReference)
    case namespace(NamespaceChoice)
    case context(String)

    public var id: String {
        switch self {
        case .type(let type): "type:\(type.id)"
        case .releases(let word): "releases:\(word)"
        case .owner(let owner): "owner:\(owner.uid)"
        case .namespace(let choice): "ns:\(choice.name ?? "")"
        case .context(let name): "ctx:\(name)"
        }
    }

    /// Returns the line to run when the user picks this completion while `text` is in the field.
    /// A type or a releases command replaces the first word and keeps the rest, such as a namespace.
    public func line(replacing text: String) -> String {
        func replacingFirstWord(with word: String) -> String {
            ([word] + text.split(separator: " ").dropFirst().map(String.init)).joined(separator: " ")
        }
        switch self {
        case .type(let type):
            return replacingFirstWord(with: type.id)
        case .releases(let word):
            return replacingFirstWord(with: word)
        case .owner(let owner):
            return "owner \(owner.commandName)"
        case .namespace(let choice):
            return "ns \(choice.name ?? "all")"
        case .context(let name):
            return "ctx \(name)"
        }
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
