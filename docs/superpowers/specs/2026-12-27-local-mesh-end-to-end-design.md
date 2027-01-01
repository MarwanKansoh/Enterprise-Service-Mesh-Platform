# Service mesh working end to end, locally

Status: approved by Marwan, 2026-12-27
Date: 2026-12-27

Items marked **[call]** were decided by Claude and not stated by Marwan. They are open to correction.

## Intent

Marwan wants this platform "actually working end to end", locally only. They will not test on AWS; somebody else can if needed.

Today the repo describes a production platform, but its main paths fail:

- The operator does not compile. `go.sum` and the generated deepcopy code are missing, there are unused imports, and two manager options no longer exist in the pinned controller-runtime.
- Even when compiled, the operator only creates a service account. Its second pass over the same resource would fail because that account already exists, and its status update would retrigger itself continuously.
- `make operator-deploy` points at a `deploy/` folder that does not exist.
- `make deploy-canary` and `make rollback` execute a YAML file as if it were a script.
- `policies/default-deny.yaml` uses a DENY rule that matches everything. In Istio, DENY is evaluated before ALLOW, so nothing can ever be let through.
- `policies/service-policies.yaml` lists callers and paths as separate rules. Istio treats separate rules as alternatives, so any caller can reach the allowed paths.
- The canary check queries `istio_request_total`. Istio's metric is `istio_requests_total`.

## Goals

1. `make local-up` creates a cluster on a Mac and deploys the whole platform plus sample services.
2. `make local-test` proves the behaviour listed under "What the test proves" and exits non-zero if any of it fails.
3. `make local-down` removes everything `local-up` created.
4. The policies, operator and `meshctl` exercised locally are the repo's real ones, not copies.
5. The README claims only what the local test proves.

`local-up` and `local-test` can each be run repeatedly without a reset in between.

## Non-goals

- Running anything on AWS, or repairing the AWS files.
- Multiple clusters or regions.
- Proving the 10,000-service scale claim. The README drops it.
- OPA, ArgoCD and the `MeshPolicy` resource (see "Left out").
- CI. `local-test` is written so that a CI job could call it later.

## Anti-goals

- A demo that passes while the real files stay broken.
- A "blocked" check that passes because the network was down. Every blocked check is paired with an allowed call to the same target.
- Touching any other cluster or the user's own `~/.kube/config`.

## Constraints

- Apple Silicon Mac. Docker has about 8 GB of memory, so the total memory requested by the local setup stays under 4 GB. **[call]**
- Already installed: Docker, Go 1.27, kubectl, jq, openssl.
- Pinned versions **[call]**, all current releases as of the date above:

| Tool | Version | Why |
|---|---|---|
| kind | 0.33.0 | local Kubernetes in Docker |
| Kubernetes node image | 1.36.4, pinned by digest | supported by Istio 1.32 |
| Istio and istioctl | 1.32.2 | 1.20 is long out of support |
| Jaeger | 2.23.0 | |
| controller-runtime | 0.25.3 | with k8s.io libraries 0.37.0 |
| istio.io/client-go | 1.32.2 | |
| controller-gen | 0.23.0 | generates the CRD and deepcopy code |

- `kind` and the Istio release archive are downloaded from their official GitHub releases into a git-ignored `.local/` folder and checked against the published checksums. Nothing is installed system-wide. **[call]** Approving this design approves those two downloads, plus the container images and Go modules that the build pulls.

## Approaches

1. **Repair in place (chosen by Marwan).** Fix the existing files and add a local profile beside the production one. More fixing, but what is tested is the platform itself.
2. **Separate local demo.** A self-contained `local/` folder. Quickest, but the original stays broken and two copies drift apart.
3. **Rebuild on Helm and ArgoCD.** Closest to the old README, but the most work and memory, and much of it does not help prove the mesh works.

## Design

### Cluster

One single-node kind cluster named `mesh-local`, defined in `infra/local/kind.yaml`. Its kubeconfig is written to `.local/kubeconfig`. `local-down` deletes only the cluster of that name.

**Which cluster commands act on. [call]** `meshctl`, `canary.sh`, `install.sh` and every make target that talks to Kubernetes use `.local/kubeconfig`, and never the current kubectl context. To aim them at another cluster, set `MESH_KUBECONFIG` to its kubeconfig path. If neither exists, they stop with a message. Each prints the cluster it is about to act on. They use the pinned `istioctl` in `.local/` first, then one on the PATH.

The ingress gateway is reachable on `127.0.0.1`, ports 8080 (HTTP) and 8443 (HTTPS), both overridable. HTTPS on 8443 is the useful one: port 8080 only answers with a redirect to HTTPS, and that redirect does not lead to 8443. `local-up` generates a self-signed certificate for `*.mesh.internal`.

### Istio

`infra/istio/install.sh` keeps using `istioctl install`. The current `values-prod.yaml` is written as Helm values, which that command does not accept as a file, so the settings move to Istio's own install format in three files:

- `values-common.yaml`: settings shared by both, including the tracing provider.
- `values-prod.yaml`: today's production sizes and replica counts.
- `values-local.yaml`: one replica of everything, small memory requests, no egress gateway, all requests traced.

Production keeps its current 1% trace sampling. The production profile is never run here. `local-test` only checks that it renders without errors. Settings that Istio 1.32 no longer recognises are removed.

`install.sh` no longer marks `istio-system` for sidecar injection, and no longer fetches add-ons from the internet; they come from the pinned Istio archive.

### Security policies

`policies/default-deny.yaml` sets the baseline for the whole mesh:

- Every sidecar accepts only mutual TLS.
- Nothing is allowed unless a policy allows it. This is an empty ALLOW policy, replacing the DENY rule.
- The ingress gateway accepts outside traffic.
- In the `production` namespace, network policy denies by default and then permits: traffic within the namespace, traffic from the ingress gateway, DNS, the Istio control plane, trace export, and Prometheus scraping. The current file covers only the `default` namespace and blocks DNS.

`policies/service-policies.yaml` becomes `ServiceMesh` resources for the sample `frontend` and `backend`, so the operator is the only source of per-service rules. The `database` and `staging` policies are removed because nothing in the repo matches them. **[call]**

### Operator

The operator manages one resource, `ServiceMesh`, using the fields it already has except `mtlsMode`. That field is removed because mutual TLS is always strict: a looser mode would still refuse callers without an identity, so it would only mislead. **[call]** For each one it maintains:

| Object | Behaviour |
|---|---|
| ServiceAccount | Created if missing. An existing one is left alone. |
| PeerAuthentication | Strict mutual TLS for the selected pods. |
| AuthorizationPolicy | One rule in which caller, method and path must all match. |

Rules:

- No allowed callers means nobody can call the service.
- No methods or paths listed means any method or path, for allowed callers only.
- An empty selector is rejected, because it would apply to the whole namespace.
- Changing or deleting a generated PeerAuthentication or AuthorizationPolicy by hand is corrected automatically.
- Deleting the `ServiceMesh` deletes its PeerAuthentication and AuthorizationPolicy, so nobody can call the service. The ServiceAccount stays, because running pods may depend on it. **[call]**
- Callers must be in the service's own namespace, or be the ingress gateway. Any other caller is reported as an error, because the network policy would drop its traffic while the resource claimed to be Ready. Calls between namespaces are a possible later addition. **[call]**
- An existing PeerAuthentication or AuthorizationPolicy with a clashing name that the operator did not create is not overwritten. The resource reports an error instead.
- Status shows Ready or Error with a reason, and is written only when it changes.

It runs in a `mesh-system` namespace from an image built locally and loaded into kind. The missing `deploy/` folder is added with the generated CRD, the narrowest permissions that work, and the Deployment. Go unit tests cover the rules above using a fake client.

### Sample services

One small Go program in `services/sample/`, standard library only, configured by environment variables: its name and version, an optional upstream to call, and a failure rate. It forwards trace headers so that traces join up. **[call]** A purpose-built program avoids an outside image and can fail on demand, which the canary test needs.

Deployed in `production`: `frontend`, which calls `backend`; `backend` v1, v2 and a deliberately failing v3; and `intruder`, a mesh member that nobody has authorised. The tests add short-lived pods where needed.

### Traffic management and canary

`infra/istio/traffic-management.yaml` is repaired to route `frontend.mesh.internal` to `frontend`, and to define v1, v2 and v3 of `backend` with 100% of traffic on v1. The settings Istio rejects, the artificial 5-second delay, and the placeholder `external-api.example.com` entries are removed.

`scripts/canary.sh` replaces the scripts embedded in `deploy-pipeline.yaml`:

- `start <service> <namespace> <version> [weight]`: sends that share of traffic (default 10%) to the new version, watches for 60 seconds (configurable), then measures the new version's own error rate. Above 5% server errors, or too few requests to judge, it rolls back and exits non-zero. Otherwise the canary stays at that weight.
- `promote <service> <namespace>`: makes the new version stable at 100%.
- `rollback <service> <namespace>`: returns all traffic to the stable version.

`make deploy-canary` and `make rollback` call it, and `make promote-canary` is added.

### Observability

- **Jaeger** keeps traces in memory; they are lost on restart. Istio exports traces to it over OpenTelemetry.
- **Prometheus** is required, because the canary check reads it. It comes from the Istio archive.
- **Grafana and Kiali** stay available through `make monitoring-deploy`, are not part of `local-up`, and are described as untested. **[call]**
- `services/tracing/telemetry-config.yaml` keeps only the Telemetry resource. Its other two config maps are used by nothing, and one scrapes components Istio removed years ago. The Telemetry resource itself also loses its metric label overrides, which use invalid syntax and would corrupt the `response_code` label the canary depends on, and its reference to an `otel` log provider that is defined nowhere.

### meshctl

| Command | Change |
|---|---|
| `register` | Creates a `ServiceMesh` and waits for Ready. New options `--allow-from <account>` (repeatable), `--allow-gateway`, `--methods` and `--paths`. Warns when no caller is allowed. |
| `validate`, `status` | The removed `istioctl authn tls-check` is replaced by current equivalents. |
| `security audit` | Exits non-zero if the namespace lacks sidecar injection, strict mutual TLS, a default-deny network policy, or a `ServiceMesh` for any running workload. |
| `trace` | Uses the right Jaeger address and always closes its port-forward. |
| `policy sync` | Applies the files directly in `policies/`, not its subfolders. |

Options that did nothing (`register --version`, `policy sync --environment`, `--verbose`) are removed, and unknown options are an error instead of being ignored. **[call]**

The sample `intruder` is unregistered on purpose, so `security audit` on `production` is expected to fail and name it.

### Left out

- **OPA:** `policies/opa-policies.yaml` moves to `policies/untested/`. Its rules let any service in the cluster through, and Istio is never told to use it.
- **ArgoCD:** the two Application definitions stay in `scripts/deploy-pipeline.yaml`, marked untested.
- **MeshPolicy:** the type and its controller are deleted, because the controller does nothing.
- **AWS:** files in `infra/eks/` stay unchanged apart from an "untested" header, plus a new `infra/eks/README.md` listing the known gaps: the missing Terraform module, an outdated Kubernetes version, incomplete cross-region networking, and node taints that nothing tolerates. The `eks-*` and `terraform-*` make targets stay and say "untested" in the help text.
- `make deploy-all` and `make destroy-all` are removed, because both depend on AWS. **[call]**

### README

`docs/README.md` is rewritten around `local-up`, `local-test` and `local-down`: what the platform does, how to register a service, and what is untested. It says MIT licensed, but the repo has no licence file. That line is left alone for Marwan to decide.

## What the test proves

1. An HTTPS request through the gateway reaches `frontend`, which gets an answer from `backend`. Plain HTTP gets a redirect.
2. `intruder` calling `backend` gets 403.
3. `frontend` calling `backend` with a method or path that is not allowed gets 403. This catches the separate-rules bug.
4. A pod in `production` without a sidecar cannot reach `backend`. This proves mutual TLS, since network policy permits that traffic.
5. A pod in another namespace cannot connect to `backend`. This proves the network policy.
6. A new unregistered service rejects `frontend`. After `meshctl register --allow-from`, the same call succeeds. Registering a caller from another namespace reports an error. After the `ServiceMesh` is deleted, the call is rejected again and the service account is still there.
7. A generated AuthorizationPolicy deleted by hand comes back.
8. A canary to v2 under load receives some traffic, is kept, and can be promoted.
9. A canary to v3 is rolled back automatically and the command exits non-zero.
10. A manual rollback returns all traffic to the stable version.
11. One Jaeger trace contains the gateway, `frontend` and `backend`.
12. `meshctl` `validate`, `status` and `trace` succeed, and `security audit` fails naming only `intruder`.
13. The production Istio profile renders.

The test puts routing back to v1 and removes its temporary pods and services at the start and at the end, and prints one pass or fail line per check. It waits for conditions with a time limit instead of using fixed sleeps, apart from the canary's observation window.

## Left to the builder

- Exact resource sizes within the memory limit, and image base.
- Test script structure and language, provided it needs nothing beyond the tools listed.
- How test traffic is generated, and what counts as "too few requests".
- Internal layout of the Go code.
