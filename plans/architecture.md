# Architecture

Binnacle is one Swift package. Logic sits in two targets with no UI, each feature's views sit in
their own target, and the executable is the only place they meet.

```mermaid
graph TD
    Binnacle[Binnacle executable] --> ResourcesUI
    Binnacle --> LogsUI
    Binnacle --> ForwardsUI
    Binnacle --> ShellUI
    ResourcesUI --> BinnacleUI
    LogsUI --> BinnacleUI
    ForwardsUI --> BinnacleUI
    ShellUI --> BinnacleUI
    ResourcesUI --> StateKit
    LogsUI --> StateKit
    ForwardsUI --> StateKit
    ShellUI --> StateKit
    ShellUI --> GhosttyTerminal
    Binnacle --> StateKit
    BinnacleUI --> KubeKit
    StateKit --> KubeKit
    KubeKit --> SwiftkubeClient
```

| Target | Holds |
| --- | --- |
| `KubeKit` | Everything about Kubernetes: kubeconfig, resource types, tables, logs, port-forward, exec, the cluster client. |
| `StateKit` | The `@Observable @MainActor` models: one per window, plus the app-wide settings and port-forwards. |
| `BinnacleUI` | Fonts, metrics, colors, and small shared views. |
| `ResourcesUI` | The resource table and the Describe and Events views. |
| `LogsUI` | The log view. |
| `ForwardsUI` | The port-forward list and the sheet that starts one. |
| `ShellUI` | The Shell tab: a terminal from libghostty-spm attached to a shell in a container. |
| `Binnacle` | The app: windows, sidebar, detail page, command palette, menus, settings, snapshots. |

A `*UI` target never imports another feature's `*UI` target. `KubeKit` and `StateKit` import no
AppKit or SwiftUI, so tests run without a window and an iOS app can reuse them.

## Talking to a cluster

`ClusterClient` is the protocol the models use. It has two implementations.

`LiveCluster` talks to a real API server through two clients:

- [swiftkube/client](https://github.com/swiftkube/client) parses the kubeconfig and discovers
  resource types.
- `Transport`, a thin layer over `URLSession`, makes every other request: server-side tables,
  watches, YAML, patches, deletes, log streams, and the port-forward and exec WebSockets.

Watches go through `Transport` because swiftkube's watch ends its stream whenever a network read
stops partway through a line. Most large events arrive in more than one read.

`Transport` takes its credentials from the same kubeconfig. A client certificate becomes a
PKCS#12 identity in memory, and a custom CA becomes the trust anchor for the server's
certificate.

### Credential plugins

A kubeconfig user can name an exec plugin, which is a command that prints a credential. Examples
are `kubelogin` for OIDC, `aws eks get-token`, and `gke-gcloud-auth-plugin`. Binnacle runs exec
plugins itself, in `ExecPlugin`, instead of letting swiftkube run them, for three reasons:

- An app opened from Finder gets launchd's PATH, `/usr/bin:/bin:/usr/sbin:/sbin`, so swiftkube
  can't find a plugin that Homebrew or mise installed. `LoginPath` reads the PATH from the user's login
  shell once per launch, with a five-second limit, and `ExecPlugin` looks the command up there.
- swiftkube ignores the kubeconfig's `env` entries and reads the credential once. Binnacle passes
  `env` and `KUBERNETES_EXEC_INFO` to the plugin, and runs it again before the credential expires.
- swiftkube keeps only the token from a plugin's output, but a plugin can print a client
  certificate instead.

```mermaid
sequenceDiagram
    participant T as Transport
    participant C as Credentials
    participant P as exec plugin
    participant A as API server
    T->>C: current()
    alt no credential, or it expires within 30 s
        C->>P: run with env and KUBERNETES_EXEC_INFO
        P-->>C: ExecCredential
    end
    C-->>T: token
    T->>A: request with Authorization: Bearer
    opt 401
        T->>C: reject, then current()
        T->>A: the same request, once
    end
```

Each `LiveCluster` has one `Credentials` actor. Callers that ask for a credential while the plugin
runs wait for that run instead of starting another. `Transport` asks `Credentials` for the token
before every request, so the first request after a refresh uses the new token. swiftkube's client
takes a fixed token, so `LiveCluster` builds a new client when the token changes and shuts the old
client down.

A connection presents its client certificate once, in the TLS handshake. The API server checks
that certificate's expiry on every request, so a connection fails after its certificate expires.
When the plugin prints a new certificate,
`Transport` builds a new TLS identity and replaces its URLSession, so later requests open new
connections. Streams that are already open, such as watches and port-forwards, finish on the old
session. `session.reset()` isn't enough, because requests after a reset reuse the old connection
and get a 401 once the old certificate expires.

`DemoCluster` serves invented data for one namespace, `payments`. Docs, screenshots, and the
model tests use it. `BINNACLE_DEMO=1` runs the whole app on it.

### Tables

Every table is a server-side Table: a `GET` with
`Accept: application/json;as=Table;v=v1;g=meta.k8s.io`. The API server answers with column
definitions and one row of cells per object, the same data `kubectl get` prints. A custom
resource's columns come from the `additionalPrinterColumns` in its definition, so Binnacle needs
no code for it.

`ResourceTable` decodes the answer. It sorts Age by creation time, and numbers and quantities such as `500Mi` by value.
`Health` grades a row from its Status (or Phase) and Ready cells, and the table colors the row by
that grade.

`RowFilter` holds the filter field's two parts. The label chips go to the server as one label
selector, joined with commas, which Kubernetes reads as "all of these". The typed pattern then
keeps the rows where any cell matches; a leading `!` inverts it. Typing `-l <selector>` and
pressing Return turns the selector into a chip. The selector reaches the server only after
Return, so typing it doesn't list the type again on every keystroke. Until then, `RowFilter`
ignores the `-l` text instead of matching it as a pattern. Return makes one chip from the whole
selector, even when it contains commas, because a set-based requirement such as
`env in (prod,staging)` has commas of its own.

```mermaid
flowchart LR
    Field["Filter field"] -->|"Return on -l text"| Chips["Label chips"]
    Field -->|"typed pattern"| Pattern
    Chips -->|"joined with commas"| Server["List request"]
    Server --> Rows["Rows"]
    Pattern -->|"matches cells"| Rows
```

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

When discovery lists the `metrics.k8s.io` group, the Pods and Nodes tables show usage columns
before Age, as k9s does:

| Table | Columns |
| --- | --- |
| Pods | CPU, MEM, %CPU/R, %CPU/L, %MEM/R, %MEM/L |
| Nodes | CPU, MEM, %CPU, %MEM |

The percentages need each pod's requests and limits, or each node's allocatable resources.
Requests for the Pods and Nodes tables add `includeObject=Object`, so the server sends each row's
whole object. `ResourceTable` reads an `Allotment` from that object. A pod's requests are the sum
of its app and sidecar containers' requests. A pod has a limit only when every one of them sets
one, because a container without a limit can use the whole node. Other init containers are left
out, because they've finished by the time the pod has usage to compare.

`Metrics` reads the metrics API's pod and node lists. `Quantity` parses values such as `250m` and
`512Mi`. `ResourceTable.adding(usage:for:)` inserts the columns. A usage cell is empty when the
row has no metrics yet. A percentage cell is also empty when there's no request, limit, or
allocatable value to divide by. Usage cells are `Cell.measured`: they show `250m` or `83%` and
sort by the number.

`WindowModel` keeps the server's table and the latest usage apart and merges them into `table`.
A watch reload replaces only the server's table, and a metrics poll replaces only the usage.
`WindowModel` fetches usage when the table opens and every 15 seconds after that. A failed fetch
hides the columns until the next one succeeds.

`%CPU/R` and `%MEM/R` start hidden, so the Pods table fits a window about 1,000 points wide. The
table stores its column layout as a SwiftUI `TableColumnCustomization` and saves one layout per
resource type in `Settings.columnLayouts`. The table view encodes the layout to JSON because
StateKit doesn't import SwiftUI.

### Logs

`LogsModel` reads one pod, or every pod of a workload merged. `podSelector(for:)` finds a
workload's pods from its label selector. Each pod's log is one streamed `GET` read line by line
into a `LogBuffer`. The buffer trims back to the latest 50,000 lines each time it grows 10% past
that, and counts the lines it dropped.

Logs are a tab of the detail page. While the Logs tab is open, `WindowModel` waits 150 ms after a
selection change, then opens `LogsModel` on the new row. Because of the wait, holding `j` opens
one stream, for the row where the selection stops. Leaving the tab or showing a type without logs
closes the stream.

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

### Shell

The Shell tab runs a shell in one container of a pod. `ClusterClient.exec` opens a WebSocket to
the pod's `exec` subresource and requests a TTY and stdin. It offers `v5.channel.k8s.io` and
falls back to `v4`. The first byte of every frame is a channel:

| Channel | Direction | Carries |
| --- | --- | --- |
| 0 | to the pod | Keystrokes |
| 1 | from the pod | Output. With a TTY, stderr arrives here too. |
| 3 | from the pod | A `Status` when the shell ends. The exit code is in `details.causes`. |
| 4 | to the pod | The terminal size, as `{"Width":80,"Height":24}` |

`ExecFrame` encodes and decodes the frames, and `ExecStatus` reads the `Status`. The command is
`sh -c "export BINNACLE_SHELL=<marker>; command -v bash >/dev/null && exec bash || exec sh"`, so
the shell is bash when the image has it and sh otherwise. The marker is a new UUID for each
connection.

Each argument of the command is a query item, so shell syntax ends up in the query. `Transport`
escapes every query character except letters, digits, and `-._~`, because the API server's Go
HTTP library reads an unescaped `+` as a space and rejects any query that contains an unescaped
`;`.

```mermaid
sequenceDiagram
    participant T as Terminal (ShellUI)
    participant C as ExecConnection
    participant P as Pod
    T->>C: keystrokes, resizes (channels 0 and 4)
    C->>P: WebSocket frames
    P->>C: output (channel 1)
    C->>T: ExecFrame.output
    P->>C: Status (channel 3), then close
    C->>T: ExecFrame.status
    T->>T: ShellModel.end shows why
```

`ShellModel` picks the pod and container and owns the connection. `ShellView` draws the terminal
with libghostty-spm. The terminal calls back on its own thread, so keystrokes and resizes go
through one `AsyncStream` to keep them in order. `ShellView` creates a new terminal view for each
connection, because the view reads the light or dark theme only when it appears.

The terminal takes keyboard focus when the Shell tab appears. Ghostty's default key bindings
handle Command shortcuts such as ⌘[, ⌘K, and ⌘, (Settings) before they reach the menu bar, so
`ShellTerminal` clears those bindings and binds only copy, paste, and select all.

The shell keeps running while the page shows another tab, and ends when the page closes or the
selection moves to another object. A read-only context refuses new shells, since a shell can
change anything in the container. When the shell exits, the tab says why and offers Reconnect.

When read-only turns on while a shell is open, `ShellModel` runs a second exec,
`ExecFrame.foregroundProbe`, in the same container. The probe finds the shell in `/proc` by its marker and compares the shell's
process group with the terminal's foreground process group:

| Answer | Meaning | What happens |
| --- | --- | --- |
| `idle` | The groups match, so the shell waits at its prompt. | The shell closes. |
| `busy` | A command such as `vim` or a build runs in the foreground. | The shell stays open. |
| anything else | The image lacks `grep` or hides `/proc`, or the probe didn't finish within 5 seconds. | The shell stays open. |

A shell that stays open runs until it exits or the page closes. While the context is read-only,
the tab hides Reconnect and disables the pod and container pickers.
`WindowModel` watches the setting with `Observations` and passes it to `ShellModel.setReadOnly`.

## A window

Each window has one `WindowModel`, bound to one context. It holds the connection state, the
resource types, the namespace, the table, the selection, the detail page's content, and the logs.

The window's main area is a `NavigationStack` with the table at its root. `WindowModel.detail`
is the open tab of the detail page, or nil while the table shows. The stack pushes the page
whenever `detail` is set. One optional records both whether the page is open and which tab it
shows, so the model can't have a tab selected while the table shows.

If the selected object leaves the table while its page is open, the page closes and shows a
notice. Moving the page to another row would show a different object with no warning. The object
can leave because someone deleted it or because a new label selector excludes it, so the notice
says only that it's no longer in the table.

```mermaid
stateDiagram-v2
    Table --> Detail: d y e l s, Return on a row that isn't an owner
    Table --> Scoped: Return on an owner
    Scoped --> Scoped: Return on an owner
    Table --> Scoped: ⇧J on a row with an owner
    Scoped --> Scoped: ⇧J on a row with an owner
    Scoped --> Table: esc, breadcrumb, another sidebar type, command palette
    Scoped --> Detail: d y e l s
    Detail --> Detail: d y e l s switch tabs, j k step rows
    Detail --> Table: esc, ⌘[, Back, object gone
```

### Opening an owner

Return on an owner's row replaces the table with what the owner owns: a workload's, Service's,
or Node's pods, or a CronJob's Jobs. KubeKit decides what to list. `ChildKind` picks Pods or Jobs
from the row and its type, and `ChildList` turns the owner's object into a list request:

| Owner | Lists | Matched by |
| --- | --- | --- |
| Deployment, StatefulSet, DaemonSet, ReplicaSet, Job, Service | Pods in the owner's namespace | Label selector from `spec.selector`, applied by the server |
| Node | Pods in every namespace | Field selector `spec.nodeName=<node>`, applied by the server |
| CronJob | Jobs in the owner's namespace | Owner UID in each row's `ownerReferences`, checked by the window |

The API server can't filter on owners, and a CronJob's Jobs may not share a label. So the window
lists every Job in the namespace and keeps the ones whose `ownerReferences` include the CronJob's
UID. Return on a Service whose Selector column reads `<none>` opens Describe.

`WindowModel.scopes` is a stack, because a CronJob opens its Jobs and each Job opens its pods.
Each `Scope` stores its origin, its `ChildList`, and the table it replaced: the type, selection,
filter, and sort. The origin is the row that the user entered the scope from. `esc` and the
breadcrumb pop scopes and restore that table. Picking another type in the sidebar or the command palette clears the stack. Changing the namespace returns to the type
the user started from, because the owner may not be in the new namespace. While a scope is open,
the sidebar keeps that starting type selected, so clicking it does nothing; the breadcrumb and
`esc` go back to it.

Inside a scope, the table ignores the namespace picker. It lists the owner's namespace, or every
namespace for a Node, because a Deployment's pods are always in its namespace and a Node's pods
can be in any. The scope's selector is joined with any `-l` chips. Scoped lists don't update the
sidebar counts. After each reload, the window fetches the owner in the background. If the server
returns 404, a notice says the owner was deleted, and the scope stays open so the last pods remain
visible.

### Jumping to an owner

`⇧J` goes the other way: from a row to the object that owns it, such as a pod's ReplicaSet. The
row's `ownerReferences` name the owner, so the jump sends only the list request for the owner's
type.
A row with one owner jumps straight to it. On a row with several owners, ⇧J opens the command
palette on `owner `. The palette lists the owners with the controller first, so Return jumps to
the controller. Rows with several owners are rare. An operator can add references so that
Kubernetes deletes an object only after its last owner, as with a ConfigMap that two Deployments
share. `owner <Kind>/<name>` jumps to that owner of the selected row. A bare `owner` jumps to the
row's only owner.

The jump enters a scope as Return does. The scope's origin is the row the user jumped from, and
it lists the owner's type with the field selector `metadata.name=<owner>`, which every type
supports. The table shows that one object, its watch keeps it current, and `esc` returns to the
row. The list uses the row's namespace, or none for a cluster-scoped owner. `Scope.entry` records which key
entered the scope. A jump scope skips the background check for a deleted origin: a rollout can
replace the pod while its ReplicaSet stays, and a deleted owner already empties the table.

`OwnerReference.type(in:)` finds the owner's type by group and kind and ignores the version,
because discovery lists each type at a single version and a reference can name an older version,
such as `apps/v1beta2`. When the cluster doesn't serve the owner's kind, the window shows a notice
with the kind.

`Command` parses the command palette's text: a resource name or short name with an optional
namespace (`deploy kube-system`), `ns <name>`, `ctx <name>`, `pf`, or `owner <Kind>/<name>`.
`Command.completions` lists the types that match the text. After `owner`, it lists the selected
row's owners instead. Each `Completion` builds the line that Return runs.

The palette is a panel over the table or the detail page, open while `WindowModel.commandText`
isn't nil. On macOS, SwiftUI's `@FocusState` can't focus a text field inside a toolbar item, so
the palette is a panel instead of a toolbar field. The palette closes on Esc, on Return, or when
its field loses focus. `WindowModel` then sets `focusRequest` to `.detail` if a detail page is
open and to `.table` otherwise, so the single-key shortcuts work again. After Return, it waits
for the command to run before it sets `focusRequest`, because most commands close the detail page.

`WindowAction` is every action a window can take. The single-key shortcuts, the menu bar, and the
row's context menu all perform these actions. `WindowAction.forKey` maps each key to an action,
and `windowKeys` handles the keys on the table and the detail page. It leaves keys alone while a
text field inside the page, such as the log filter, is being edited, and while the Shell tab's
terminal has focus. An action that changes the cluster goes through `WindowModel.request`, which
sets `pendingAction` and waits for the confirmation alert. `refusal(for:)` returns the reason an action can't run, for
example that the context is read-only.

`AppModel` holds what windows share: the kubeconfig's contexts, `Settings`, `ForwardStore`, and
one cluster client per context. A client stays open until the app quits, because a port-forward
started in a window keeps using it after that window closes.

A window starts several loads that can overlap: connecting, showing a destination, the table,
and the detail page. Each kind has a counter, and a load writes its result only while its number
is current, so a slow answer never replaces a newer one. Showing a destination needs its own
counter because a namespace change shows the same destination again, and only the count tells
the old show's watch and metrics poll from the new one's.

`WindowModel.counts` contains a `TypeCount` for each pinned type and for the type on screen. A
`TypeCount` has the type's row count in the current namespace and whether any row needs
attention, and the sidebar shows both. A poll lists every pinned type once a minute.
`togglePin` counts a newly pinned type right away. Each table load also updates the count for
the type on screen, unless a label selector filters the table. A type that's neither pinned nor
on screen has a stale count, so `counts` leaves it out. Changing the namespace clears the counts,
because they describe the old namespace.

A pinned type appears only in the sidebar's Pinned section, not in its API group. If it appeared
in both, the sidebar would show two rows for it and highlight both when it's selected.

The sidebar leaves out the `metrics.k8s.io` group. The app reads that group only for the usage
columns, and the group's tables show the same numbers as those columns.

## Tests

Tests never contact a cluster. `KubeKitTests` decodes recorded API responses from
`Tests/KubeKitTests/Fixtures` and covers table decoding, sorting, filtering, health, the resource
catalog, command parsing, log parsing, quantity parsing, usage columns, and port-forward framing.
`StateKitTests` drives a `WindowModel` against `DemoCluster`. A delete in `DemoCluster` removes
the object from later tables.
