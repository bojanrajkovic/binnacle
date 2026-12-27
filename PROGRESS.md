# Progress

This file lists what works, what is built but unverified, what isn't built, and the known problems.
[PLAN.md](PLAN.md) lists the documents that explain each part.

## Built and working

- Contexts from `KUBECONFIG` or `~/.kube/config`, with client-certificate, bearer-token, token-file,
  and exec-plugin credentials. Binnacle runs an exec plugin itself and runs it again 30 seconds
  before its credential expires. A client certificate's key can be an RSA key, or an EC key on the
  P-256, P-384, or P-521 curve. Each window connects to one context. Click the window title to
  switch contexts. The subtitle under the title shows the type, namespace, and row count.
- A sidebar of every resource type the cluster serves, grouped by API group. If an extension's API
  group is down, Binnacle still connects, but it leaves out that group's types. Pinned types appear
  at the top instead of in their API group. Pin and unpin from a row's context menu. Pinned types
  show their row count, which refreshes every minute. The count turns orange when a row is failing
  or is a Warning event.
- Tables with the API server's own columns for every type, custom resources included. Rows are
  colored by health. A watch keeps the table current. The Name column is wide enough for 63
  characters, the longest a pod name can be. Longer names are truncated in the middle, and
  hovering over one shows the full name.
- Return on a Deployment, StatefulSet, DaemonSet, ReplicaSet, Job, or Service shows its pods, as
  k9s does. Return on a Node shows the pods on it, in every namespace. Return on a CronJob shows
  its Jobs. A breadcrumb above the table shows the path, and `esc` goes back up a level and
  restores the row, filter, and sort that you left. Return on any other row, or on a Service
  without a selector, opens Describe. `⇧J` on a row with an owner, such as a pod, shows that
  owner alone in its type's table, as k9s does. `⇧J` on a ReplicaSet then shows its Deployment.
  On a row with several owners, `⇧J` lists them in the command palette, controller first.
- Managed Releases, in the sidebar's Pinned section, lists the charts that Helm, Flux, or Argo CD
  installed. Each row shows how many of the release's workloads are ready, plus its chart and the
  tool that manages it. Helm and Flux releases also show Helm's status, the revision, and the time of
  the last update. If you can't list Secrets or some workloads, a notice says what's missing. `:helm`
  and `:charts` open the table, and `:flux` and `:argocd` open it with that tool in the filter.
- Return on a managed release lists the objects it installed, of every type, in one table. The usual
  keys act on the selected object. If an object isn't in the cluster, its row shows `Missing`. If
  you can't list the object's type, the row shows `No access`. If you can't read the full list, the
  table has only the release's workloads, and a notice says why. The table doesn't include Helm
  hooks. The table refreshes when a workload or a Helm record changes. A change to any other type of
  object appears at the next refresh.
- `d`, `v`, and `y` on a managed release open its History, Values, and Manifest tabs, and a Notes tab
  shows the chart's notes. The History tab shows Helm's message for the selected revision, and
  compares that revision's values or manifest with the previous or current revision. Copy Rollback
  Command copies a `helm rollback` command for an older revision of a release that Helm manages. The
  Values tab shows passwords that are in the values, as `helm get values` does. `⇧J` shows the
  release's Argo CD Application or Flux HelmRelease. On iPhone and iPad, touch and hold a release to
  open its history. An Argo CD release has no Helm history.
- Filter (`/`) across every cell with a case-insensitive regular expression. `!` inverts it.
  The filter ignores a leading `/`.
  Typing `-l <selector>` and pressing Return adds a label chip, which the server applies. A typed
  pattern then filters the rows that come back. Sort by any column.
- Hide and show columns from the table header's context menu. Drag a header to move or resize its
  column. Binnacle saves a separate column layout for each resource type and restores it at
  launch.
- Wide mode (`⌃W` or View > Wide Columns) shows the columns that `kubectl get -o wide` adds, such
  as a pod's IP and node, plus `%CPU/R` and `%MEM/R`. Binnacle saves the setting for each resource
  type. The header's context menu always lists the wide columns, so you can show just one. Binnacle
  remembers a column that you show or hide there in both modes, unless you set it back to the
  current mode's default.
- The command palette opens over the table or a detail page with `:`, `⌘K`, or the Go to
  Resource toolbar button. It runs resource names and short names, `ns <name>`, `ctx <name>`,
  `pf`, and the managed releases commands. It completes resource types, namespaces, and contexts.
- CPU and memory use on Pods and Nodes when the cluster runs metrics-server, refreshed every 15
  seconds. Pods also show CPU and memory as a percentage of their requests and limits, sidecars
  included. Nodes show them as a percentage of their allocatable resources.
- The detail page replaces the table instantly, because `NavigationStack` on macOS switches pages
  in one frame. It has five tabs: Describe, YAML (colored, without managed fields), Events, Logs, and Shell. `j` and `k` step through objects on the page. If the object
  leaves the table, the page closes and the window shows a notice.
- Logs: follow, the previous run, pod and container pickers, every pod of a workload merged, a
  regular-expression filter, wrap, timestamps, copy, save. The buffer keeps about the latest
  50,000 lines.
- A shell in a container (`s` on a pod). It runs bash when the image has it, and sh otherwise. The
  shell keeps running on other tabs and ends when the page closes. Read-only contexts refuse new
  shells. Turning read-only on closes a shell that's waiting at its prompt. A shell that's
  running a command stays open. While the terminal has focus, every key goes to the shell,
  including Esc and the single-key shortcuts, so the hint bar shows only ⌘[. To leave the page,
  use ⌘[ or Back. Switching pods or containers clears the old screen while the new shell
  connects.
- Delete, restart, and scale, each after a confirmation that names the object, namespace, and
  context. Deleting a pod makes its Deployment replace it. Deleting a Deployment also removes its
  ReplicaSets and pods. Restart rolls out new pods for Deployments and StatefulSets.
- Editing YAML on the Mac, with `e`, the Edit button on the YAML tab, or Edit YAML in the menus.
  `⌘↩` asks the server to check the draft, then shows the changed lines to confirm. Binnacle keeps
  the draft after an error, when you switch tabs, and when someone deletes the object. If someone
  else changes the object during the edit, Binnacle compares the draft with the current object. It
  asks before any other action discards a changed draft, such as Back, another resource type,
  closing the window, or quitting.
- Editing YAML on iPhone and iPad, with Edit YAML in the object page's Actions menu. Apply checks the
  draft and shows the changed lines, as on the Mac. During an edit, Cancel and Apply
  replace the page's other buttons. If the user taps another card, Binnacle asks before it discards a
  changed draft. A button above the keyboard indents by two spaces. If iOS closes the app in the background, the draft is lost.
- Read-only contexts in Settings. In a read-only context, the Edit button is disabled. Delete,
  restart, and scale stop with a notice before the confirmation, and again at confirmation if the
  setting changed while the dialog was open. If a context becomes read-only during an edit, Binnacle
  doesn't check or save the draft, but keeps it open.
- Port-forward to a pod or a service. A service forward keeps working after its pods are replaced,
  because each new connection picks a ready pod. If a pod declares no ports, the Port-Forward
  sheet accepts any port you type, as `kubectl port-forward` does. Stopping a forward closes the local port.
- Transfer Files (`t` on a pod) copies a file or folder to or from a container. The sheet lists the
  container's folders as you type a path. It shows progress and asks before an upload replaces
  something. If you cancel or the connection drops before every byte arrives, the destination stays
  as it was. The image needs `sh` and standard commands such as `cat`, `head`, and `wc`, plus `tar`
  for folders. Read-only contexts allow downloads and refuse uploads.
- k9s keys on the table. Every action on an object is also in the menu bar and the row's context
  menu.
- An iPhone and iPad app. It lists the resource types, shows a card for each object, and opens an
  object in the five detail tabs. A narrow screen shows one page at a time, and a wide screen shows
  two. A shell keeps running when an iPhone Duo folds or unfolds.
- On iPhone and iPad, the namespace menu is above the cards. The search field accepts the same
  filters as the Mac's filter field. Text that starts with `:` is a command, such as
  `:deploy kube-system`, `:ns payments`, or `:ctx staging`, and the field suggests completions for
  it. `:pf` works only on the Mac.
- On iPhone and iPad, contexts come from a kubeconfig that you import from Files, or open in Binnacle
  from another app. The import lists the contexts that the device can't use, with the reason, and
  asks before it replaces a context. On the Contexts screen, you can mark a context read-only or
  remove it.
- The Mac app can sync its contexts to the iPhone and iPad app through iCloud Keychain. The switch is
  in Settings and starts off. A context that's read-only on the Mac is also read-only on the other
  devices. Contexts that use a token file or an unsupported credential plugin don't sync.
- On iPhone and iPad, Binnacle signs in to the OIDC provider directly for a context that uses
  kubelogin with the browser or client credentials grant. For the browser grant, the app shows
  **Sign In…**, which opens the provider's page. The app stays signed in after a relaunch if the
  provider issues refresh tokens. If the sign-in expires while a cluster is open, the app returns to
  the same table and namespace after the user signs in again.
- Delete, restart, and scale on iPhone and iPad, from a card's context menu or the object page's
  menu, with the Mac's confirmations.
- After the iPhone or iPad app returns from the background, it reloads the table and reads followed
  logs again. A shell that lost its connection keeps its last screen and shows Reconnect.
- Demo data (`BINNACLE_DEMO=1`) and window snapshots (`BINNACLE_SNAPSHOT_DIR`).

Reading has been run against a k3s v1.37 cluster with both credential kinds: tables, discovery of
50 API groups, descriptions, YAML, events, logs, and the usage columns. Changes and port-forwards
have been run against a `kind` v1.37 cluster through `WindowModel` and `ForwardStore`, the calls
the confirmation dialog and the Port-Forward sheet make, and checked with `kubectl` and `curl`.
The exec connection has been run against a `kind` v1.37 cluster with a Debian image (bash) and a
BusyBox image (sh). Those runs checked the prompt, a resize, an exit code, and the foreground
probe's `idle` and `busy` output. The Shell tab has also been tested by hand against the same
cluster: typing, ⌘[ to go back, ⌘, to open Settings, and turning read-only on and off. OIDC
sign-in through kubelogin has been tested against the `binnacle-test` kind cluster, including a
token that expired and was refreshed while the window stayed open. Client certificates from an
exec plugin have been tested with the `cert-admin` context. The test sent a request every five seconds
while one certificate expired and the plugin printed a new one. The Port-Forwards screen has also been tested by hand against that cluster in an 800-point window.
The tests started a service forward and a pod forward, watched the traffic counts update,
replaced a service's pods during a forward, and stopped a forward to check that the local port
closed.

The Mac's YAML editor has been tested by hand against a `kind` cluster. The tests covered an applied
change, a misspelled field, a change that someone else made during the edit, and an object deleted
during the edit. The iPhone and iPad editor has been tested only in the simulator, with demo data. Those
tests covered typing, the indent button, the back swipe, an applied change, a syntax error, and
tapping another card during an edit.

On the Mac, `SignInTests` ran both of Binnacle's OIDC sign-ins against the same cluster. The tests
covered expired tokens, a rejected refresh token, and a wrong client secret. In the iPhone Duo
simulator, the app signed in with both grants. The browser test covered closing the sign-in page,
relaunching the app, letting a sign-in expire, and switching to another app while the page was open.
On a physical iPhone Duo, the app also signed in with both grants. That browser test covered switching
to another app while the sign-in page was open.

The iPhone app has been run in the iPhone Duo simulator against that cluster: importing, replacing,
and removing a context, connecting again after a relaunch, opening a shell, and reading a pod's logs
before and after the app went to the background. The simulator doesn't suspend apps as a device does, so a connection
that iOS closes in the background is untested.

The Transfer Files sheet has been tested by hand against that cluster: typing a path, Tab and the
arrow keys, downloading a file, Show in Finder, replacing a file on the Mac, uploading a file and a
folder, both Replace prompts for uploads, cancelling an upload, a read-only context, and switching
contexts while the sheet was open. Folder downloads have been run only through `ContainerFiles`.

`.github/workflows/release.yml` built, signed, notarized, and attested the v0.1.0 release. Its
zip passes `shasum -c`, `gh attestation verify`, and Gatekeeper, and the app's notarization
ticket is stapled.

`make testflight` uploaded a build of the iPhone and iPad app, and the TestFlight app installed that
build on an iPhone Duo.

## Not built

- In Transfer Files: resuming a copy, copying several items at once, and images without a shell.
- For managed releases: rolling back, uninstalling, and showing the chart's default values.
- Some managed releases show the wrong tool or no status:
  - A release that Helm stores in ConfigMaps or an SQL database shows no status or revision.
  - An Argo CD release shows as Helm when Argo CD tracks it only by label.
  - A Flux release shows as Helm when it has no Deployment, StatefulSet, DaemonSet, or CronJob.
  - A Flux release shows no status when its HelmRelease is in a different namespace from its chart
    and the window shows only the chart's namespace.
- On iPhone and iPad: contexts that use a credential plugin other than kubelogin, kubelogin grants
  other than the browser and client credentials grants, port-forwards, and Transfer Files.

[PLAN.md](PLAN.md#later) lists the planned work.
