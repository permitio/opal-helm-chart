# Upgrade the OPAL chart from 0.0.30 to 0.1.0

Chart 0.1.0 moves OPAL Server and Client from 0.7.12 to 0.10.0. **Schedule downtime.**
Clients can lose their policy connection as authentication changes. Replacing the built-in
PostgreSQL pod discards its broadcast data. Pause traffic and updates during the rollout.

These commands assume a Helm release named `opal` in namespace `opal` with both components.
Keep your existing release name and namespace. For separate releases, upgrade the server first.
With GitOps, apply each stage through your controller and keep the previous revision for rollback.

## Record the working state

Confirm the cluster and note the **deployed revision number** for 0.0.30. Save the overrides
in a protected directory outside Git. They can contain credentials.

```sh
kubectl config current-context
helm history opal -n opal
umask 077
backup=$(mktemp -d)
helm get values opal -n opal -o yaml > "$backup/overrides.yaml"
```

Keep a secure copy of the original Secret versions and the policy and data sources. Back up
any persistent backend separately. Record an expected allow and deny decision for comparison.
Check your policies against [OPA 1.x] and review [OPAL's upgrade notes] for custom tokens,
private data sources, scopes and writable volumes.

## Prepare the new values and Secrets

Start with an empty `values.local.yaml` and copy over the overrides you still need, including
your policy repository, branch, data sources, scheduling and replica counts. Without the
repository override, the chart uses an example policy. Do not use `--reuse-values`.

- **Authentication.** Prepare the [server and client Secrets] in the existing namespace.
  `opal-server-auth` needs the signing key pair and a webhook secret of at least 16 characters
  even when polling Git. Update the Git webhook sender to match. `opal-client-auth` needs
  the same public key and a signed `client` token with an expiry. For custom Secret names,
  set `server.secrets` and `client.secrets`. Lists replace defaults, so include every Secret
  each workload needs. Move credentials out of Helm values. The chart rejects private keys,
  tokens and passphrases in `extraEnv`.
- **Images.** Remove old `image.server`, `image.client` and `image.pgsql` overrides unless
  you maintain compatible mirrors. Older servers lack the new `/healthz/started` and
  `/healthz/live` probes. Allow pulls from `cgr.dev` for PostgreSQL and the Helm test pod.
  For a PostgreSQL mirror, set the registry, repository and digest together.
- **Policies and data.** Each static entry needs a `url`. Use either static entries or an
  HTTP(S) `external_source_url`. See [data sources](data-sources.md). If another workload
  reads the old `opa-startup-data` ConfigMap, update its reference to `opal-client-startup`
  for this release. The mount path in the client stays the same.
- **Access.** Service account tokens are no longer mounted by default. Set
  `serviceAccount.automount: true` only under components that need Kubernetes API access.
  Restrict access to the embedded [OPA API](authorization.md) separately. If you override
  `OPAL_INLINE_OPA_CONFIG`, include `"addr": "0.0.0.0:8181"` for the default Service port.

## Choose a broadcast backend

- **Built-in PostgreSQL.** The old `postgres:alpine` container is replaced with PostgreSQL 19
  on an empty volume. No database files are migrated. The new default UID is 70. On OpenShift
  verify that the runtime supplies a passwd entry for the assigned UID. Helm generates a
  password in a release-owned Secret and reuses it on subsequent Helm upgrades.
- **Offline rendering or custom password.** Set `postgresql.existingSecret` to the name of a
  separate Secret with a URL-safe `password` entry. Remove any `POSTGRES_PASSWORD` and
  `OPAL_PGSQL_PASSWORD` overrides from `extraEnv`. Offline renderers cannot look up the
  installed Secret and can generate a new password on every sync. After rotating an external
  database Secret in place, restart PostgreSQL first, then the server.
- **External backend.** Set `server.broadcastPgsql: false` and put `OPAL_BROADCAST_URI` in
  a Secret listed under `server.secrets`. Remove `server.broadcastUri` and any inline URI
  from `extraEnv` to keep credentials out of Helm history.

## Upgrade and check the release

Download the published chart from the [chart repository] and compare its SHA-256 digest
with the [release checksums]. Stop if the digest differs.

```sh
helm pull opal --repo https://permitio.github.io/opal-helm-chart --version 0.1.0
sha256sum opal-0.1.0.tgz
```

Set `version=0.1.0` and run the two [attestation checks] on the downloaded archive.
Render the same archive with your new values. The command discards the manifests because
they can contain Secrets.

```sh
helm template opal ./opal-0.1.0.tgz -n opal --is-upgrade -f values.local.yaml > /dev/null
```

If both Secrets are ready, run the upgrade once. **If you need the new server to issue a
client token**, include `OPAL_AUTH_MASTER_TOKEN` in the server Secret only. First run the
upgrade with `--set client.replicas=0` appended. This stops the client pods while keeping
their Deployment and Service. Use the server's authenticated `POST /token` endpoint to issue
a `client` token. Save it as `OPAL_CLIENT_TOKEN` in the client Secret, then run the command
again as written to restore the desired replicas.

```sh
helm upgrade opal ./opal-0.1.0.tgz -n opal --reset-values \
  -f values.local.yaml --wait --timeout 10m
```

After restoring the desired replicas, check the rollout and OPA health.

```sh
kubectl -n opal rollout status deployment -l app.kubernetes.io/instance=opal --timeout=10m
helm test opal -n opal --logs
```

For release `opal`, expect `opal-server`, `opal-client` and, if enabled, `opal-pgsql`.
Repeat both application decisions and verify a controlled policy update reaches the client
before resuming traffic. If you rotate an external auth Secret in place, restart the
corresponding pods to pick up the new values.

## Roll back if verification fails

Keep traffic paused. Check that the old images and credentials are available and that the
old authentication settings are safe to restore. Restore external configuration, including
webhook settings and Secret versions. Use the original 0.0.30 revision number because the
previous revision may be the stage with zero client replicas.

```sh
helm rollback opal "${REVISION:?Set REVISION to the recorded 0.0.30 revision}" -n opal \
  --wait --timeout 10m
```

Helm restores the old manifests and probes. It cannot recover discarded PostgreSQL data,
changes to external systems or the exact image behind a mutable tag. Verify policy and
data synchronization and repeat the allow and deny checks before accepting requests.

[OPA 1.x]: https://docs.opal.ac/tutorials/opa-version-migration/
[OPAL's upgrade notes]: https://docs.opal.ac/release-updates/#before-you-upgrade
[server and client Secrets]: ../README.md#prepare-authentication-secrets
[chart repository]: ../README.md#install-a-published-version
[release checksums]: https://github.com/permitio/opal-helm-chart/releases/download/0.1.0/SHA256SUMS
[attestation checks]: ../CONTRIBUTING.md#security-and-publishing
