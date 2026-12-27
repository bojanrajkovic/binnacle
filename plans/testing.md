# Testing

`make test` runs the unit tests. They decode recorded API responses from `Tests/*/Fixtures` and
never contact a cluster. `make test-kind` runs `KindTests` against a local kind cluster.

## The kind test suite

`make test-kind` runs `make kind-up`, then runs the `KindTests` target with
`BINNACLE_KIND_KUBECONFIG` set to `build/kind/kubeconfig`. Without that variable, every test in
`KindTests` is skipped, so `make test` compiles the target and stays offline.

The suite calls `LiveCluster` through `ClusterClient`, as the app does:

| Suite | Contexts | What it checks |
| --- | --- | --- |
| `ReadingTests` | `kind-binnacle-test` | version, discovery, namespaces, and a pod's table row, YAML, and events |
| `WorkloadTests` | `kind-binnacle-test` | scale, restart, and pod delete each fire `changes()`; a dry-run update leaves the object unchanged; an update fails for an old version, a misspelled field, or a deleted object; exec, port-forward, and logs reach the container |
| `ReleaseTests` | `kind-binnacle-test`, `oidc-service` | a new Helm record fires `releaseChanges()` and appears as a release; a user who can't list Secrets gets a list that says what's missing; the table of a release's objects shows `Missing` for an object that isn't in the cluster; `record(of:)` returns the values of each revision |
| `FileTransferTests` | `kind-binnacle-test` | files and folders are identical after a copy in either direction, a cancelled upload leaves the old file, an upload to a read-only folder fails, and Binnacle recognizes GNU tar's messages about changing files |
| `PluginCredentialTests` | `oidc-*`, `cert-admin` | each plugin user can list namespaces, the viewer can't delete, and requests keep working after the first credential expires |
| `SignInTests` | `oidc-service`, `oidc-admin` | Binnacle signs in to Dex without kubelogin, both through the sign-in form and with client credentials. It keeps working after the first token expires, asks for a new sign-in after Dex rejects a refresh token, and reports a wrong secret or an untrusted certificate |

`WorkloadTests`, `FileTransferTests`, and the viewer test change only objects that they create. Each
test creates a namespace called `binnacle-kt-<random>` with a one-replica Deployment called `web`,
and deletes the namespace when it finishes. The Deployment runs BusyBox. `FileTransferTests` also
runs it with Debian, because GNU and BusyBox `tar` behave differently.

The tests that wait for a credential to expire take about 140 seconds each, because each credential
is valid for two minutes. Swift Testing runs them in parallel with the other tests, so the whole suite takes
about two and a half minutes.

## The kind test cluster

`make kind-up` creates a local cluster called `binnacle-test` with Dex as its OIDC provider. It
writes the kubeconfig to `build/kind/kubeconfig` instead of `~/.kube/config`, where kind writes by
default. `make kind-down` deletes the cluster and `build/kind`.

Run `mise install` once to install kind, kubectl, and kubelogin at the versions in `mise.toml`.
kind needs a running Docker daemon. `up.sh` also needs OpenSSL 3.4 or newer on PATH, such as
Homebrew's `openssl@3`. macOS's own `openssl` is LibreSSL, which can't set an exact expiry time.

```bash
make kind-up
KUBECONFIG=build/kind/kubeconfig kubectl --context oidc-viewer get pods -A
```

The kubeconfig has five contexts:

| Context | User | Permissions |
| --- | --- | --- |
| `kind-binnacle-test` | kind's client certificate | `cluster-admin` |
| `oidc-admin` | `admin@binnacle.test` through kubelogin | `cluster-admin` |
| `oidc-viewer` | `viewer@binnacle.test` through kubelogin | `view` |
| `oidc-service` | the client `binnacle-service` through kubelogin | `view` |
| `cert-admin` | `cert-admin@binnacle.test` through `cert-plugin.sh` | `cluster-admin` |

```mermaid
flowchart LR
    subgraph Mac
        kubeconfig["build/kind/kubeconfig"] -->|exec| kubelogin
    end
    subgraph node["kind node"]
        apiserver["API server"]
        dex["Dex :32000"]
    end
    kubelogin -->|password or client credentials grant| dex
    kubelogin -->|ID token| apiserver
    apiserver -->|discovery and keys| dex
```

Dex runs on the node's network and listens on port 32000, which kind maps to `localhost:32000` on
the Mac. The API server runs on the node's network too, so kubelogin and the API server both
reach Dex at `https://localhost:32000/dex`. Both use that URL as the issuer, so the `iss` claim in
Dex's tokens matches the issuer the API server expects. `up.sh` makes a test CA and uses it to
sign Dex's certificate. The API server's `AuthenticationConfiguration` trusts that CA and maps the
token's `email` claim to the username `oidc:<email>`. A token from the client credentials
grant doesn't include an `email` claim, so its username is `oidc:<client ID>`.

For the two users, kubelogin uses the password grant, so no browser opens. Both passwords are
`binnacle`. `oidc-service` uses the client credentials grant. Dex
issues ID tokens that expire after two minutes, so a test can watch a token expire. Dex
stores its signing keys, sign-ins, and refresh tokens as Kubernetes objects in the `dex` namespace.
To make the app ask for a new sign-in, delete the refresh tokens and wait two minutes:

```sh
KUBECONFIG=build/kind/kubeconfig kubectl --context cert-admin -n dex delete refreshtokens.dex.coreos.com --all
```

A new cluster has new signing keys, so `up.sh` deletes kubelogin's token cache in
`build/kind/cache` on every run.

Use `cert-admin` to test exec plugins that print a client certificate instead of a token, as `tsh`
does. `up.sh` copies the cluster's CA out of the kind node into `build/kind/cluster-ca`. Each time
`scripts/kind/cert-plugin.sh` runs, it uses that CA to sign a new client certificate that expires
after two minutes. The API server takes the username from the certificate's common name.

Running `make kind-up` again on a running cluster reapplies the manifests, restarts Dex with a new
certificate, and rewrites the kubeconfig. `up.sh` reuses the test CA in `build/kind/tls`, because the running API server already
trusts it.
