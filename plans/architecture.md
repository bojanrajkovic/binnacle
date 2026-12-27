# Architecture

Binnacle is one Swift package and two apps. Logic is in two targets with no UI, each feature's views
are in their own target, and only the apps combine features.

```mermaid
graph TD
    Mobile[Mobile/App for iPhone and iPad] --> ResourcesUI
    Mobile --> LogsUI
    Mobile --> ShellUI
    Mobile --> ContextsUI
    Mobile --> EditUI
    Mobile --> ReleasesUI
    ContextsUI --> BinnacleUI
    ContextsUI --> StateKit
    Mobile --> StateKit
    Binnacle[Binnacle executable] --> ResourcesUI
    Binnacle --> LogsUI
    Binnacle --> ForwardsUI
    Binnacle --> TransferUI
    Binnacle --> EditUI
    Binnacle --> ReleasesUI
    Binnacle --> ShellUI
    ResourcesUI --> BinnacleUI
    LogsUI --> BinnacleUI
    ForwardsUI --> BinnacleUI
    TransferUI --> BinnacleUI
    EditUI --> BinnacleUI
    ReleasesUI --> BinnacleUI
    ShellUI --> BinnacleUI
    ResourcesUI --> StateKit
    LogsUI --> StateKit
    ForwardsUI --> StateKit
    TransferUI --> StateKit
    EditUI --> StateKit
    ReleasesUI --> StateKit
    EditUI --> Highlightr
    ShellUI --> StateKit
    ShellUI --> GhosttyTerminal
    Binnacle --> StateKit
    BinnacleUI --> KubeKit
    StateKit --> KubeKit
    KubeKit --> Yams
```

| Target | Holds |
| --- | --- |
| `KubeKit` | Everything about Kubernetes: kubeconfig, resource types, tables, logs, port-forward, exec, file transfer, the cluster client. |
| `StateKit` | The `@Observable @MainActor` models: one per window, plus the app-wide settings and port-forwards. |
| `BinnacleUI` | Fonts, metrics, colors, and small shared views. |
| `ResourcesUI` | The Mac's resource table, the cards for iPhone and iPad, and the Describe and Events views. |
| `LogsUI` | The log view. |
| `ForwardsUI` | The port-forward list and the sheet that starts one. |
| `TransferUI` | The sheet that copies files to and from a container. |
| `EditUI` | The read-only YAML view, the YAML editor, and the sheet that asks the user to confirm an edit. |
| `ReleasesUI` | The History tab of a managed release's page. |
| `ShellUI` | The Shell tab: a terminal from libghostty-spm attached to a shell in a container. |
| `ContextsUI` | The iPhone and iPad app's list of contexts and its kubeconfig import. |
| `Binnacle` | The Mac app: windows, sidebar, detail page, command palette, menus, settings, snapshots. |
| `Mobile/App` | The iPhone and iPad app: type list, cards page, object page. `xcodebuild` builds it from a project that XcodeGen writes. |

Both apps compile the views in `Sources/Binnacle/Shared`. Those views combine several features, so
they can't live in one feature's target.

A `*UI` target never imports another feature's `*UI` target. `KubeKit` and `StateKit` import no
AppKit or SwiftUI, so tests run without a window and both apps can use the two targets.

An iOS app can't start
another program or read `~/.kube/config`, so these parts of `KubeKit` compile only for macOS:

- Running credential plugins. On iOS, Binnacle signs in to the OIDC provider directly for a
  context that uses kubelogin, as
  [OIDC sign-in](#oidc-sign-in) describes. Connecting to a context that needs another plugin fails
  with `ExecPluginError.unsupported`.
- Reading the login shell's PATH.
- Copying folders, because Binnacle runs tar to pack and unpack them. On iOS, a folder copy fails with
  `FileTransferError.foldersNeedMac`.
- Loading the kubeconfig files that kubectl reads, which `Kubeconfig.load` does.

## The iPhone and iPad screens

The app has three pages: types, cards, and the object. One `NavigationSplitView` shows them at every
width. The app keeps that view when an iPhone Duo folds, because replacing it would end an open
shell.

| Screen | Left | Right |
| --- | --- | --- |
| Narrow | | The current page |
| Wide, no object open | Types | Cards |
| Wide, object open | Cards | The object |

The app doesn't set the column widths. SwiftUI moves the edge between the columns to the fold when an
iPhone Duo is half open. When a wide screen is in portrait, the left column is a drawer over the
right one. `MainView` closes the drawer after the user picks a type or a card.

Contexts come from a kubeconfig that the user imports. `Kubeconfig.importCandidates` splits it into
one small kubeconfig per context, and `ContextStore` saves each one as a Keychain item. The contexts
load as separate kubeconfigs instead of one merged file, because different clusters often use the
same user name. kubeadm names every cluster's admin `kubernetes-admin`, for example.

```mermaid
flowchart LR
    File["Kubeconfig file"] --> Split["importCandidates"]
    Split -->|supported| Store["ContextStore (Keychain)"]
    Split -->|"unsupported plugin, or a certificate in another file"| Reason["Listed with the reason"]
    Store -->|"one kubeconfig per context"| AppModel
```

### Syncing contexts from the Mac

When the user turns on sync in the Mac app's Settings, `AppModel` finds every context that another
device can use and copies it to iCloud Keychain. `AppModel` updates the copies each time the
kubeconfig loads or a context's read-only mark changes. `Kubeconfig.inliningCertificates` first
copies certificate files into the context, because the other device can't read them. It also
copies the files whose paths are in kubelogin's arguments.

```mermaid
flowchart LR
    Mac["Mac: AppModel"] -->|SyncChanges| Synced["SyncedContextStore (iCloud Keychain)"]
    Synced --> Device["iPhone or iPad: DeviceContexts"]
    Import["ContextStore (imported contexts)"] --> Device
    Device --> AppModel
```

Each item records the ID of the Mac that wrote it. A Mac changes only its own items, so it can't
overwrite or remove another Mac's contexts. If the kubeconfig fails to load, the Mac leaves its
items in place.

The iPhone and iPad app reads the synced items at launch and when it returns from the background. It
never changes them. If the user imported a context with the same name, the app uses the imported
one.

### Returning from the background

iOS closes a suspended app's connections. When the app returns from the background,
`WindowModel.resume` reloads the table and reads followed logs again.

`CardLayout` picks a card's fields from the server's columns. Every card reserves room for the
longest value in each column, so the fields line up from card to card.

## Talking to a cluster

`ClusterClient` is the protocol the models use. It has two implementations.

`LiveCluster` talks to a real API server. `Transport`, a thin layer over `URLSession`, makes every
request: resource types, server-side tables, watches, YAML, patches, deletes, log streams, and the
port-forward and exec WebSockets.

`ResourceType.discover` lists the resource types with one request for each version of each API
group, and sends those requests at the same time. If a group's request fails, Binnacle logs the
error and leaves out that group's types. Connecting fails if the connection drops, the server
rejects the credential (HTTP 401), or the server has too many requests (HTTP 429).

`KubeconfigFile` decodes the kubeconfig with [Yams](https://github.com/jpsim/Yams). It has only the
fields that Binnacle reads, so the iPhone app stores only those fields. `Kubeconfig.connection`
turns a context into `ConnectionSettings`: the server's address, how to sign in, and which
certificates to trust. As in kubectl, inline certificate data takes precedence over a file. Binnacle
resolves relative paths against the folder that contains the kubeconfig, as kubectl does. If
Binnacle can't read a certificate or key, connecting fails with an error that describes the problem.

KubeKit reads certificates and keys with Apple's Security framework and CryptoKit. It combines a
client certificate and its key into a `SecIdentity` in memory, and uses a custom CA as the trust
anchor for the server's certificate. The key can be an RSA key, or an EC key on the P-256, P-384, or
P-521 curve. Binnacle rejects post-quantum ML-DSA keys with a separate error message, because
Apple's TLS doesn't support them.

Binnacle checks the server's certificate unless the kubeconfig contains `insecure-skip-tls-verify:
true`. Both apps turn off App Transport Security, because it rejects a certificate from a private CA
even when the kubeconfig contains that CA. Binnacle ignores `tls-server-name`, so it can't connect to
a server whose certificate is valid only for the name in that setting.

### Credential plugins

A kubeconfig user can name an exec plugin, which is a command that prints a credential. Examples
are `kubelogin` for OIDC, `aws eks get-token`, and `gke-gcloud-auth-plugin`. `ExecPlugin` runs the
command and reads the token or client certificate that it prints.

An app opened from Finder gets launchd's PATH, `/usr/bin:/bin:/usr/sbin:/sbin`, which doesn't
include the directories where Homebrew and mise install plugins. `LoginPath` reads the PATH from the
user's login shell once per launch, with a five-second limit, and `ExecPlugin` looks the command up
on that PATH. `ExecPlugin` also passes the kubeconfig's `env` entries and `KUBERNETES_EXEC_INFO` to
the plugin. `Credentials` runs the plugin again before the credential expires.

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
before every request, so the first request after a refresh uses the new token.

A connection presents its client certificate once, in the TLS handshake. The API server checks
that certificate's expiry on every request, so a connection fails after its certificate expires.
When the plugin prints a new certificate,
`Transport` builds a new TLS identity and replaces its URLSession, so later requests open new
connections. Streams that are already open, such as watches and port-forwards, finish on the old
session. `session.reset()` isn't enough, because requests after a reset reuse the old connection
and get a 401 once the old certificate expires.

### OIDC sign-in

An iPhone or iPad can't run kubelogin, so Binnacle requests the tokens itself. A kubeconfig stores
OIDC settings only in kubelogin's arguments, so `OIDCSettings` reads the issuer, client, and scopes
from there. It
recognizes kubelogin by the arguments `get-token` and `--oidc-issuer-url`, because Azure has a
different plugin with the same name.

`OIDCProvider` supports two grants. With the client credentials grant, the client signs in with its
own secret instead of through a sign-in page. The provider doesn't issue a refresh token for this
grant, so Binnacle sends the same request again when the token expires. With the browser grant, the
user signs in on the provider's page. Like kubelogin, Binnacle sends the API server the ID token, or
the access token when the arguments include `--oidc-use-access-token`.

[AppAuth](https://github.com/openid/AppAuth-iOS) reads the provider's discovery document, sends the
token request, and checks the ID token's issuer, audience, and expiry. `OIDCProvider` also compares
the discovery document's issuer with the configured issuer, because AppAuth skips that check. AppAuth sends
every request through one URLSession, so `ProviderSession` looks up each provider's certificate
authorities by the server's address.

#### The browser grant

Providers allow kubelogin's clients to redirect only to `http://localhost`, and iOS can't close the
sign-in page when it reaches that address. `RedirectListener` is a small web server that runs in the
app. It receives the provider's redirect and responds with a second redirect, to a
`binnacle-sign-in` URL. iOS then closes the page and passes the URL to Binnacle.

`RedirectListener` starts listening again each time Binnacle returns to the foreground, because iOS
closes a suspended app's sockets.

```mermaid
sequenceDiagram
    actor User
    participant App as Binnacle
    participant Page as Sign-in page
    participant Listener as RedirectListener
    participant Provider as OIDC provider
    User->>App: Sign In…
    App->>Listener: listen on localhost:8000, or 18000
    App->>Page: open the provider's URL
    User->>Provider: sign in
    Provider-->>Page: redirect to localhost with a code
    Page->>Listener: GET /?code=…&state=…
    Listener-->>Page: redirect to binnacle-sign-in://done?code=…
    Page-->>App: close, and return the URL
    App->>Provider: exchange the code for tokens
    App->>App: save the tokens in the Keychain, and connect
```

Binnacle checks that the returned `state` matches the request, and AppAuth checks the ID token's
nonce. The code exchange uses PKCE, so another app that intercepts the code can't exchange it for
tokens. The kubeconfig can turn PKCE off. iOS loads the sign-in page, so the page trusts only the
certificate authorities that the device trusts. It ignores the ones in the kubeconfig.

Binnacle asks for the `offline_access` scope when the provider supports it, because many providers
return a refresh token only for that scope. `SignInStore` saves the tokens in this device's Keychain
and never syncs them. Providers such as Dex replace a refresh token each time it's used, so two
devices with the same refresh token would sign each other out. Contexts with the same provider,
client, and scopes share a sign-in. `SignInQueue` runs one refresh at a time for each sign-in,
because many providers accept a refresh token only once. `AppModel` removes a sign-in when no
context uses it.

`SignIn.nextStep` decides whether to use the saved token, refresh it, or ask the user to sign in. When
the user has to sign in, `Credentials` throws `SignInRequired`, and `WindowModel` changes its
connection to `needsSignIn`. The page opens only after the user taps **Sign In…**.

#### Choosing the credentials

`Credentials` caches the tokens from `OIDCProvider` the same way it caches a plugin's credentials.
`Kubeconfig.credentials(context:signIns:)` chooses whether to run the plugin or use `OIDCProvider`.
On the Mac, it always runs the plugin.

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
keeps the rows where any cell matches; a leading `!` inverts it. `RowFilter` ignores a leading `/`.
Typing `-l <selector>` and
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

A watch requests only each object's metadata. The window uses an event as a signal that something
changed, and then fetches the table again. It waits 400 ms first, and events that arrive during the
wait share one fetch. A rollout that touches fifty pods causes a few fetches, not fifty.

### Managed releases

The API server has no type for a Helm release, so `ClusterClient.releases` builds the list. It
requests tables of the Deployments, StatefulSets, DaemonSets, and CronJobs, and of the Secrets that
hold Helm's records. A table row includes the object's labels and annotations, so Binnacle can build
the list without downloading any Secret's data.

```mermaid
flowchart LR
    Workloads["Workload tables"] -->|"labels, annotations, Ready"| Group["Release.grouping"]
    Secrets["Secrets with owner=helm"] -->|"status, version"| Group
    Group --> List["ReleaseList"]
    List -->|"table(recordCharts:)"| Table["ResourceTable"]
    Record["One Helm record"] -->|"chart, when labels don't name it"| Table
```

`Release.grouping` finds each workload's release and the tool that manages it:

| Managed By | How a workload is recognized | Release name |
| --- | --- | --- |
| Argo CD | the `argocd.argoproj.io/tracking-id` annotation, plus a chart label or Helm's annotations | the Application's name |
| Flux | the `helm.toolkit.fluxcd.io/name` label | the `meta.helm.sh/release-name` annotation |
| Helm | a chart label, Helm's annotations, or `app.kubernetes.io/managed-by: Helm` | the `meta.helm.sh/release-name` annotation, or the `app.kubernetes.io/instance` label |

It skips a workload that has an owner, because operators copy a custom resource's labels to the
workloads they create. Argo CD doesn't update Helm's records, so a release that it took over shows
`old record` instead of a status. The table also includes releases that have only records, such as a
chart of custom resource definitions.

If the server returns 403 for a type, the list contains the releases found through the other types,
and `ReleaseList.problem` says what's missing. `WindowModel` shows that message as a notice.

`ResourceType.managedRelease` is the type of the table's rows, so the sort, filter, column layouts,
cards, and sidebar count work as they do for any other type. The API server doesn't serve it, so
`WindowModel.selectedRef` is nil on this table, and actions that need an object, such as Delete, are
disabled. `WindowModel.pageRef` refers to the selected release instead.

Flux stores Helm's records in the HelmRelease's namespace, which can differ from the namespace that it
installs the chart in. The `helm.toolkit.fluxcd.io/namespace` label on a workload contains the
HelmRelease's namespace, and `Release.grouping` uses it to find the release's records.

When labels don't say which chart is the release's own, `WindowModel` reads it from the latest record with
`HelmRecord`. It reads one record at a time after the table appears, because a record can be close to
1 MB.

#### A release's objects

Return on a release opens a table of the objects it installed. `ClusterClient.contents` finds out
which objects should exist, and `ClusterClient.table(of:)` looks for them in the cluster.

```mermaid
flowchart LR
    Record["Latest Helm record"] -->|manifest| Contents["ReleaseContents"]
    App["Argo CD Application"] -->|"status.resources"| Contents
    Fallback["Release.workloads"] -->|"when neither can be read"| Contents
    Contents -->|"one table request per type and namespace"| Table["ResourceTable"]
```

If the table requests don't return an object, its Status column shows one of these values:

- `Missing`: the server listed the type, and the object wasn't in the list.
- `No access`: the server returned 403 for the type.
- `Not served`: discovery doesn't list the type, or the table request failed with another error.

An object that shows `No access` or `Not served` may still exist, so its health is unknown.

Each row of this table has its own `ResourceTable.Row.type`, which `WindowModel.type(of:)` returns. In
a table with one type, `type(of:)` returns the table's type. Actions call `type(of:)`, so they use the
type of the selected object. Return on a release enters a scope, as Return on an owner does. The
scope's type is `ResourceType.releaseObject`.

A reload reads the Helm record again only when there's a new revision. The table watches Helm's
records and the workload types in the namespaces that the release uses. It doesn't watch other
types, because a watch on every type in the release could need dozens of connections.

#### A release's page

`d`, `v`, and `y` on a release open its History, Values, and Manifest tabs. The page is the same
detail page that objects use, so Back and the row keys work the same way. `WindowModel.detailTabs`
returns the page's tabs, and `WindowModel.releasePage` is the page's `ReleaseModel`.

The History tab reads the list of revisions from the labels on Helm's Secrets. The page downloads
only the latest revision's record and the records of the revisions that it compares. The user picks
which revision to compare the selected one with:

| Compare with | Diff starts from | Shows |
| --- | --- | --- |
| Previous | The next older revision that Helm kept | What the revision changed |
| Current | The newest revision | What a rollback to the selected revision would change |

Binnacle doesn't run rollbacks. Helm's client does the work of a rollback: it merges manifests, runs
hooks, and waits for objects to become ready. iOS can't run that client, so
`Release.rollbackCommand` builds a command for the user to copy. Flux and Argo CD may undo a manual
rollback, so the Copy Rollback Command button is disabled for their releases.

`Release.source` is the Argo CD Application or Flux HelmRelease that manages the release. The row lists
it as an owner, so `⇧J` and the `owner` command work as they do for an object.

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

### Column layout and wide mode

The table stores its column layout as a SwiftUI `TableColumnCustomization` and saves one layout per
resource type in `Settings.columnLayouts`. The table view encodes the layout to JSON because
StateKit doesn't import SwiftUI.

A column with a priority above 0 is a wide column. The server sets the priority on the columns that
`kubectl get -o wide` adds, and `ResourceTable.adding(usage:for:)` sets it on `%CPU/R` and
`%MEM/R`, so the Pods table fits a window about 1,000 points across. `⌃W` turns wide mode on or off
for the type on screen, and `Settings.wideTypes` lists the types that have it on. In wide mode, no
column shrinks below the width of its longest value, so the table scrolls sideways instead of
cutting text short.

The table always contains every column. Wide mode changes only whether a wide column shows by
default, so `⌃W` doesn't rebuild the table or reset its scroll position and focus. The header's
context menu lists every column, so you can also show one wide column on its own. Whether a column
shows depends on the mode and on the saved choice:

| Saved choice | Wide mode off | Wide mode on |
| --- | --- | --- |
| None, ordinary column | shown | shown |
| None, wide column | hidden | shown |
| Shown | shown | shown |
| Hidden | hidden | hidden |

SwiftUI saves every click in that menu as a choice. When a click sets a column back to the current
mode's default, `forgettingDefaults(since:columns:wide:)` removes the choice from the layout,
so the column follows the mode again.

The filter matches hidden columns too, so typing a pod's IP finds the pod in either mode.

### Editing YAML

`EditModel` stores a draft and the YAML that the draft started from. The server checks the draft with a
dry run, which returns the object that it would save. The user then confirms a diff between the current
object and that result. `LineDiff` doesn't compare the draft itself, because the server reorders keys
and drops comments.

```mermaid
sequenceDiagram
    actor User
    participant E as EditModel
    participant A as API server
    User->>E: apply the draft
    E->>A: PUT ?dryRun=All
    opt 409, once per attempt
        E->>A: GET the current object
        Note over E: set the draft's version to the current version
        E->>A: PUT ?dryRun=All
    end
    A-->>E: the object it would save
    E-->>User: diff
    User->>E: confirm
    E->>A: PUT
```

`ClusterClient.update` sends the whole object in a PUT. The server rejects the PUT if
`metadata.resourceVersion` is old, so an edit never overwrites a change that the user hasn't seen. The
tradeoff is that the server also rejects the edit when only the object's status has changed.

We don't use a patch because it would silently overwrite another person's change to the same field. A
server-side apply of the whole object would take ownership of every field and cause conflicts with
tools such as Helm.

The server skips the version check when the YAML has no version, so `checkResourceVersion` rejects a
draft whose version is missing or edited. `update` also requests strict field validation, because the
server accepts a misspelled field and drops it by default.

After a conflict, `EditModel` changes only the version line in the draft. If anything besides the
status changed, `Review.objectChanged` is true. The new diff then shows the other person's changes as
lines that the draft would undo.

The editor is an `NSTextView` on the Mac and a `UITextView` on iPhone and iPad. We don't use SwiftUI's
`TextEditor` because it can't turn off smart quotes, and smart quotes change the YAML. [Highlightr](https://github.com/raspu/Highlightr) colors the text. As the
user types, Highlightr recolors only the changed lines, so a line inside a multi-line string can get
the wrong colors. `YAMLHighlighting` corrects them by recoloring all the text after a pause in
typing.

When no edit is in progress, `YAMLText` shows the object's YAML in the YAML tab. It uses the same
Highlightr themes as the editor. An actor colors the text off the main thread, so the tab shows the
text without colors until the actor finishes.

`WindowModel.edit` is the edit in progress. Any action that leaves the object, including one you
add, must call `leaveEdit()` first and stop if it returns false. If the draft has changes,
`leaveEdit()` asks the user whether to discard them. When the user closes the window or quits,
`dismissalConfirmationDialog` asks the same question. When the user taps a card,
`ResourceCards` calls `select(_:then:)`, which calls `leaveEdit()` before it selects another row.

The user can lose a draft without being asked in two cases:

- The user or iCloud Keychain replaces or removes the open context, so `contextsChanged`
  disconnects.
- iOS closes the app in the background. Binnacle doesn't save drafts to disk, because a draft can
  contain a Secret.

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
| 2 | from the pod | Stderr, when the command runs without a TTY |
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

### File transfer

The Transfer Files sheet copies one file or folder between the Mac and a container.
`ContainerFiles` in KubeKit runs the copy. Each operation runs one `sh` script from `FileScript`
through `ClusterClient.exec`. The scripts run without a TTY, because a TTY changes line endings and
merges stderr into the output. A path reaches the script as an argument, so the shell never runs it
as code.

| Operation | Commands the image needs |
| --- | --- |
| List a folder | `sh` |
| Download a file | `sh`, `cat`. `stat` is optional. |
| Upload a file | `sh`, `cat`, `head`, `wc`, `rm`, `chmod`, `mv`. `df` is optional. |
| Download a folder | `sh`, `tar` |
| Upload a folder | `sh`, `head`, `wc`, `rm`, `mkdir`, `tar` |

```mermaid
flowchart TD
    subgraph Upload
        U1["Mac file, or folder packed by /usr/bin/tar"] -->|"head -c size"| U2["Temporary file beside the destination"]
        U2 --> U3{"Every byte arrived?"}
        U3 -->|no| U4["Delete it and report the failure"]
        U3 -->|"yes, a file"| U5["mv into place, or cat over an existing file"]
        U3 -->|"yes, a folder"| U6["tar -x into the destination"]
    end
    subgraph Download
        D1["cat or tar in the container"] --> D2["Temporary file on the Mac"]
        D2 --> D3{"Complete?"}
        D3 -->|no| D4["Delete it and report the failure"]
        D3 -->|yes| D5["Unpack a folder, then move into place"]
    end
```

**Uploads go to a temporary file first.** Writing straight to the destination would leave a
truncated file there when the connection drops. `head` in the container exits 0 even when its input
ends early, so the script checks the temporary file's size before it touches the destination. If
the size is wrong, the script deletes the temporary file, so Cancel only has to close the
connection. Cancel can't stop an upload whose last byte has arrived.

A new file gets the Mac file's mode and moves into place. An existing file keeps its mode and owner,
because `cat` writes into it. The container needs space for both copies, so the script checks the
free space first. If there isn't enough, it deletes the temporary file and leaves the old file
alone. If the write still fails, the error gives the path of the temporary file, which contains the
complete upload.

An upload into an existing folder replaces the files that have the same names and leaves the others
alone. The replaced files get the Mac files' modes. GNU tar keeps existing subfolders' modes.
BusyBox tar resets them.

**Upload scripts print their own exit code.** A script can fail before it reads all of its input,
for example when the disk is full. If it exited then, the server might not send the exit status, or
might close the connection during the upload. The sheet then couldn't show the reason. So the
script prints its messages and exit code, then discards input until Binnacle closes the connection.

The script's stderr goes to stdout, but redirecting it for the whole command would close the
original stderr. containerd would then also close the command's standard input and cut the upload
short. So the script runs in a subshell with its stderr redirected, and the outer shell keeps the
original stderr open.

**A folder download can succeed when `tar` exits 1.** GNU tar exits 1 when a file changed during
the copy, and the archive still has the other files. BusyBox tar also exits 1 when it stops
partway through. `DownloadCaveat` tells them apart by message:

| `tar` says | Result |
| --- | --- |
| A file changed | Binnacle keeps the copy and shows how many files changed |
| A file shrank or was deleted | Binnacle keeps the copy and lists the files in a warning |
| Any other message, no message, or any other nonzero exit code | The download fails and Binnacle keeps nothing |

A Mac disk usually ignores case in names. A folder that holds both `a` and `A` fails to download,
because tar would keep only one of them.

A download that replaces something on the Mac moves the old item to the Trash after the new copy
is complete.

`TransferModel` holds the sheet's state. Its `phase` is one enum, so the sheet can't show an error
and a progress bar together:

```mermaid
stateDiagram-v2
    choosing --> copying: Download
    choosing --> checking: Upload
    checking --> copying: nothing is there
    checking --> confirmingReplace: something is there
    checking --> choosing: Cancel
    checking --> failed: the check fails, or a file and a folder have the same name
    confirmingReplace --> failed: the context became read-only
    confirmingReplace --> copying: Replace
    confirmingReplace --> choosing: Cancel
    copying --> finished
    copying --> failed
    copying --> choosing: Cancel
```

The list below the path field shows the folder in the typed path. `TypedPath` splits the text into
the folder to list and the name to filter by. The model waits 150 ms before it lists a folder, so
when the user types a long path quickly, it lists only the last folder. It stores each listing until
the user switches containers, reloads, or uploads. A listing that takes longer than five seconds
fails.

A read-only context allows downloads and refuses uploads. The model checks the setting when an
upload starts and again when the user confirms Replace. An upload that's already running finishes.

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
says only that it's no longer in the table. If the YAML draft has changes, the page stays open so
the user can copy the text.

```mermaid
stateDiagram-v2
    Table --> Detail: d y v e l s, Return on a row that isn't an owner
    Table --> Scoped: Return on an owner or a managed release
    Scoped --> Scoped: Return on an owner
    Table --> Scoped: ⇧J on a row with an owner
    Scoped --> Scoped: ⇧J on a row with an owner
    Scoped --> Table: esc, breadcrumb, another sidebar type, command palette
    Scoped --> Detail: d y v e l s
    Detail --> Detail: d y v e l s switch tabs, j k step rows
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
row. The list uses the row's namespace, or none for a cluster-scoped owner. For a managed release,
the list uses the namespace in `Release.source`. When that namespace is nil, the list covers every
namespace. `Scope.entry` records which key entered the scope. A jump scope skips the background
check for a deleted origin: a rollout can replace the pod while its ReplicaSet stays, and a deleted
owner already empties the table.

`OwnerReference.type(in:)` finds the owner's type by group and kind and ignores the version,
because discovery lists each type at a single version and a reference can name an older version,
such as `apps/v1beta2`. When the cluster doesn't serve the owner's kind, the window shows a notice
with the kind.

`Command` parses the command palette's text: a resource name or short name with an optional
namespace (`deploy kube-system`), `ns <name>`, `ctx <name>`, `pf`, or `owner <Kind>/<name>`.
`helm`, `charts`, `flux`, and `argocd` show the managed releases, and take precedence over a
resource type with the same name.
`Command.completions` lists the types that match the text. After `owner`, it lists the selected
row's owners. After `ns` it lists namespaces, and after `ctx` it lists contexts. Each `Completion` builds its
command line, and `WindowModel.commandLine` decides whether Return runs that line or the typed text.

On iPhone and iPad, the user types both filters and commands in the search field.
If the text starts with `:`, `WindowModel.searchText` stores the rest in `commandText`. Otherwise,
it stores the text in `filterText`. `searchText` returns exactly what the user typed, because rewriting a search field's text during
typing can lose keystrokes.

On the Mac, the palette is a panel over the table or the detail page, open while `WindowModel.commandText`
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

The app passes `AppModel` a `ContextSource`, which is either demo data or a closure that loads a
kubeconfig. The Mac app's closure calls `Kubeconfig.load`, which compiles only for macOS.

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
catalog, command parsing, log parsing, quantity parsing, usage columns, port-forward framing, and
file transfer. The file transfer tests run the container scripts in the Mac's own `sh`.
`ResourcesUITests` covers which column choices Binnacle saves.
`StateKitTests` drives a `WindowModel` and a `TransferModel` against `DemoCluster`. A delete in
`DemoCluster` removes the object from later tables.
