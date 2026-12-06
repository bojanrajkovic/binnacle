# Progress

This file lists what works, what is built but unverified, what isn't built, and the known problems.
[PLAN.md](PLAN.md) lists the documents that explain each part.

## Built and working

- Contexts from `KUBECONFIG` or `~/.kube/config`, with client-certificate and bearer-token
  credentials. Each window connects to one context. Click the window title to switch contexts.
  The subtitle under the title shows the type, namespace, and row count.
- A sidebar of every resource type the cluster serves, grouped by API group. Pinned types appear at
  the top instead of in their API group. Pin and unpin from a row's context menu. Pinned types show their row count, which refreshes
  every minute. The count turns orange when a row is failing or is a Warning event.
- Tables with the API server's own columns for every type, custom resources included. Rows are
  colored by health. A watch keeps the table current.
- Filter (`/`) across every cell with a case-insensitive regular expression. `!` inverts it.
  Typing `-l <selector>` and pressing Return adds a label chip, which the server applies. A typed
  pattern then filters the rows that come back. Sort by any column.
- The command field (`:` or `⌘K`): resource names and short names, `ns <name>`, `ctx <name>`,
  `pf`, with completions.
- CPU and memory use on Pods and Nodes when the cluster runs metrics-server, refreshed every 15
  seconds. Pods also show CPU and memory as a percentage of their requests and limits, sidecars
  included. Nodes show them as a percentage of their allocatable resources.
- The detail page slides in over the table and has four tabs: Describe, YAML (without managed
  fields), Events, and Logs. `j` and `k` step through objects on the page. If the object leaves
  the table, the page closes and the window shows a notice.
- Logs: follow, the previous run, pod and container pickers, every pod of a workload merged, a
  regular-expression filter, wrap, timestamps, copy, save. The buffer keeps about the latest
  50,000 lines.
- Read-only contexts in Settings. Delete, restart, and scale ask for confirmation and name the
  object, namespace, and context.
- k9s keys on the table. Every action on an object is also in the menu bar and the row's context
  menu.
- Demo data (`BINNACLE_DEMO=1`) and window snapshots (`BINNACLE_SNAPSHOT_DIR`).

Reading has been run against a k3s v1.37 cluster with both credential kinds: tables, discovery of
50 API groups, descriptions, YAML, events, logs, and the usage columns.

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
- The six usage columns make the Pods table wider than any window under about 1,300 points, so
  the table scrolls sideways. You can't hide columns yet.
- Nobody has checked the detail page's slide-in animation, because snapshots show only the end
  state.
- The detail page header shows the row's Status column, which for some custom resources is a
  long message.
- Status colors are hard to read on the selected row. For example, red CrashLoopBackOff text sits
  on the blue selection.
