# Choose a data source

Start with the [authenticated installation](../README.md#prepare-authentication-secrets).
These examples use OPAL 0.10 and write to `data.users` in OPA. Pick one for that path.
Replace the example URLs with your own.

## Keep data alongside policies in Git

Commit `users/data.json` to the watched branch. OPAL includes files named exactly `data.json`
in the policy bundle. The directory determines the path in OPA, so `users/data.json` becomes
`/v1/data/users`. Leave `server.dataConfigSources` at its default for this setup.

```yaml
server:
  policyRepoUrl: https://github.com/your-org/policies
  policyRepoMainBranch: main
```

## Fetch a JSON document over HTTPS

For a separate file such as `users.json`, give OPAL Client a URL that serves the document
with `Content-Type: application/json`. The default fetcher rejects HTML and `text/plain`,
even when a raw file URL ends in `.json`. The client subscribes to `policy_data` by default.

```yaml
server:
  dataConfigSources:
    config:
      entries:
        - url: https://data.example.org/users.json
          topics: [policy_data]
          dst_path: /users
          periodic_update_interval: 60
```

The client fetches the document on initial load and reconnect. The optional interval
refreshes it every 60 seconds. Git polling applies only to the policy repository.

## Fetch the list of sources from a service

Use `external_source_url` only for a trusted service that returns the **source configuration**.
Leave `config.entries` empty or set `config: null`. The chart includes only `external_source_url`
in `OPAL_DATA_CONFIG_SOURCES` and rejects nonempty entries alongside an external URL.

```yaml
server:
  dataConfigSources:
    external_source_url: https://config.example.org/sources
  extraEnv:
    OPAL_DATA_CONFIG_EXTERNAL_SOURCE_FETCH: "True"
```

Here OPAL Server sends the client token as a bearer token in the `Authorization` header.
Without that setting, OPAL redirects the client with the token in the URL, which can expose
it in access logs. Keep credentials out of values and URLs.

The service must respond directly with HTTP 200 and a JSON object like this.
OPAL Client then fetches the document at the listed URL.

```json
{"entries":[{"url":"https://data.example.org/users.json","dst_path":"/users"}]}
```

## Troubleshoot a missing document

- If the client reports a closed `/ws` connection and `/healthcheck` returns 503, check both
  components' logs and the server Service endpoints first. For a shared release, leave
  `client.serverUrl` empty so Helm selects the server Service, unless you
  [connect over HTTPS](https.md). Verify the client token is valid and both components use
  the same public key.
- If `GET /data/config` returns 502 with server fetching enabled, check that the server can
  reach the configuration service and that it accepts the bearer header and returns `entries`.
- If configuration succeeds, check that the client can reach the document URL and receives JSON.
  With the [OPA port forwarded](../README.md#verify-the-installation),
  verify the `result` field at `http://127.0.0.1:8181/v1/data/users` locally.
