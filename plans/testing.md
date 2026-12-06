# Testing

`make test` runs the unit tests. They decode recorded API responses from `Tests/*/Fixtures` and
never contact a cluster.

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

The kubeconfig has four contexts:

| Context | User | Permissions |
| --- | --- | --- |
| `kind-binnacle-test` | kind's client certificate | `cluster-admin` |
| `oidc-admin` | `admin@binnacle.test` through kubelogin | `cluster-admin` |
| `oidc-viewer` | `viewer@binnacle.test` through kubelogin | `view` |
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
    kubelogin -->|password grant| dex
    kubelogin -->|ID token| apiserver
    apiserver -->|discovery and keys| dex
```

Dex runs on the node's network and listens on port 32000, which kind maps to `localhost:32000` on
the Mac. The API server runs on the node's network too, so kubelogin and the API server both
reach Dex at `https://localhost:32000/dex`. Both use that URL as the issuer, so the `iss` claim in
Dex's tokens matches the issuer the API server expects. `up.sh` makes a test CA and uses it to
sign Dex's certificate. The API server's `AuthenticationConfiguration` trusts that CA and maps the
token's `email` claim to the username `oidc:<email>`.

kubelogin uses the password grant, so no browser opens. Both users' password is `binnacle`. Dex
issues ID tokens that expire after two minutes, so a test can watch a token expire. Dex keeps its
signing keys in memory. After the Dex pod restarts, the API server rejects tokens that the old pod
signed, so `up.sh` deletes kubelogin's token cache in `build/kind/cache` on every run.

Use `cert-admin` to test exec plugins that print a client certificate instead of a token, as `tsh`
does. `up.sh` copies the cluster's CA out of the kind node into `build/kind/cluster-ca`. Each time
`scripts/kind/cert-plugin.sh` runs, it uses that CA to sign a new client certificate that expires
after two minutes. The API server takes the username from the certificate's common name.

Running `make kind-up` again on a running cluster reapplies the manifests and rewrites the
kubeconfig. `up.sh` reuses the test CA in `build/kind/tls`, because the running API server already
trusts it.
