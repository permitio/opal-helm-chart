# OPAL Helm chart

[![Chart checks](https://github.com/permitio/opal-helm-chart/actions/workflows/master.yaml/badge.svg)](https://github.com/permitio/opal-helm-chart/actions/workflows/master.yaml)
[![Latest release](https://img.shields.io/github/v/release/permitio/opal-helm-chart)](https://github.com/permitio/opal-helm-chart/releases)
[![License](https://img.shields.io/badge/license-Apache--2.0-blue)](LICENSE)

Use [OPAL](https://github.com/permitio/opal) to keep Kubernetes workloads in sync with changes
to policy and data. OPAL Server watches a Git repository. OPAL Client receives updates and loads
them into its embedded Open Policy Agent (OPA). Your application queries OPA on port `8181`.

[OPAL documentation](https://docs.opal.ac/) · [Chart versions](https://permitio.github.io/opal-helm-chart/index.yaml) · [Values](values.yaml) · [Schema](values.schema.json)

## Install a published version

Use Helm and kubectl with a Kubernetes cluster. Check the values for your chosen version first.
The configuration below describes this checkout and may include features awaiting publication.

```sh
helm repo add permitio https://permitio.github.io/opal-helm-chart
helm repo update permitio
helm search repo permitio/opal --versions
helm show values permitio/opal
helm upgrade --install opal permitio/opal --namespace opal --create-namespace --wait
```

CI tests the pinned server and client together for authentication and policy changes.
When overriding images, pin both digests and rerun the [policy update test](CONTRIBUTING.md#exercise-a-policy-update).

## Install this checkout with authentication

OPAL 0.10 requires keys. Use your secret manager to create two Kubernetes Secrets in the
release namespace. The server signs client tokens. The client never needs the signing key.

| Secret | Required entries |
| --- | --- |
| `opal-server-auth` | `OPAL_AUTH_PUBLIC_KEY`, `OPAL_AUTH_PRIVATE_KEY` and a random `OPAL_POLICY_REPO_WEBHOOK_SECRET` of at least 16 characters, even for polling |
| `opal-client-auth` | The same `OPAL_AUTH_PUBLIC_KEY` and an unexpired `OPAL_CLIENT_TOKEN` with type `client` |

Use the default OpenSSH format for the public key, or include `OPAL_AUTH_PUBLIC_KEY_FORMAT=pem`
in both Secrets for PEM. The private key uses PEM. Replace line breaks in PEM values with
underscores. For an encrypted key, add `OPAL_AUTH_PRIVATE_KEY_PASSPHRASE` to the server Secret.
If you issue tokens using the server's `/token` endpoint, configure `OPAL_AUTH_MASTER_TOKEN`
only on the server. See [OPAL's upgrade guide](https://docs.opal.ac/release-updates#before-you-upgrade).

If you already have one environment file per component, keep them outside the checkout with
restricted permissions. Run the following from the repository root in a new namespace.

```sh
kubectl create namespace opal
kubectl -n opal create secret generic opal-server-auth --from-env-file="$SERVER_ENV_FILE"
kubectl -n opal create secret generic opal-client-auth --from-env-file="$CLIENT_ENV_FILE"
helm lint . --strict
helm upgrade --install opal . --namespace opal --wait
helm test opal --namespace opal --logs
```

For an isolated example that generates temporary keys, starts the server, requests a signed
token and verifies a policy change, follow the [k3d walkthrough](CONTRIBUTING.md#exercise-a-policy-update).
The example uses disposable credentials. Never commit credentials or set them on the Helm command line.

The default install tracks an example policy repository. Verify that the client is ready,
then forward the OPA port to your machine.

```sh
kubectl get pods -n opal
kubectl port-forward -n opal service/opal-client 8181:8181
```

In another terminal, run `curl -fsS http://127.0.0.1:8181/health`. A healthy agent returns HTTP 200.
Use `curl -fsS http://127.0.0.1:8181/v1/policies` to inspect the policies it loaded.
To remove the release, run `helm uninstall opal -n opal`.

## Connect your policy repository

Save the settings you need in `values.local.yaml`. Run
`helm upgrade --install opal . -n opal -f values.local.yaml --wait` to apply them.

```yaml
server:
  policyRepoUrl: https://github.com/your-org/policies
  policyRepoMainBranch: main
  pollingInterval: 30
```

The chart omits `OPAL_POLICY_REPO_MAIN_BRANCH` when `server.policyRepoMainBranch` is unset.
OPAL Server 0.10.0 then watches **master**. Set the branch explicitly when your repository uses
`main` or another name.

| Setting | Behavior |
| --- | --- |
| `server.dataConfigSources.config.entries` | Static [data sources](https://docs.opal.ac/getting-started/running-opal/run-opal-server/data-sources). The local client disables its data updater when no sources are configured. |
| `server.dataConfigSources.external_source_url` | Fetch the source configuration from an endpoint. |
| `server.extraEnv`, `client.extraEnv` | Override non-sensitive environment variables. Supply credentials using Secrets. |
| `server.secrets`, `client.secrets` | Import environment variables from a list of existing Kubernetes Secret names. Explicit environment entries take priority. |
| `server.enabled`, `client.enabled` | Set either to `false` to deploy the other component on its own. |
| `server.securityContext`, `client.securityContext` | Set pod security options. Use `containerSecurityContext` for the container. Explicit settings take precedence over OpenShift defaults. |
| `image.server`, `image.client`, `image.pgsql` | Override the registry, repository, tag or SHA-256 digest. A custom tag or repository needs its own digest to stay pinned. |

To use an external source, set `server.dataConfigSources.external_source_url` to the
endpoint URL. Leave `config.entries` empty. OPAL accepts either an external URL or
static entries, and the chart rejects a configuration that supplies both.

See [Choose a data source](docs/data-sources.md) for Git, HTTPS and external configuration
examples and for help diagnosing connection and readiness failures.

### Select policies from a monorepo

Set `OPAL_POLICY_SUBSCRIPTION_DIRS` on the client to load only `policies/`. The server still
watches the whole repository. To exclude files from bundles for all clients, set
`OPAL_BUNDLE_IGNORE` on the server to a comma-separated string of repository-relative patterns.
A trailing `/**` excludes the directory and all its contents.

```yaml
server:
  extraEnv:
    OPAL_BUNDLE_IGNORE: "policies/tests/**,policies/drafts/**"
client:
  extraEnv:
    OPAL_POLICY_SUBSCRIPTION_DIRS: "policies"
```

### Import environment variables from ConfigMaps

List existing ConfigMaps in the release namespace for each component. Use trusted ConfigMaps
for non-sensitive settings and keep credentials in Secrets.

```yaml
server:
  configMaps: [shared-settings, server-settings]
client:
  configMaps: [shared-settings]
```

For duplicate keys, later ConfigMaps win. The chart imports Secrets next. Explicit environment
entries, including chart defaults and `extraEnv`, take priority over both. Restart the affected
pods after changing a ConfigMap's data.

If a server ConfigMap or Secret supplies `OPAL_DATA_CONFIG_SOURCES`, set
`client.extraEnv.OPAL_DATA_UPDATER_ENABLED: "True"` explicitly. Helm cannot inspect the source
configuration during an offline render.

### Schedule pods on tainted nodes

Set `nodeSelector`, `tolerations` and `affinity` independently under `server` and `client`.
This example places server pods on nodes labeled `pool=policy` and allows them to tolerate
the `dc=toto:NoSchedule` taint. Client pods use nodes labeled `pool=apps`. These settings leave
PostgreSQL unchanged.

```yaml
server:
  nodeSelector: {pool: policy}
  tolerations:
    - {key: dc, operator: Equal, value: toto, effect: NoSchedule}
client:
  nodeSelector: {pool: apps}
```

### Connect a client to another server

```yaml
server:
  enabled: false
client:
  serverUrl: https://opal.example.org
  secrets:
    - opal-client-auth
  serviceAccount:
    create: true
    name: opal-reader
    automount: false
  containerSecurityContext:
    allowPrivilegeEscalation: false
    capabilities:
      drop: ["ALL"]
```

Create `opal-client-auth` in the same namespace first. Use a trusted server certificate.
Both components support `serviceAccount.create`, `name`, `annotations` and `automount`.
To reuse an account, set `name` and leave `create` false. No RBAC permissions are granted.
Enable token mounting only if the workload needs to call the Kubernetes API.

### Authorize requests to OPA

Use `client.opaStartupData` to mount non-sensitive files for the embedded OPA process.
The [Rego authorization guide](docs/authorization.md) shows how to restrict access,
keep the bearer token in a Secret and check that anonymous callers cannot read policies.

### Route traffic through an Ingress

The chart binds the embedded OPA listener to all pod interfaces so the internal Service and
Helm test can reach it. OPAL authentication protects the OPAL APIs. Restrict direct access
to the OPA port to trusted clients using your cluster's network policies.

Client ingress is off by default. It needs Kubernetes 1.19 or later, an ingress controller and,
for TLS, a certificate Secret. This example routes to the client on port `7000`.

```yaml
client:
  ingress:
    enabled: true
    className: internal
    hosts:
      - host: opal.internal.example.org
        paths:
          - path: /
            pathType: Prefix
            port: 7000
    tls:
      - hosts: [opal.internal.example.org]
        secretName: opal-tls
```

The backend port must match `client.port` or `client.opaPort`. Routing to `8181` exposes the OPA
API, including policy and data operations. Restrict network access and enforce authentication
before exposing either API. TLS at the controller only protects traffic up to that controller.

#### Query OPA over HTTPS

Before enabling the route, configure your private ingress controller to require HTTPS, authenticate
callers and authorize only `POST` requests to the decision path. An exact path still permits other
HTTP methods, including writes. OPAL authentication does not protect OPA.

Replace the `paths` list in the example above with your decision path and `client.opaPort` (default
`8181`). For the [example policy](test/e2e/rbac.rego), use

```yaml
paths:
  - path: /v1/data/app/rbac/allow
    pathType: Exact
    port: 8181
```

To have [cert-manager](https://cert-manager.io/docs/usage/ingress/) manage `opal-tls`, set
`client.ingress.annotations` to `{cert-manager.io/cluster-issuer: internal-ca}`, replacing
`internal-ca` with your ClusterIssuer name. Keep the TLS and rule hosts identical. The controller
forwards HTTP to OPA. The chart does not configure native TLS on the embedded OPA listener.

### Include other Kubernetes objects

Use `extraObjects` for manifests owned by the same release. A map is used as written.
A YAML string is evaluated as a Helm template with the full chart context.
Only accept templates from trusted maintainers. They can access cluster resources through `lookup`.

```yaml
extraObjects:
  - apiVersion: v1
    kind: ConfigMap
    metadata:
      name: policy-settings
    data:
      region: west
  - |
    apiVersion: v1
    kind: ConfigMap
    metadata:
      name: {{ .Release.Name }}-metadata
    data:
      namespace: {{ .Release.Namespace | quote }}
```

## Plan an upgrade

- The default OPAL version changes from 0.7.12 to 0.10.0. Provision both authentication
  Secrets before upgrading. Move credentials out of `extraEnv`. The chart rejects private
  keys, passphrases, tokens and webhook secrets supplied there.
- If you already have Secrets, set `server.secrets` and `client.secrets` to their names.
  Set either list to `[]` only if your platform injects that component's credentials.
  **Restart the affected pods after rotating external Secrets**, or change the Secret names
  in the chart to trigger a rollout.
- Each static data source entry needs a `url`. An external configuration URL must use
  HTTP or HTTPS. The chart validates these settings before deploying the server.
- The server uses separate startup, readiness and liveness probes. Older server images without
  `/healthz/started` and `/healthz/live` are incompatible with these defaults.
- The built-in PostgreSQL 19 instance uses an ephemeral volume and runs as UID 70 by default.
  The PostgreSQL and Helm test images are pinned by digest at `cgr.dev`. Allow pulls from that
  registry or use an approved mirror for PostgreSQL. Check the UID before overriding its image.
  Remove legacy `image.pgsql` overrides to use the pinned image. A tag alone, such as
  `alpine`, would now select a nonexistent Chainguard tag. For a custom image, specify
  its registry, repository and digest together. On OpenShift, verify the container runtime
  provides a passwd entry for the assigned UID, or use an external broadcast backend.
  Helm generates a password on install and reuses the owned Secret on upgrade.
  When the generated password changes, both the server and database pods roll out.
  Offline renders generate a new password each time, which can trigger repeated restarts.
  For GitOps, set `postgresql.existingSecret` to a Secret with a URL-safe `password` key.
  After rotating it in place, restart the database and then the server.
  Migrate overrides of `POSTGRES_PASSWORD` or `OPAL_PGSQL_PASSWORD` to that Secret first.
- For a shared external backend set `server.broadcastPgsql: false` and provide
  `OPAL_BROADCAST_URI` through `server.secrets`. Setting `server.broadcastUri` also disables
  the built-in database. Values and rendered Secrets are stored in Helm release history.
- Service account tokens are no longer mounted by default. Review any workload that uses the
  Kubernetes API and set `serviceAccount.automount: true` only for that component.

See [Contributing](CONTRIBUTING.md) for local checks and artifact verification.
Report security issues [privately](SECURITY.md). Licensed under [Apache 2.0](LICENSE).
