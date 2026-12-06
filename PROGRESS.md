# Progress

This file lists what works, what is built but unverified, what isn't built, and the known problems.
[PLAN.md](PLAN.md) lists the documents that explain each part.

## Built and working

- Contexts from `KUBECONFIG` or `~/.kube/config`, with client-certificate and bearer-token
  credentials. One context per window; the toolbar switches it.
- A sidebar of every resource type the cluster serves, grouped by API group, with pinned types on
  top. Pin and unpin from a row's context menu.
- Tables with the API server's own columns for every type, custom resources included. Rows are
  colored by health. A watch keeps the table current.
- Filter (`/`) across every cell with a case-insensitive regular expression. `!` inverts it, and
  `-l <selector>` sends a label selector to the server. Sort by any column.
- The command field (`:` or `⌘K`): resource names and short names, `ns <name>`, `ctx <name>`,
  `pf`, with completions.
- CPU and memory use on Pods and Nodes when the cluster runs metrics-server, refreshed every 15
  seconds. Pods also show each as a percentage of their requests and limits, and Nodes as a
  percentage of what they can allocate.
- The detail page slides in over the table with Describe, YAML with managed fields removed,
  Events, and Logs. `j` and `k` step through objects on the page. If the object disappears, the
  page closes and says so.
- Logs: follow, the previous run, pod and container pickers, every pod of a workload merged, a
  regular-expression filter, wrap, timestamps, copy, save. The buffer keeps about the latest
  50,000 lines.
- Read-only contexts in Settings. Delete, restart, and scale ask for confirmation and name the
  object, namespace, and context.
- k9s keys on the table. Every action on an object is also in the menu bar and the row's context
  menu.
- Demo data (`BINNACLE_DEMO=1`) and offscreen snapshots (`BINNACLE_SNAPSHOT_DIR`).

Reading has been run against a k3s v1.37 cluster with both credential kinds: tables, discovery of
50 API groups, descriptions, YAML, events, logs, and CPU and memory use.

## Built, not yet run against a cluster

- Delete, restart, and scale. The requests are written and the confirmation flow is tested
  against demo data, but no real object has been changed. Try them on a local `kind` cluster.
- Port-forward in the app. The frame encoding is tested. The listener and the Port-Forwards
  screen have run only on demo data.
- Credential plugins (`exec` in the kubeconfig). swiftkube runs them, but none of the
  contexts tested uses one.

## Not built

- A test suite that runs against a `kind` cluster.
- A release workflow. `make dist` exists and has not been run.
- A container shell, YAML editing, Helm, iPadOS and iOS.
  [PLAN.md](PLAN.md#later) lists them.

## Known problems

- The Name column truncates in a narrow window even when other columns have room to give.
- In a window narrower than about 1,300 points, the Pods table is wider than the window because
  of the six usage columns, and scrolls sideways. Columns can't be hidden yet.
- The slide-in animation of the detail page hasn't been seen: snapshots show only the end
  state.
- The detail page header takes its status from the table's Status column, which for some custom
  resources is a long message.
- Dark-mode snapshots draw some labels too dark. See
  [plans/build-system.md](plans/build-system.md#what-snapshots-get-wrong).
