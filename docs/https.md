# Connect clients to OPAL Server over HTTPS

By default, the chart connects OPAL Client to OPAL Server over plain HTTP inside the cluster.
The client token, the policies and the data source configuration are then not encrypted on
their way between the pods. Use HTTPS if other workloads could read that traffic, or if the
client runs outside the server's cluster.

The chart does not configure TLS in OPAL Server itself. Terminate TLS in front of the server
and give the client the `https://` URL. A service mesh that encrypts traffic between pods
is an alternative that needs none of the settings below.

## Put an Ingress in front of the server

You need an ingress controller that forwards WebSocket connections, and a certificate for the
server's host name in a TLS Secret in the release namespace. Merge the following into
`values.local.yaml`. It assumes the release name `opal` and the default `server.port`.

```yaml
client:
  serverUrl: https://opal-server.internal.example.org
extraObjects:
  - apiVersion: networking.k8s.io/v1
    kind: Ingress
    metadata:
      name: opal-server
    spec:
      ingressClassName: internal
      tls:
        - hosts: [opal-server.internal.example.org]
          secretName: opal-server-tls
      rules:
        - host: opal-server.internal.example.org
          http:
            paths:
              - path: /
                pathType: Prefix
                backend:
                  service:
                    name: opal-server
                    port:
                      number: 7002
```

- **WebSocket:** The client keeps a connection to `/ws` open and derives its `wss://` URL from
  `client.serverUrl`. Allow long-lived connections in the controller.
- **Access:** This route reaches every OPAL Server API, including the one that issues tokens.
  Keep [authentication](../README.md#prepare-authentication-secrets) on and the controller
  reachable only from the networks your clients use.
- **Behind the controller:** The controller forwards plain HTTP to the server pod, so that
  part of the way stays unencrypted. Use a service mesh if you need to encrypt it too.

If you have not configured a [data source](data-sources.md), also turn off the client's data
updater. The chart does this by itself only while `client.serverUrl` is empty.

```yaml
client:
  extraEnv:
    OPAL_DATA_UPDATER_ENABLED: "False"
```

## Trust a private certificate authority

Skip this step if a public certificate authority (CA) issued the certificate. Otherwise, give
the client your CA certificate. It is not a secret, so `client.opaStartupData` can mount it.

```yaml
client:
  extraEnv:
    OPAL_CLIENT_SELF_SIGNED_CERTIFICATES_ALLOWED: "True"
    OPAL_CLIENT_SSL_CONTEXT_TRUSTED_CA_FILE: /opt/opa/startup-data/ca.crt
  opaStartupData:
    ca.crt: |
      -----BEGIN CERTIFICATE-----
      <your CA certificate>
      -----END CERTIFICATE-----
```

OPAL Client 0.10.0 refuses a CA certificate without the `keyUsage` extension. If you create the
CA with `openssl req -x509`, add `-addext keyUsage=critical,keyCertSign,cRLSign`.

The client still verifies certificates. It then trusts **only** the CAs in this file, for the
server and for every data source it loads over HTTPS. If a data source uses another CA, add
that CA's certificate to the file too. OPA does not load the file, because
`OPAL_INLINE_OPA_CONFIG` does not list it.

## Check the connection

```sh
helm upgrade opal permitio/opal --version 0.1.0 -n opal -f values.local.yaml --wait
kubectl -n opal logs -l opal.ac/role=client --prefix --tail=100
```

With `--wait`, the upgrade succeeds only once the new client pod has loaded the policies from
the server. If it times out, look for the new pod in the log. The previous client pod keeps
running, so `helm test` can still pass.

If the log says `certificate verify failed`, the rest of the message gives the reason: the
client does not trust the issuer, the certificate is not valid for the host name in
`client.serverUrl`, or a certificate lacks a required extension.
