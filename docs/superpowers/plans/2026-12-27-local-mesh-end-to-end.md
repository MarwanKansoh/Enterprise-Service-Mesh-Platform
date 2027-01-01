# Local Mesh End to End Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** `make local-up` runs the repo's real service mesh platform on a Mac, and `make local-test` proves it works.

**Architecture:** Existing files are repaired in place, with a local Istio profile beside the production one. A Go operator turns each `ServiceMesh` resource into Istio security objects. Shell scripts share one library that decides which cluster they act on, and end-to-end checks are shell files run by one runner.

**Tech Stack:** kind, Istio, Go with controller-runtime, Jaeger, Prometheus, Bash.

**Spec:** `docs/superpowers/specs/2026-12-27-local-mesh-end-to-end-design.md`

## Global Constraints

- Versions: kind 0.33.0; node image `kindest/node:v1.36.4@sha256:099e049362a1526b2db71494e1947aae99bd16290d7c895f2b7ea312e3cbfaed`; Istio and istioctl 1.32.2; Jaeger `jaegertracing/jaeger:2.23.0`; controller-runtime v0.25.3; k8s.io libraries v0.37.0; istio.io/client-go v1.32.2; controller-gen v0.23.0; Go 1.27.
- Total memory requested by the local setup stays under 4 GB.
- Shell scripts run on macOS's Bash 3.2 (no associative arrays, `mapfile` or `${x,,}`) and need only Docker, Go, kubectl, jq, openssl and stock macOS tools. No `envsubst`, no `timeout`.
- Downloads go only into git-ignored `.local/`, checksum-verified. Nothing is installed system-wide.
- Cluster commands use `.local/kubeconfig`, or `MESH_KUBECONFIG` if set. Never the current kubectl context or `~/.kube/config`.
- `local-up`, `local-test` and `local-down` ignore `MESH_KUBECONFIG` and act only on the kind cluster `mesh-local`.
- No AWS command is run. `infra/eks/` files change only by an "untested" header.
- `istioctl analyze` accepts manifests with unknown fields (checked against this repo). Use `istioctl validate -f` as the offline check for Istio files.
- Waits poll for a condition with a time limit. The only fixed wait is the canary observation window.
- Work on branch `local-mesh`. Never push.

## Review Focus

1. Host port 8080 or 8443 already in use: `local-up` stops before creating anything, naming the port and the variable that changes it. (Task 1)
2. Docker not running: `local-up` says so in one line. (Task 1)
3. Registering a service in a namespace without sidecar injection: `meshctl register` warns that the rules will not be enforced. (Task 8)
4. A canary to a version that does not exist: `canary.sh start` refuses before moving any traffic. (Task 7)
5. Ctrl-C while a canary is being watched: traffic returns to the stable version. (Task 7)

## File Structure

| Path | Responsibility |
|---|---|
| `scripts/lib.sh` | Pinned versions, cluster selection, shared helpers |
| `scripts/with-cluster` | Runs one command against the selected cluster; used by the Makefile |
| `scripts/local.sh` | `up`, `down`, `tools`, `cluster`, `images`, `deploy` for the local cluster |
| `scripts/canary.sh`, `scripts/meshctl` | User-facing commands |
| `infra/local/kind.yaml` | Cluster definition |
| `infra/istio/values-{common,prod,local}.yaml`, `install.sh` | Istio install |
| `infra/istio/traffic-management.yaml` | Gateway, routes, versions |
| `policies/default-deny.yaml`, `service-policies.yaml` | Baseline and per-service rules |
| `services/mesh-operator/` | Operator, `Dockerfile`, `deploy/` |
| `services/sample/` | Sample program, `Dockerfile`, `deploy.yaml` |
| `services/tracing/` | Jaeger and the Telemetry resource |
| `tests/unit/*.sh` | Script tests that need no cluster |
| `tests/e2e/run.sh`, `lib.sh`, `NN-*.sh` | End-to-end checks |

---

### Task 1: Cluster selection, tools and the local cluster

**Files:**
- Create: `.gitignore`, `scripts/lib.sh`, `scripts/with-cluster`, `scripts/local.sh`, `infra/local/kind.yaml`, `tests/unit/lib_test.sh`, `tests/unit/local_test.sh`, `tests/unit/run.sh`
- Modify: `Makefile`

**Interfaces:**
- Produces, in `scripts/lib.sh` (sourced, no side effects on load):
  - Constants `KIND_VERSION`, `ISTIO_VERSION`, `NODE_IMAGE`, `LOCAL_CLUSTER=mesh-local`, `REPO_ROOT`, `LOCAL_DIR=$REPO_ROOT/.local`
  - `die <message>`: prints to stderr, exits 1
  - `use_cluster`: exports `KUBECONFIG`, puts `$LOCAL_DIR/bin` first on `PATH`, prints `Cluster: <context>` to stderr
  - `use_local_cluster`: as above, but ignores `MESH_KUBECONFIG` and dies unless the context is `kind-mesh-local`
  - `wait_for <seconds> <description> <command...>`: polls every 2 seconds, returns 1 on time-out
- Produces: `scripts/with-cluster <command...>`; `scripts/local.sh <up|down|tools|cluster>`; variables `MESH_HTTP_PORT` (8080) and `MESH_HTTPS_PORT` (8443).

- [ ] **Step 1: Create branch `local-mesh`, commit the spec and this plan**

`.gitignore` contains `.local/`, `services/mesh-operator/bin/` and `.DS_Store`.

- [ ] **Step 2: Write failing unit tests**

Plain Bash. Each test runs in a subshell with a temporary `REPO_ROOT` and stub `docker`, `kind` and `kubectl` on `PATH`. `tests/unit/run.sh` runs every `*_test.sh` in parallel and fails if any fails.

`lib_test.sh`:
- `uses_local_kubeconfig_by_default`: `KUBECONFIG` equals `$LOCAL_DIR/kubeconfig`, even when the caller had `KUBECONFIG=/other` exported
- `mesh_kubeconfig_overrides`: with `MESH_KUBECONFIG=/x` (existing file), `KUBECONFIG` is `/x`
- `no_kubeconfig_dies`: exit 1, message contains `make local-up` and `MESH_KUBECONFIG`
- `local_ignores_override`: `use_local_cluster` with `MESH_KUBECONFIG=/x` still selects `$LOCAL_DIR/kubeconfig`
- `local_rejects_other_context`: stub context `prod` gives exit 1
- `wait_for_times_out`: `wait_for 2 thing false` returns 1 in under 6 seconds

`local_test.sh`:
- `docker_down`: stub `docker info` fails; `local.sh up` exits 1, output contains `Docker is not running`, `kind` was never called
- `port_in_use`: hold a port with `nc -l`; `MESH_HTTPS_PORT=<that port> local.sh up` exits 1, output contains the port number and `MESH_HTTPS_PORT`, `kind` was never called
- `down_only_named_cluster`: the only `kind delete` call is `delete cluster --name mesh-local`
- `bad_checksum`: a downloaded file with the wrong hash is removed and the command exits 1

- [ ] **Step 3: Run `tests/unit/run.sh`.** Expected: FAIL, scripts missing.

- [ ] **Step 4: Implement `lib.sh`, `with-cluster` and `local.sh tools|cluster|down`**

- `tools` skips a download whose pinned version is already in `.local/bin`. Asset names follow `uname -s`/`uname -m`. Istio's `.sha256` file has a single space between hash and name, which `shasum -c` rejects, so compare the hash field directly.
- The whole Istio archive is kept at `.local/istio-1.32.2/`, because its `samples/addons` are used later. `istioctl` is linked into `.local/bin`.
- `cluster` creates the cluster only if `kind get clusters` lacks it, using `--kubeconfig .local/kubeconfig`. The port check is skipped when the cluster exists.
- `kind.yaml`: one control-plane node, `NODE_IMAGE`, and mappings on `127.0.0.1` from container ports 30080 and 30443 to `__HTTP_PORT__` and `__HTTPS_PORT__`, filled in with `sed`.
- `down` deletes the cluster and `.local/kubeconfig`, and keeps the downloaded tools.

- [ ] **Step 5: Add make targets `local-tools`, `local-cluster`, `local-down`, and make `test` run `tests/unit/run.sh`**

- [ ] **Step 6: Verify**

Run: `tests/unit/run.sh && make local-cluster && scripts/with-cluster kubectl get nodes`
Expected: unit tests pass; one node `Ready` at `v1.36.4`; `~/.kube/config` unchanged. Run `make local-cluster` again: exit 0, no recreation.

- [ ] **Step 7: Commit** `feat: add pinned local cluster and explicit cluster selection`

---

### Task 2: Istio install with common, production and local profiles

**Files:**
- Create: `infra/istio/values-common.yaml`, `infra/istio/values-local.yaml`, `tests/unit/istio_profile_test.sh`
- Rewrite: `infra/istio/values-prod.yaml`, `infra/istio/install.sh`
- Modify: `Makefile` (`istio-install`, `istio-uninstall`)

**Interfaces:**
- Consumes: `use_cluster`, `wait_for`, `ISTIO_VERSION`.
- Produces: `install.sh [cluster-name] [prod|local]` (defaults `mesh-cluster prod`); tracing provider named `jaeger`; gateway account `istio-ingressgateway-service-account` in `istio-system`, pods labelled `istio: ingressgateway`.

- [ ] **Step 1: Write the failing profile test**

Renders with `istioctl manifest generate -f values-common.yaml -f values-<env>.yaml` and `KUBECONFIG=/dev/null`, both profiles in parallel. Assertions:
- both exit 0 with nothing on stderr
- both contain provider `jaeger` as `opentelemetry` on `jaeger-collector.istio-system.svc.cluster.local`, port 4317
- `prod`: istiod autoscaler 3 to 10 with requests `500m`/`2Gi`; ingress autoscaler 3 to 10; an `istio-egressgateway` autoscaler 2 to 5; annotation `aws-load-balancer-type: nlb`; `sampling: 1`
- `local`: autoscalers 1 to 1; no `istio-egressgateway` Deployment; node ports 30080 and 30443; `sampling: 100`

- [ ] **Step 2: Run it.** Expected: FAIL. The current file errors with `Object 'Kind' is missing`.

- [ ] **Step 3: Write the three profiles**

All are `apiVersion: install.istio.io/v1alpha1`, `kind: IstioOperator`.
- Common: `profile: default`, `trustDomain: cluster.local`, `enableTracing: true`, `holdApplicationUntilProxyStarts: true`, the `jaeger` provider, `PILOT_SCOPE_GATEWAY_TO_NAMESPACE: "true"`.
- Prod: carries over today's sizes, autoscaling, gateway ports 15021/80/443/15443, NLB annotations, `proxyStatsMatcher` list, mesh ID and network. Drops `telemetry.v2`, `istiodRemote`, the ambient and workload-entry variables, and the Prometheus provider override.
- Local: requests of 100m/256Mi for istiod, 50m/64Mi for the gateway, 10m/64Mi per sidecar; gateway Service type NodePort.

- [ ] **Step 4: Rewrite `install.sh`**

`use_cluster`, create `istio-system` without an injection label (remove the label if present), then `istioctl install -y` with both files and `--set values.global.multiCluster.clusterName`. No downloads and no add-ons. Mutual TLS is left to `policies/`.

- [ ] **Step 5: Verify**

Run: `tests/unit/istio_profile_test.sh && make istio-install CLUSTER_NAME=mesh-local ENVIRONMENT=local`
Expected: PASS; `istiod` and `istio-ingressgateway` Available with one replica each. A second run also exits 0.

- [ ] **Step 6: Commit** `fix: rewrite Istio profiles in the format istioctl accepts`

---

### Task 3: Operator logic

**Files:**
- Modify: `services/mesh-operator/api/v1alpha1/{groupversion_info,servicemesh_types}.go`, `controllers/servicemesh_controller.go`, `main.go`, `go.mod`
- Create: `controllers/resources.go`, `controllers/resources_test.go`, `controllers/servicemesh_controller_test.go`, `go.sum`, generated `api/v1alpha1/zz_generated.deepcopy.go`, generated `deploy/crd.yaml`
- Delete: `api/v1alpha1/meshpolicy_types.go`, `controllers/meshpolicy_controller.go`
- Modify: `Makefile` (`operator-generate`, `operator-build`)

**Interfaces:**
- Produces:

```go
type ServiceMeshSpec struct {
	ServiceAccount    string            `json:"serviceAccount"`              // MinLength=1
	Selector          map[string]string `json:"selector"`                    // MinProperties=1
	AllowedPrincipals []string          `json:"allowedPrincipals,omitempty"`
	AllowedMethods    []string          `json:"allowedMethods,omitempty"`
	AllowedPaths      []string          `json:"allowedPaths,omitempty"`
}
type ServiceMeshStatus struct {
	Phase              string             `json:"phase,omitempty"` // "Ready" or "Error"
	ObservedGeneration int64              `json:"observedGeneration,omitempty"`
	Conditions         []metav1.Condition `json:"conditions,omitempty"` // type "Ready"
}

const GatewayPrincipal = "cluster.local/ns/istio-system/sa/istio-ingressgateway-service-account"

func Validate(sm *meshv1alpha1.ServiceMesh) error
func DesiredPeerAuthentication(sm *meshv1alpha1.ServiceMesh) *securityv1.PeerAuthentication   // name: <sm>-mtls
func DesiredAuthorizationPolicy(sm *meshv1alpha1.ServiceMesh) *securityv1.AuthorizationPolicy // name: <sm>-authz
```

- Condition reasons: `Reconciled`, `InvalidSpec`, `NameConflict`.
- `kubectl get servicemesh` shows a Phase column.

- [ ] **Step 1: Fix the types and generate code**

Add `// +kubebuilder:object:generate=true` and `// +groupName=mesh.enterprise.com` above the package clause in `groupversion_info.go`. Without them, generation yields broken code and a CRD with no group. `make operator-generate` runs `go run sigs.k8s.io/controller-tools/cmd/controller-gen@v0.23.0` for deepcopy and CRD.

- [ ] **Step 2: Write failing tests for `resources.go`**

- `TestAuthorizationPolicyIsOneRule`: principals, methods and paths all set gives exactly 1 rule, with 1 `From` and 1 `To` holding them
- `TestNoCallersAllowsNobody`: no principals gives action ALLOW and 0 rules, even with methods set
- `TestNoMethodsOrPathsMeansAny`: principals only gives 1 rule with an empty `To`
- `TestPeerAuthenticationIsStrict`: mode STRICT, selector copied
- `TestValidate`, table: own-namespace principal ok; `GatewayPrincipal` ok; `cluster.local/ns/other/sa/x`, `*`, `cluster.local/ns/production/sa/*` and `""` rejected with the principal in the message; empty selector rejected; empty service account rejected

- [ ] **Step 3: Write failing reconcile tests** with controller-runtime's fake client and `WithStatusSubresource`

- `TestCreatesAllObjects`: account, PeerAuthentication and AuthorizationPolicy exist; Phase `Ready`
- `TestSecondReconcileChangesNothing`: resource versions of all objects, including the `ServiceMesh`, are unchanged
- `TestExistingServiceAccountUntouched`: its labels and lack of owner survive
- `TestServiceAccountHasNoOwner`: the created account has no owner reference; both Istio objects have a controller reference
- `TestRepairsEditedPolicy`: a changed rule returns to the desired one
- `TestDoesNotOverwriteUnownedPolicy`: a foreign `<name>-authz` is unchanged; Phase `Error`, reason `NameConflict`
- `TestInvalidSpecKeepsLastRules`: a valid resource edited to a foreign caller keeps its earlier policy; Phase `Error`, reason `InvalidSpec`, no returned error
- `TestRecoversFromError`: fixing the spec returns Phase to `Ready`

- [ ] **Step 4: Run `go test ./...`.** Expected: FAIL.

- [ ] **Step 5: Implement**

The controller uses `For` with `GenerationChangedPredicate` and `Owns` both Istio types. API errors are returned for retry; invalid specs and conflicts set status and return nil. Status is written only if it differs. In `main.go`, use `metricsserver.Options`, register `istio.io/client-go/pkg/apis/security/v1`, and remove the MeshPolicy controller and unused imports.

- [ ] **Step 6: Verify**

Run: `make operator-generate operator-build && cd services/mesh-operator && go vet ./... && go test ./...`
Expected: PASS. Running `operator-generate` again leaves `git diff` unchanged.

- [ ] **Step 7: Commit** `feat: make the operator generate Istio security rules`

---

### Task 4: Operator deployment

**Files:**
- Create: `services/mesh-operator/Dockerfile`, `services/mesh-operator/.dockerignore`, `services/mesh-operator/deploy/{namespace,rbac,deployment}.yaml`
- Modify: `scripts/local.sh` (`images`), `Makefile` (`operator-deploy`, `operator-logs`)

**Interfaces:**
- Consumes: `deploy/crd.yaml` from Task 3.
- Produces: image `mesh-operator:dev`; Deployment `mesh-operator` in `mesh-system`; `scripts/local.sh images`, which builds and loads the repo's images in parallel.

- [ ] **Step 1: Write the image and manifests**

Two-stage build from `golang:1.27` to `gcr.io/distroless/static:nonroot`. One replica, `imagePullPolicy: IfNotPresent`, probes on 8081, non-root with a read-only filesystem and all capabilities dropped. Permissions are exactly:

| Resource | Verbs |
|---|---|
| servicemeshes | get, list, watch |
| servicemeshes/status | update, patch |
| serviceaccounts | get, list, watch, create |
| peerauthentications, authorizationpolicies | get, list, watch, create, update |
| servicemeshes/finalizers | update |

- [ ] **Step 2: Verify on the cluster**

Run: `scripts/local.sh images && make operator-deploy`, then apply a `ServiceMesh` named `probe` in a scratch namespace.
Expected: Phase `Ready` within 30 seconds; both Istio objects exist; operator logs contain no `forbidden` and stop growing once it is Ready. Delete the scratch namespace.

- [ ] **Step 3: Commit** `feat: add operator image and deployment`

---

### Task 5: Sample services, routes, baseline policies and the test runner

**Files:**
- Create: `services/sample/{go.mod,main.go,main_test.go,Dockerfile,deploy.yaml}`, `tests/e2e/{run.sh,lib.sh,10-access.sh,20-operator.sh}`
- Rewrite: `policies/default-deny.yaml`, `policies/service-policies.yaml`, `infra/istio/traffic-management.yaml`
- Move: `policies/opa-policies.yaml` to `policies/untested/opa-policies.yaml`
- Modify: `scripts/local.sh` (`images`, `deploy`), `Makefile` (`policies-apply`, `policies-validate`)

**Interfaces:**
- Sample program: `NAME`, `VERSION`, `UPSTREAM_URL`, `FAIL_RATE` (0 to 1), port 8080. `GET /health` returns 200. Any other path returns JSON `{"service","version","path","upstream"}`, or 500 at the given rate. If the upstream fails it returns 502 with the upstream's status. Forwards `traceparent`, `tracestate`, `x-request-id` and `x-b3-*`.
- Workloads in `production`: `frontend` (upstream `http://backend:8080/api/v1/info`); `backend-v1`, `backend-v2`, `backend-v3` (`FAIL_RATE=1`), labelled `app: backend` and `version: v1|v2|v3`; `intruder`, running `curlimages/curl:8.11.1` asleep. Each has its own service account; the three backends share `backend`.
- Routes: `Gateway mesh-gateway`; `VirtualService frontend-vs` for `frontend.mesh.internal`; `VirtualService backend-vs` with `http[0].route[0]` = v1 at weight 100 (stable) and `route[1]` = v2 at weight 0 (canary); `DestinationRule backend-dr` with subsets v1, v2 and v3.
- `tests/e2e/lib.sh`: `check "<name>" <function>` prints `PASS`/`FAIL <name>` and keeps going; `client_pod <name> <service-account> <sidecar:true|false> <namespace>`; `http_code <pod> <namespace> <curl args...>` prints the status, or `exit:<n>` when curl fails; `reset_state` restores the v1 route and removes everything labelled `e2e=true`.
- `tests/e2e/run.sh [file...]`: calls `use_local_cluster`, then `reset_state` before and after (also on interrupt), and exits 1 if any check failed.

- [ ] **Step 1: Write failing Go tests for the sample program**

- `TestAnswersWithNameAndVersion`, `TestFailRateOneReturns500`, `TestHealthIgnoresFailRate`, `TestUpstreamBodyIncluded`, `TestUpstreamFailureReturns502`, `TestForwardsTraceHeaders`

- [ ] **Step 2: Implement `services/sample` and run `go test ./...`.** Expected: PASS.

- [ ] **Step 3: Write the end-to-end checks**

`10-access.sh` (client pods created in parallel, `as-frontend` uses the `frontend` account):

| Check | Call | Expected |
|---|---|---|
| gateway reaches frontend and backend | HTTPS `frontend.mesh.internal`, verified against the generated CA | 200, `.upstream.service` is `backend` |
| plain HTTP redirects | HTTP on the HTTP port | 301 |
| frontend may call backend | `as-frontend`, `GET /api/v1/info` | 200 |
| intruder is refused | `intruder`, same call | 403 |
| method is enforced | `as-frontend`, `DELETE /api/v1/info` | 403 |
| path is enforced | `as-frontend`, `GET /admin` | 403 |
| no sidecar is refused | pod without sidecar in `production` | `exit:56` or `exit:52` (connected, then dropped) |
| other namespace is cut off | pod without sidecar in `e2e-outside`, to a backend pod's IP, `--connect-timeout 5` | `exit:28` (never connected) |

The last two use different exit codes on purpose. The first shows the network allowed the connection and mutual TLS refused it.

`20-operator.sh`:
- `deleted policy comes back`: delete `backend-authz`; it returns within 30 seconds; frontend gets 200 and intruder gets 403

- [ ] **Step 4: Run `tests/e2e/run.sh`.** Expected: FAIL, nothing deployed.

- [ ] **Step 5: Write policies, routes and deployment**

`default-deny.yaml`:
- `PeerAuthentication` STRICT in `istio-system`
- `AuthorizationPolicy allow-nothing` in `istio-system` with `spec: {}`
- `AuthorizationPolicy allow-ingress-gateway` selecting `istio: ingressgateway`, with one empty rule
- `NetworkPolicy` for `production`: deny all, then allow
  - in: the same namespace; from `istio-system`, gateway pods to 8080 and Prometheus pods to 15020
  - out: the same namespace; DNS in `kube-system` on 53 UDP and TCP; `istio-system` on 15012 and 4317

`service-policies.yaml`: `ServiceMesh frontend` allows `GatewayPrincipal`, methods GET and POST, paths `/`, `/api/*` and `/health`. `ServiceMesh backend` allows `cluster.local/ns/production/sa/frontend`, methods GET and POST, path `/api/v1/*`.

`traffic-management.yaml`: the routes above, keeping today's retries, timeout, connection pool and outlier settings where valid. Set `consecutive5xxErrors: 0` beside `consecutiveGatewayErrors: 5`: its default of 5 would eject a failing canary and hide its errors from the measurement. The external-API entries, fault delay and unknown fields go.

`local.sh deploy` creates `production` labelled for injection, a CA and certificate for `*.mesh.internal` (`.local/certs/`, secret `mesh-tls-cert`, reused if present), then applies policies, sample and routes. `policies-apply` applies only files directly in `policies/`.

- [ ] **Step 6: Verify**

Run: `istioctl validate` on the three files, then `scripts/local.sh images && scripts/local.sh deploy && tests/e2e/run.sh`
Expected: all PASS.

- [ ] **Step 7: Prove the checks can fail**

Do each of these on the cluster only, and expect `intruder is refused` to FAIL both times:
- scale the operator to 0, then replace `backend-authz` with one that has the caller and the path as two separate rules
- with the operator still at 0, delete `backend-authz` and `allow-nothing`

Then scale the operator back to 1, rerun `scripts/local.sh deploy` and the checks: all PASS. Record the output in the commit message body.

- [ ] **Step 8: Commit** `feat: add sample services and working zero-trust policies`

---

### Task 6: Tracing and metrics

**Files:**
- Rewrite: `services/tracing/jaeger-deployment.yaml`, `services/tracing/telemetry-config.yaml`
- Create: `tests/e2e/30-tracing.sh`
- Modify: `scripts/local.sh` (`deploy`), `Makefile` (`tracing-deploy`, `monitoring-deploy`, port-forward targets)

**Interfaces:**
- Produces: Services `jaeger-collector:4317` and `jaeger-query:16686` in `istio-system`, no base path; Deployment `prometheus`, container `prometheus-server`.

- [ ] **Step 1: Write the failing check**

`one trace spans the whole path`: send 5 HTTPS requests through the gateway, then poll Jaeger's `/api/traces?service=frontend.production` for up to 60 seconds until a single trace has processes named `istio-ingressgateway.istio-system`, `frontend.production` and `backend.production`.

- [ ] **Step 2: Implement**

- Jaeger v2 with its default in-memory setup, `JAEGER_LISTEN_HOST=0.0.0.0`, requests 100m/256Mi. Elasticsearch settings go. The `jaeger-vs` route is removed: it would publish trace data through the gateway with no login.
- `telemetry-config.yaml` keeps one `Telemetry default`: tracing provider `jaeger`, metrics provider `prometheus`, no label overrides, no `otel`. Sampling is left out so the profile's rate (100 local, 1 production) applies. The cluster tag stays; the two unused ConfigMaps go.
- `local.sh deploy` applies Prometheus from `.local/istio-1.32.2/samples/addons/prometheus.yaml`. `monitoring-deploy` applies Prometheus, Grafana and Kiali from the same folder.

- [ ] **Step 3: Verify**

Run: `scripts/local.sh deploy && tests/e2e/run.sh`
Expected: all PASS. Prometheus returns a non-empty result for `istio_requests_total{destination_service_name="backend",destination_version="v1",reporter="source"}`.

- [ ] **Step 4: Commit** `fix: make tracing and request metrics work`

---

### Task 7: Canary, promote and rollback

**Files:**
- Create: `scripts/canary.sh`, `tests/unit/canary_test.sh`, `tests/e2e/40-canary.sh`
- Modify: `scripts/deploy-pipeline.yaml` (remove the embedded scripts and the invalid `syncHooks`; add an "untested" header), `Makefile` (`deploy-canary`, `promote-canary`, `rollback`)

**Interfaces:**
- Consumes: `<service>-vs` and `<service>-dr` laid out as in Task 5; Prometheus from Task 6.
- Produces: `canary.sh start <service> <namespace> <version> [weight=10]`, `promote <service> <namespace>`, `rollback <service> <namespace>`. Variables `CANARY_WINDOW` (60), `CANARY_MAX_ERROR_RATE` (0.05), `CANARY_MIN_REQUESTS` (20). Exit codes: 0 kept, 1 refused before any change, 2 rolled back.

Error rate, for the new version only, with `W` the window in seconds:

```
sum(increase(istio_requests_total{reporter="source",destination_service_name="S",destination_service_namespace="N",destination_version="V",response_code=~"5.."}[Ws]))
/ sum(increase(istio_requests_total{reporter="source",destination_service_name="S",destination_service_namespace="N",destination_version="V"}[Ws]))
```

Run through `promtool query instant -o json http://localhost:9090` inside the Prometheus pod. No 5xx series counts as 0 errors. No total, or fewer than the minimum requests, counts as failure.

- [ ] **Step 1: Write failing unit tests** with a stub `kubectl` that records patches and returns canned Prometheus answers, `CANARY_WINDOW=1`

- `keeps_healthy`: 100 requests, 1 error; exit 0, last patch leaves weights 90/10
- `rolls_back_on_errors`: 100 requests, 6 errors; exit 2, final weights 100/0
- `rolls_back_without_traffic`: empty result; exit 2, output contains `too few requests`
- `unknown_version`: `v9` is not a subset; exit 1, no patch made, output lists the known versions
- `version_already_stable`: exit 1, no patch
- `bad_weight`: `0`, `101` and `abc` each exit 1, no patch
- `interrupt_rolls_back`: SIGINT during the window; final weights 100/0
- `promote`: stable route becomes the canary version at 100, canary weight 0
- `promote_without_canary`: canary weight is 0; exit 1, no patch

- [ ] **Step 2: Run them.** Expected: FAIL.

- [ ] **Step 3: Implement `canary.sh`.** Each change is one JSON patch covering both routes, so weights always total 100.

- [ ] **Step 4: Write `40-canary.sh`**

`as-frontend` calls the backend about 10 times a second in the background. `CANARY_WINDOW=45`, weight 30.
- `healthy canary is kept`: `start backend production v2 30` exits 0; responses include both v1 and v2
- `promote`: all of 20 calls answer v2; then `reset_state` restores v1
- `failing canary rolls back`: `start backend production v3 30` exits 2; all of 20 calls answer v1
- `manual rollback`: start v2, then `rollback`; all of 20 calls answer v1

- [ ] **Step 5: Verify**

Run: `tests/unit/run.sh && tests/e2e/run.sh tests/e2e/40-canary.sh`
Expected: all PASS.

- [ ] **Step 6: Commit** `feat: replace the YAML canary scripts with a working command`

---

### Task 8: meshctl

**Files:**
- Modify: `scripts/meshctl`, `Makefile` (`service-register`, `security-audit`, `validate-*`, `service-status`)
- Create: `tests/unit/meshctl_test.sh`, `tests/e2e/50-meshctl.sh`

**Interfaces:**
- Consumes: `use_cluster`, the `ServiceMesh` resource, `jaeger-query:16686`.
- Produces: `meshctl register --service S [-n N] [--allow-from ACCOUNT]... [--allow-gateway] [--methods GET,POST] [--paths /a,/b]`; `validate [-n N|--all]`; `status`; `security audit [-n N]`; `trace --service S [-n N] [--time 1h]`; `policy sync`. `make service-register` accepts `ALLOW_FROM`.

- [ ] **Step 1: Write failing unit tests** with a stub `kubectl` and `istioctl`

- `register_builds_resource`: `--service a -n production --allow-from web --methods GET --paths /x` applies a `ServiceMesh` with selector `app: a`, account `a`, principal `cluster.local/ns/production/sa/web`
- `register_rejects_other_namespace`: `--allow-from staging/web` exits 1, output contains `same namespace`, nothing applied
- `register_warns_no_callers`: exit 0, output contains `nobody can call`
- `register_warns_no_injection`: namespace lacks `istio-injection=enabled`; output contains `will not be enforced`
- `register_reports_error`: resource reaches Phase `Error`; exit 1 with its message
- `unknown_option`: `validate --bogus` and `register --version v2` exit 1 and name the option
- `missing_value`: `register --service` exits 1 with a message, not a shell error
- `trace_closes_port_forward`: no stub port-forward process remains, including when the query fails

- [ ] **Step 2: Run them.** Expected: FAIL.

- [ ] **Step 3: Implement**

- `validate`: `istioctl analyze` for the scope, plus every `ServiceMesh` in scope must be Ready.
- `status`: control-plane pods, gateways, `ServiceMesh` list, `istioctl proxy-status`.
- `security audit`: fails if the namespace lacks the injection label, effective STRICT mutual TLS (namespace or mesh-wide), or a deny-all NetworkPolicy, or if any running pod matches no `ServiceMesh` selector. Lists each problem by `app` label.
- `trace`: queries service `<S>.<N>`, uses a free local port, and closes the forward through a trap.

- [ ] **Step 4: Write `50-meshctl.sh`**

- `audit names only the intruder`: runs first, with no temporary pods present; exits 1, and `intruder` is the only workload listed
- `validate`, `status` and `trace` each exit 0; `trace` prints at least one trace ID
- `register opens access`: deploy `extra` (sample image, `e2e=true`); `as-frontend` gets 403; `meshctl register --service extra -n production --allow-from frontend`; the call becomes 200 within 30 seconds
- `other namespace is reported`: apply a `ServiceMesh` with a caller from `staging`; Phase becomes `Error`
- `unregister closes access`: delete `ServiceMesh extra`; the call returns to 403 within 30 seconds and account `extra` still exists

- [ ] **Step 5: Verify**

Run: `tests/unit/run.sh && tests/e2e/run.sh tests/e2e/50-meshctl.sh`
Expected: all PASS.

- [ ] **Step 6: Commit** `fix: make meshctl commands work and register through the operator`

---

### Task 9: One-command run, documentation and a clean-machine check

**Files:**
- Modify: `scripts/local.sh` (`up`), `Makefile`, `infra/eks/cluster.yaml` and `infra/eks/multi-region.tf` (header comment only)
- Create: `infra/eks/README.md`
- Rewrite: `docs/README.md`

**Interfaces:**
- Consumes: everything above.
- Produces: `make local-up`, `make local-test`, `make local-down`.

- [ ] **Step 1: Implement `local.sh up`**

Order: checks, tools, cluster; then image builds and Istio install in parallel; then operator, policies, Prometheus, Jaeger, sample and routes. Waits until every Deployment is Available, restarts Deployments whose image was rebuilt, and ends by printing the HTTPS address, a working `curl` line and the next commands. A failed step names itself and exits non-zero.

- [ ] **Step 2: Finish the Makefile**

- `local-test` runs `tests/unit/run.sh` (which includes the production profile render) and then `tests/e2e/run.sh`.
- Every target that talks to a cluster goes through `scripts/with-cluster` or a script using `use_cluster`.
- `deploy-all` and `destroy-all` are removed. `eks-*` and `terraform-*` stay, with `(untested)` in their help text, and do not receive the local kubeconfig.
- `help` lists every target. `.PHONY` is complete.

- [ ] **Step 3: Write the documentation**

`docs/README.md`: what it is, the three local commands, how to register a service, canary use, `MESH_KUBECONFIG`, what `local-test` proves, and what is untested (AWS, the production profile beyond rendering, OPA, ArgoCD, Grafana, Kiali). It drops the "production-ready", 10,000-service, multi-region and compliance claims, and leaves the licence line as it is. `infra/eks/README.md` lists the known gaps from the spec, plus `eksctl` refusing `--name` together with `-f`.

- [ ] **Step 4: Verify from nothing**

Run: `make local-down && rm -rf .local && make local-up && make local-test && make local-up && make local-test`
Expected: every check PASS both times. `.local/` holds only files this project downloaded or generated; look before removing it.

Then check:
- memory requested, summed from `kubectl describe node`, is under 4 GB
- `make local-down` leaves no `mesh-local` container
- `~/.kube/config` is unchanged or still absent
- with `MESH_KUBECONFIG` set to a dummy file, `make local-test` still uses `kind-mesh-local`
- every command in the README has been run as written

- [ ] **Step 5: Commit** `docs: describe what the platform does and what is tested`
