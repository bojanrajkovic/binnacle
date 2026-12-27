# Binnacle

Binnacle is a macOS app for browsing and operating Kubernetes clusters. It has the single-key
actions of [k9s](https://k9scli.io) in a native window, with a sidebar and menus. Opening an
object replaces the table with the object's detail page. Esc returns to the table.

![The Pods table with CPU and memory columns and a failing pod selected](plans/screenshots/pods.png)

## What it does

- Lists every resource type the cluster serves, custom resources included, with the columns
  `kubectl get` prints.
- Filters the table as you type, and sorts by any column.
- Shows CPU and memory use on Pods and Nodes when the cluster runs metrics-server, as k9s does.
- Shows an object's description, YAML, events, and logs on a detail page at the window's full
  width. `j` and `k` step to the next or previous object without leaving the page.
- Follows logs from one pod or every pod of a workload, with a regular-expression filter.
- Opens a shell in a container, in a terminal on the detail page.
- Forwards a pod's or service's port to this Mac.
- Copies files and folders to and from a container.
- Deletes, restarts, and scales, after a confirmation that names the object and the context.
  A context marked read-only in Settings refuses all three, won't open a shell, and won't upload files. Turning
  read-only on closes any shell that's waiting at its prompt.

![The detail page of a crash-looping pod, on its Logs tab](plans/screenshots/pods-logs.png)

## Keys

The table and the detail page handle k9s keys. Every action on an object is also in the menu bar.

| Key | Action |
| --- | --- |
| `j` / `k` | Move down / up. On a detail page, show the next / previous object |
| Return | Show what the row owns: a workload's, Service's, or Node's pods, or a CronJob's Jobs. Other rows open Describe |
| `esc` in a table opened from an owner | Go back to the owner's table |
| `⇧J` | Show the row's owner. With several owners, pick one in the command palette |
| `d` `y` `v` `l` or `⌘1`–`⌘4` | Open the detail page's Describe, YAML, Events, or Logs tab |
| `d` `v` `y` on a managed release | Open its history, values, or manifest |
| `e` or `⇧⌘E` | Edit the object's YAML. `⌘↩` shows the changes to confirm, and `esc` cancels the edit |
| `s` or `⌘5` on a pod | Open a shell in the pod |
| `esc` or `⌘[` | Return to the table |
| `⇧F` | Forward a port |
| `t` on a pod | Copy files to or from the pod |
| `s` on other types | Scale |
| `r` | Restart |
| `⌃D` | Delete |
| `⌃W` | Show or hide the wide columns, such as a pod's IP and node |
| `/` | Filter the table |
| `:` or `⌘K` | Go to a resource type, namespace, or context |

The command palette accepts k9s-style commands: `pods`, `deploy kube-system`, `ns payments`,
`ctx staging`, `pf`, `owner Deployment/checkout-api`. `helm`, `flux`, and `argocd` show managed
releases, and Return on a release lists the objects it installed.

## Build

Binnacle is a Swift package. It needs macOS 26 and the Xcode version in `.xcode-version`. The Mac
app has no Xcode project.

```bash
make run
```

`make check` compiles and `make test` runs the tests. [PLAN.md](PLAN.md) indexes the design
documents, and [PROGRESS.md](PROGRESS.md) says what works.

To try the app without a cluster, run it with invented data:

```bash
BINNACLE_DEMO=1 build/Binnacle.app/Contents/MacOS/Binnacle
```
