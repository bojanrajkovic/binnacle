# Binnacle

Binnacle is a macOS app for browsing and operating Kubernetes clusters. It has the single-key
actions of [k9s](https://k9scli.io) in a native window, with a sidebar, an inspector, and menus.

![The Pods table with a failing pod selected and its description in the inspector](plans/screenshots/pods-describe.png)

## What it does

- Lists every resource type the cluster serves, custom resources included, with the columns
  `kubectl get` prints.
- Filters the table as you type, and sorts by any column.
- Shows CPU and memory use on Pods and Nodes, like k9s, when the cluster runs metrics-server.
- Shows an object's description, YAML, and events in the inspector.
- Follows logs in a pane under the table, from one pod or every pod of a workload, with a
  regular-expression filter. The pane follows the selected row.
- Forwards a pod's or service's port to this Mac.
- Deletes, restarts, and scales, after a confirmation that names the object and the context.
  A context marked read-only in Settings refuses all three.

![Logs of a crash-looping container](plans/screenshots/pods-logs.png)

## Keys

The table takes k9s keys when it has focus. Every action on an object is also in the menu bar.

| Key | Action |
| --- | --- |
| `j` / `k` | Move down / up |
| `d` `y` `e` | Describe, YAML, events |
| `l` or `⌘⇧L` | Show or hide the logs pane |
| `⇧F` | Forward a port |
| `s` | Scale |
| `r` | Restart |
| `⌃D` | Delete |
| `/` | Filter the table |
| `:` or `⌘K` | Go to a resource type, namespace, or context |

The command field takes k9s-style commands: `pods`, `deploy kube-system`, `ns payments`,
`ctx staging`, `pf`.

## Build

Binnacle is a Swift package. It needs macOS 26 and the Xcode version in `.xcode-version`, but
there is no Xcode project.

```bash
make run
```

`make check` compiles and `make test` runs the tests. [PLAN.md](PLAN.md) indexes the design
documents, and [PROGRESS.md](PROGRESS.md) says what works.

To try the app without a cluster, run it with invented data:

```bash
BINNACLE_DEMO=1 build/Binnacle.app/Contents/MacOS/Binnacle
```
