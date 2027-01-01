#!/usr/bin/env bash
# Renders both Istio profiles offline and checks the objects istioctl would apply.
. "$(dirname "$0")/helpers.sh"

ISTIOCTL=$SOURCE_ROOT/.local/bin/istioctl
[ -x "$ISTIOCTL" ] || {
  echo "FAIL no istioctl at $ISTIOCTL. Run 'make local-tools' first."
  exit 1
}

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

# YAML on stdin to a stream of JSON objects, without a cluster.
to_json() {
  HOME="$WORK" KUBECONFIG=/dev/null kubectl label --local -f - converted=yes -o json
}

# render <prod|local>: writes <env>.{yaml,err,status,json,mesh.json} in $WORK
render() {
  local istio=$SOURCE_ROOT/infra/istio status=0
  HOME="$WORK" KUBECONFIG=/dev/null "$ISTIOCTL" manifest generate \
    -f "$istio/values-common.yaml" -f "$istio/values-$1.yaml" \
    >"$WORK/$1.yaml" 2>"$WORK/$1.err" || status=$?
  echo "$status" >"$WORK/$1.status"
  [ "$status" -eq 0 ] || return 0
  to_json <"$WORK/$1.yaml" | jq -s . >"$WORK/$1.json"
  # The mesh settings are YAML inside a ConfigMap.
  {
    printf 'apiVersion: v1\nkind: MeshConfig\nmetadata: {name: mesh}\n'
    jq -r '.[] | select(.kind == "ConfigMap" and .metadata.name == "istio") | .data.mesh' "$WORK/$1.json"
  } | to_json >"$WORK/$1.mesh.json"
}

render prod &
render local &
wait

# object <env> <kind> <name> <jq filter that must be true>
object() {
  jq -e --arg kind "$2" --arg name "$3" \
    "[.[] | select(.kind == \$kind and .metadata.name == \$name)] | length == 1 and (.[0] | $4)" \
    "$WORK/$1.json" >/dev/null || fail "$1: $2/$3: expected $4"
}

# mesh <env> <jq filter that must be true>
mesh() {
  jq -e "$2" "$WORK/$1.mesh.json" >/dev/null || fail "$1: mesh config: expected $2"
}

# autoscaler <env> <name> <min> <max>
autoscaler() {
  object "$1" HorizontalPodAutoscaler "$2" ".spec.minReplicas == $3 and .spec.maxReplicas == $4"
}

renders_cleanly() {
  for env in prod local; do
    [ "$(cat "$WORK/$env.status")" = 0 ] || fail "$env: $(cat "$WORK/$env.err")"
    [ ! -s "$WORK/$env.err" ] || fail "$env stderr: $(cat "$WORK/$env.err")"
  done
}

shared_settings() {
  for env in prod local; do
    mesh "$env" '[.extensionProviders[] | select(.name == "jaeger")] == [{name: "jaeger",
      opentelemetry: {service: "jaeger-collector.istio-system.svc.cluster.local", port: 4317}}]'
    mesh "$env" '.trustDomain == "cluster.local" and .enableTracing == true'
    mesh "$env" '.defaultConfig.holdApplicationUntilProxyStarts == true'
    # Logs only: tracing and metrics providers are the Telemetry resource's job.
    mesh "$env" '.defaultProviders == {accessLogging: ["envoy"]}'
    object "$env" Deployment istiod '.spec.template.spec.containers[0].env
      | any(.name == "PILOT_SCOPE_GATEWAY_TO_NAMESPACE" and .value == "true")'
    object "$env" Deployment istio-ingressgateway '.metadata.namespace == "istio-system"
      and .spec.template.metadata.labels.istio == "ingressgateway"
      and .spec.template.spec.serviceAccountName == "istio-ingressgateway-service-account"'
  done
}

prod_sizes() {
  autoscaler prod istiod 3 10
  autoscaler prod istio-ingressgateway 3 10
  autoscaler prod istio-egressgateway 2 5
  object prod Deployment istiod '.spec.template.spec.containers[0].resources
    == {requests: {cpu: "500m", memory: "2Gi"}, limits: {cpu: 2, memory: "4Gi"}}'
  object prod Deployment istio-ingressgateway '.spec.template.spec.containers[0].resources
    == {requests: {cpu: "100m", memory: "128Mi"}, limits: {cpu: 2, memory: "1Gi"}}'
  object prod Deployment istio-egressgateway '.spec.template.spec.containers[0].resources
    == {requests: {cpu: "100m", memory: "128Mi"}, limits: {cpu: 1, memory: "512Mi"}}'
  object prod Service istio-ingressgateway '.spec.type == "LoadBalancer"
    and .metadata.annotations["service.beta.kubernetes.io/aws-load-balancer-type"] == "nlb"
    and .metadata.annotations["service.beta.kubernetes.io/aws-load-balancer-cross-zone-load-balancing-enabled"] == "true"
    and .metadata.annotations["service.beta.kubernetes.io/aws-load-balancer-backend-protocol"] == "tcp"
    and ([.spec.ports[] | [.name, .port, .targetPort]] | sort_by(.[1]))
      == [["http2", 80, 8080], ["https", 443, 8443], ["status-port", 15021, 15021], ["tls", 15443, 15443]]'
  mesh prod '.defaultConfig.tracing.sampling == 1'
  mesh prod '.defaultConfig.proxyStatsMatcher.inclusionRegexps
    == [".*outlier_detection.*", ".*circuit_breakers.*", ".*upstream_rq_retry.*", ".*_cx_.*"]'
  jq -e '.[] | select(.kind == "ConfigMap" and .metadata.name == "istio-sidecar-injector")
    | .data.values | fromjson | .global | .meshID == "mesh1" and .network == "network1"' \
    "$WORK/prod.json" >/dev/null || fail "prod: mesh ID or network"
}

local_sizes() {
  autoscaler local istiod 1 1
  autoscaler local istio-ingressgateway 1 1
  jq -e 'all(.[]; .metadata.name != "istio-egressgateway")' "$WORK/local.json" >/dev/null ||
    fail "local: has an egress gateway"
  object local Deployment istiod '.spec.template.spec.containers[0].resources.requests
    == {cpu: "100m", memory: "256Mi"}'
  object local Deployment istio-ingressgateway '.spec.template.spec.containers[0].resources.requests
    == {cpu: "50m", memory: "64Mi"}'
  object local Service istio-ingressgateway '.spec.type == "NodePort"
    and ([.spec.ports[] | select(.nodePort) | [.port, .targetPort, .nodePort]] | sort)
      == [[80, 8080, 30080], [443, 8443, 30443]]'
  jq -e '.[] | select(.kind == "ConfigMap" and .metadata.name == "istio-sidecar-injector")
    | .data.values | fromjson | .global.proxy.resources.requests == {cpu: "10m", memory: "64Mi"}' \
    "$WORK/local.json" >/dev/null || fail "local: sidecar requests"
  mesh local '.defaultConfig.tracing.sampling == 100'
}

run_test renders_cleanly
run_test shared_settings
run_test prod_sizes
run_test local_sizes
exit $FAILED
