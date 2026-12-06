# Architecture

Binnacle is one Swift package. Logic sits in two targets with no UI, each feature's views sit in
their own target, and the executable is the only place they meet.

```mermaid
graph TD
    Binnacle[Binnacle executable] --> ResourcesUI
    Binnacle --> LogsUI
    Binnacle --> ForwardsUI
    ResourcesUI --> BinnacleUI
    LogsUI --> BinnacleUI
    ForwardsUI --> BinnacleUI
    ResourcesUI --> StateKit
    LogsUI --> StateKit
    ForwardsUI --> StateKit
    Binnacle --> StateKit
    BinnacleUI --> KubeKit
    StateKit --> KubeKit
    KubeKit --> SwiftkubeClient
```

| Target | Holds |
| --- | --- |
| `KubeKit` | Everything about Kubernetes: kubeconfig, resource types, tables, logs, port-forward, the cluster client. |
| `StateKit` | The `@Observable @MainActor` models: one per window, plus the app-wide settings and port-forwards. |
| `BinnacleUI` | Fonts, metrics, colors, and small shared views. |
| `ResourcesUI` | The resource table and the Describe and Events views. |
| `LogsUI` | The log view. |
| `ForwardsUI` | The port-forward list and the sheet that starts one. |
| `Binnacle` | The app: windows, sidebar, inspector, command field, menus, settings, snapshots. |

A `*UI` target never imports another feature's `*UI` target. `KubeKit` and `StateKit` import no
AppKit or SwiftUI, so tests run without a window and an iOS app can reuse them.

## Talking to a cluster

`ClusterClient` is the protocol the models use. It has two implementations.

`LiveCluster` talks to a real API server through two clients:

- [swiftkube/client](https://github.com/swiftkube/client) parses the kubeconfig, runs credential
  plugins, discovers resource types, and watches for changes.
- `Transport`, a thin layer over `URLSession`, does what swiftkube has no call for: server-side
  tables, YAML, patches, deletes, log streams, and the port-forward WebSocket.

`Transport` takes its credentials from the same kubeconfig. A client certificate becomes a
PKCS#12 identity in memory, and a custom CA becomes the trust anchor for the server's
certificate.

`DemoCluster` serves invented data for one namespace, `payments`. Docs, screenshots, and the
model tests use it. `BINNACLE_DEMO=1` runs the whole app on it.

### Tables

Every table is a server-side Table: a `GET` with
`Accept: application/json;as=Table;v=v1;g=meta.k8s.io`. The API server answers with column
definitions and one row of cells per object, the same data `kubectl get` prints. A custom
resource's columns come from its definition's `additionalPrinterColumns`, so it needs no code
here.

`ResourceTable` decodes the answer. It sorts Age by creation time and numeric columns as
numbers. `Health` grades a row from its Status and Ready cells, which is what colors a row.
`RowFilter` matches the filter text against every cell; a leading `!` inverts it.

### Keeping a table current

```mermaid
sequenceDiagram
    participant W as WindowModel
    participant C as LiveCluster
    participant A as API server
    W->>C: table(type, namespace)
    C->>A: GET …?as=Table
    A-->>W: columns and rows
    W->>C: changes(type, namespace)
    C->>A: watch
    A-->>C: event
    C-->>W: changed
    Note over W: wait 400 ms for more events
    W->>C: table(type, namespace)
```

A watch event carries a whole object, not table cells, so the event only says that something
changed. The window then fetches the table again. It waits 400 ms first, so a rollout that
touches fifty pods causes one fetch.

### Logs

`LogsModel` reads one pod, or every pod of a workload merged. `podSelector(for:)` finds a
workload's pods from its label selector. Each pod's log is one streamed `GET` read line by line
into a `LogBuffer`, which keeps the latest 50,000 lines and counts the ones it dropped.

Changing the pod, container, or the Previous and Follow switches restarts the streams. Each
stream appends only while it belongs to the current run, because a cancelled stream can still
deliver lines it had buffered.

### Port-forward

`PortForwarder` listens on `127.0.0.1` with `NWListener`. For each local connection it opens one
WebSocket to the pod's `portforward` subresource, using the `v4.channel.k8s.io` protocol:

- The first byte of every frame is a channel: 0 carries data and 1 carries errors.
- The first frame on each channel is the port number, two bytes, little-endian.

`PortForwardFrame` encodes and decodes frames. A forward to a service resolves the service's
port to a container port on one ready pod, as `kubectl port-forward` does. `ForwardStore` owns
every forward in the app and stops them all on quit.

## A window

Each window has one `WindowModel`, bound to one context. It holds the connection state, the
resource types, the namespace, the table, the selection, and the inspector's content.

`Command` parses the command field's text: a resource name or short name with an optional
namespace (`deploy kube-system`), `ns <name>`, `ctx <name>`, or `pf`.

`WindowAction` is every action a window can take. One enum feeds three places: the table's
single-key shortcuts (`WindowAction.forKey`), the menu bar, and the row's context menu. An action
that changes the cluster goes through `WindowModel.request`, which sets `pendingAction` and
waits for the confirmation alert. `refusal(for:)` says why an action can't run, such as a
read-only context.

`AppModel` holds what windows share: the kubeconfig's contexts, `Settings`, and `ForwardStore`.

## Tests

Tests never contact a cluster. `KubeKitTests` decodes recorded API responses from
`Tests/KubeKitTests/Fixtures` and covers table decoding, sorting, filtering, health, the resource
catalog, command parsing, log parsing, and port-forward framing. `StateKitTests` drives a
`WindowModel` against `DemoCluster`.
