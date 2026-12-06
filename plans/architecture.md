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
| `Binnacle` | The app: windows, sidebar, detail page, command field, menus, settings, snapshots. |

A `*UI` target never imports another feature's `*UI` target. `KubeKit` and `StateKit` import no
AppKit or SwiftUI, so tests run without a window and an iOS app can reuse them.

## Talking to a cluster

`ClusterClient` is the protocol the models use. It has two implementations.

`LiveCluster` talks to a real API server through two clients:

- [swiftkube/client](https://github.com/swiftkube/client) parses the kubeconfig, runs credential
  plugins, discovers resource types, and watches for changes.
- `Transport`, a thin layer over `URLSession`, makes the requests swiftkube has no API for:
  server-side tables, YAML, patches, deletes, log streams, and the port-forward WebSocket.

`Transport` takes its credentials from the same kubeconfig. A client certificate becomes a
PKCS#12 identity in memory, and a custom CA becomes the trust anchor for the server's
certificate.

`DemoCluster` serves invented data for one namespace, `payments`. Docs, screenshots, and the
model tests use it. `BINNACLE_DEMO=1` runs the whole app on it.

### Tables

Every table is a server-side Table: a `GET` with
`Accept: application/json;as=Table;v=v1;g=meta.k8s.io`. The API server answers with column
definitions and one row of cells per object, the same data `kubectl get` prints. A custom
resource's columns come from the `additionalPrinterColumns` in its definition, so Binnacle needs
no code for it.

`ResourceTable` decodes the answer. It sorts Age by creation time and numeric columns as numbers.
`Health` grades a row from its Status (or Phase) and Ready cells, and the table colors the row by
that grade. `RowFilter` matches the filter text against every cell; a leading `!` inverts it.

### Keeping a table current

```mermaid
sequenceDiagram
    participant W as WindowModel
    participant C as LiveCluster
    participant A as API server
    W->>C: table(type, namespace)
    C->>A: GET …?as=Table
    A-->>C: Table
    C-->>W: columns and rows
    W->>C: changes(type, namespace)
    C->>A: watch
    A-->>C: event
    C-->>W: changed
    Note over W: wait 400 ms for more events
    W->>C: table(type, namespace)
```

A watch event carries a whole object, not table cells, so the window uses it only as a signal
that something changed, and fetches the table again. It waits 400 ms first, and events that
arrive during the wait share one fetch. A rollout that touches fifty pods causes a few fetches,
not fifty.

### CPU and memory

When discovery lists the `metrics.k8s.io` group, the Pods and Nodes tables get usage columns
before Age, as in k9s:

| Table | Columns |
| --- | --- |
| Pods | CPU, MEM, %CPU/R, %CPU/L, %MEM/R, %MEM/L |
| Nodes | CPU, MEM, %CPU, %MEM |

The percentages need each pod's requests and limits, or each node's allocatable resources. The
Pods and Nodes table requests add `includeObject=Object`, so every row arrives with its whole
object, and `ResourceTable` reads an `Allotment` from it. A pod's requests are the sum of its
containers' requests. A pod has a limit only when every container sets one, because a container
without a limit can use the whole node.

`Metrics` reads the metrics API's pod and node lists, and `Quantity` parses values such as `250m`
and `512Mi`. `ResourceTable.adding(usage:for:)` inserts the columns. A cell is empty when the
pod has no metrics yet or nothing to take a percentage of. Usage cells are `Cell.measured`: they
show `250m` or `83%` and sort by the number.

`WindowModel` keeps the server's table and the latest usage apart and merges them into `table`.
A watch reload replaces only the server's table and a metrics poll only the usage, so neither
erases the other. It fetches usage when the table opens and every 15 seconds after that. A
failed fetch hides the columns until the next one succeeds.

### Logs

`LogsModel` reads one pod, or every pod of a workload merged. `podSelector(for:)` finds a
workload's pods from its label selector. Each pod's log is one streamed `GET` read line by line
into a `LogBuffer`. The buffer trims back to the latest 50,000 lines each time it grows 10% past
that, and counts the lines it dropped.

Logs are a tab of the detail page. While the Logs tab is open, a selection change opens
`LogsModel` on the new row after 150 ms. The wait means holding `j` opens one stream, for the row
it stops on. Leaving the tab, or a type without logs, closes the stream.

Changing the pod, the container, Previous, or Follow restarts the streams. Each
stream appends only while it belongs to the current run, because a cancelled stream can still
deliver lines it had buffered.

### Port-forward

`PortForwarder` listens on `127.0.0.1` with `NWListener`. For each local connection it opens one
WebSocket to the pod's `portforward` subresource, using the `v4.channel.k8s.io` protocol:

- The first byte of every frame is a channel: 0 carries data and 1 carries errors.
- The first frame on each channel is the port number, two bytes, little-endian.

`PortForwardFrame` encodes and decodes frames. A forward to a service picks a ready pod, or the
first pod when none is ready, and resolves the service's port to that pod's container port.
`ForwardStore` owns every forward in the app and stops them all on quit.

## A window

Each window has one `WindowModel`, bound to one context. It holds the connection state, the
resource types, the namespace, the table, the selection, the detail page's content, and the logs.

The window's main area is a `NavigationStack` with the table at its root. `WindowModel.detail`
is the open tab of the detail page, or nil while the table shows, and the stack pushes the page
whenever it is set. Because one optional holds both facts, a tab can't be chosen while no page
shows. If the selected object disappears from the table while its page is open, the page closes
with a notice instead of moving to another row, which would show a different object without
saying so.

```mermaid
stateDiagram-v2
    Table --> Detail: d y e l, Return, double-click
    Detail --> Detail: d y e l switch tabs, j k step rows
    Detail --> Table: esc, ⌘[, Back, object gone
```

`Command` parses the command field's text: a resource name or short name with an optional
namespace (`deploy kube-system`), `ns <name>`, `ctx <name>`, or `pf`.

`WindowAction` is every action a window can take. The single-key shortcuts
(`WindowAction.forKey`, handled by `windowKeys` on the table and the detail page), the menu bar, and the row's context menu all perform these actions. An
action that changes the cluster goes through `WindowModel.request`, which sets `pendingAction` and
waits for the confirmation alert. `refusal(for:)` returns the reason an action can't run, for
example that the context is read-only.

`AppModel` holds what windows share: the kubeconfig's contexts, `Settings`, `ForwardStore`, and
one cluster client per context. A client stays open until the app quits, because a port-forward
started in a window keeps using it after that window closes.

A window starts several loads that can overlap: connecting, the table, and the detail page. Each
kind has a counter, and a load writes its result only while its number is current, so a slow
answer never replaces a newer one.

## Tests

Tests never contact a cluster. `KubeKitTests` decodes recorded API responses from
`Tests/KubeKitTests/Fixtures` and covers table decoding, sorting, filtering, health, the resource
catalog, command parsing, log parsing, quantities and usage columns, and port-forward framing.
`StateKitTests` drives a `WindowModel` against `DemoCluster`, whose deletes remove the object
from later tables.
