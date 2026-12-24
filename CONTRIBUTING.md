# Contributing

Start from `master` and use a feature branch. Include a rendered example and a regression
test for changes to the chart. Explain any change to defaults or an existing installation.

## Check a change

Use the tools in [.tool-versions](.tool-versions), plus Git, Bash, jq and kubectl.
Use the pnpm version in [package.json](package.json) for the notification tests.
The workflow tests use Mike Farah's yq. Node runs the notification tests without a webhook.
The package manager installs only the pinned development tools for formatting and type checks.

```sh
prek install
prek run --all-files
test/linter/test.sh
test/render/test.sh
.github/scripts/ci-scan-test.sh
.github/scripts/scan-history-test.sh
.github/scripts/upload-history-test.sh
.github/scripts/check-slack.sh
.github/scripts/release-test.sh
```

Run `UPDATE_SNAPSHOTS=1 test/linter/test.sh` after an intentional render change.
Inspect the diff for each affected installation before committing it. Check both Helm versions
listed in [.github/scripts/ci-tools.lock](.github/scripts/ci-tools.lock).
Run `node .github/scripts/slack-previews.ts` to render local examples. Keep previews out of Git.

## Slack messages

The `notify` jobs post with the action
[permitio/actions/slack-notify](https://github.com/permitio/actions/tree/main/slack-notify):
`master.yaml` when CI does not pass on `master`, `release.yaml` for each release and `security.yml`
for each weekly scan. To change a message, change the `config` of its step. The README of the action
lists the options.

To try a message without posting it, copy the step with `dry-run: true` into a workflow that runs on
your pull request, and remove it before the merge. The step fails when Slack would not take the
message, and its output `payload` is the message as JSON. Do not print the payload of a security
message: it holds every finding, and the logs are public.

The last step of each of these jobs uses `curl` when the action did not start. Slack reads its text
as it is, so never add a tag, a branch or other outside text to it.

## Exercise a policy update

In a disposable k3d cluster with Docker and OpenSSL installed, use the following commands. The cluster
name `opal` must be unused. Confirm that kubectl targets `k3d-opal` before deploying.

```sh
k3d cluster create --config test/e2e/k3d.yaml --timeout 3m
kubectl config current-context
test/e2e/deploy.sh
test/e2e/test.sh
k3d cluster delete opal
```

To test an upgrade, use a fresh disposable cluster and replace the deploy command above with
`test/e2e/deploy.sh upgrade`. The test needs an unused `opal` namespace. It verifies the
published 0.0.30 archive checksum, installs that version, checks policy data and upgrades the
same release in place. It also checks that the Deployments and Services retain their identities
and that the generated database password survives the client rollout. Run `test/e2e/test.sh`
after either scenario. For an existing deployment, follow the
[migration guide](docs/migration-0.1.0.md).

The test creates temporary authentication Secrets in the cluster, checks rejection of missing and
invalid credentials and verifies a signed client request. It seeds an in-cluster Git repository and
checks an OPA decision before and after a change. Keep `e2e` disabled in normal installations.

## Security and publishing

Pin external Actions by full commit and tools by checksum. Run
`.github/scripts/ci-scan.sh` for a full scan of the default images. The weekly workflow
reports image vulnerabilities and secret scan results. Gitleaks checks all fetched refs
and the contents of chart archives in the history of `gh-pages`. The code scanning report
uses Git commit or archive blob IDs instead of filenames and excludes source snippets.
Keep scanner output containing credentials private. Follow [the security policy](SECURITY.md) for a real finding.

Pull requests, pushes and release archives block every fixable HIGH or CRITICAL finding
except the two reviewed pip SBOM records in
[PER-22014](https://linear.app/permit/issue/PER-22014). In these OPAL images, pip vendors
[only pkg_resources](https://github.com/pypa/pip/issues/14318#issuecomment-5716313854)
from setuptools 70.3.0. The installed distribution is 84.2.1. The vendored subset lacks
the package index code affected by
[CVE-2025-47273](https://github.com/advisories/GHSA-5rjg-fvgr-3xxf).
The [matcher](.github/scripts/image-findings.jq) requires the exact client or server digest
and package evidence. The [gate](.github/scripts/ci-scan.sh) enforces the UTC cutoff.
Weekly reports retain the original findings. Remove the exception when it stops matching.
Do not carry it forward to new images. The `accept` list and the pip SBOM check in
[security.yml](.github/workflows/security.yml) hold the same review for Slack. Remove them with it.

The release workflow accepts numeric `X.Y.Z` tags on commits reachable from `master`.
Publishing requires environment approval. A normal pull request never publishes a chart.
The workflow checks the archive and repository index, publishes to GitHub Pages and verifies
a fresh download. To verify a release produced by this workflow, set `version` to its tag and run

```sh
helm pull permitio/opal --version "$version"
gh attestation verify "opal-$version.tgz" --repo permitio/opal-helm-chart
gh attestation verify "opal-$version.tgz" --repo permitio/opal-helm-chart \
  --predicate-type https://cyclonedx.org/bom
```
