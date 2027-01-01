package controllers

import (
	"maps"
	"slices"
	"strings"
	"testing"

	securityapi "istio.io/api/security/v1"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"

	meshv1alpha1 "github.com/enterprise-mesh/operator/api/v1alpha1"
)

const frontend = "cluster.local/ns/production/sa/frontend"

// testMesh returns a valid resource with one caller, method and path.
func testMesh() *meshv1alpha1.ServiceMesh {
	return &meshv1alpha1.ServiceMesh{
		ObjectMeta: metav1.ObjectMeta{Name: "api", Namespace: "production", UID: "api-uid", Generation: 1},
		Spec: meshv1alpha1.ServiceMeshSpec{
			ServiceAccount:    "api",
			Selector:          map[string]string{"app": "api"},
			AllowedPrincipals: []string{frontend},
			AllowedMethods:    []string{"GET"},
			AllowedPaths:      []string{"/items"},
		},
	}
}

func TestAuthorizationPolicyIsOneRule(t *testing.T) {
	p := DesiredAuthorizationPolicy(testMesh())

	if p.Name != "api-authz" || p.Namespace != "production" {
		t.Errorf("object is %s/%s, want production/api-authz", p.Namespace, p.Name)
	}
	if p.Spec.Action != securityapi.AuthorizationPolicy_ALLOW {
		t.Errorf("action = %v, want ALLOW", p.Spec.Action)
	}
	if got := p.Spec.Selector.GetMatchLabels(); !maps.Equal(got, map[string]string{"app": "api"}) {
		t.Errorf("selector = %v", got)
	}
	if len(p.Spec.Rules) != 1 {
		t.Fatalf("got %d rules, want 1", len(p.Spec.Rules))
	}
	rule := p.Spec.Rules[0]
	if len(rule.From) != 1 || len(rule.To) != 1 {
		t.Fatalf("got %d from and %d to, want 1 of each", len(rule.From), len(rule.To))
	}
	if got := rule.From[0].Source.Principals; !slices.Equal(got, []string{frontend}) {
		t.Errorf("principals = %v", got)
	}
	if got := rule.To[0].Operation.Methods; !slices.Equal(got, []string{"GET"}) {
		t.Errorf("methods = %v", got)
	}
	if got := rule.To[0].Operation.Paths; !slices.Equal(got, []string{"/items"}) {
		t.Errorf("paths = %v", got)
	}
}

func TestNoCallersAllowsNobody(t *testing.T) {
	sm := testMesh()
	sm.Spec.AllowedPrincipals = nil

	p := DesiredAuthorizationPolicy(sm)

	if p.Spec.Action != securityapi.AuthorizationPolicy_ALLOW || len(p.Spec.Rules) != 0 {
		t.Errorf("action = %v with %d rules, want ALLOW with none", p.Spec.Action, len(p.Spec.Rules))
	}
}

func TestNoMethodsOrPathsMeansAny(t *testing.T) {
	sm := testMesh()
	sm.Spec.AllowedMethods, sm.Spec.AllowedPaths = nil, nil

	p := DesiredAuthorizationPolicy(sm)

	if len(p.Spec.Rules) != 1 || len(p.Spec.Rules[0].From) != 1 || len(p.Spec.Rules[0].To) != 0 {
		t.Errorf("rules = %v, want one rule with a caller and an empty To", p.Spec.Rules)
	}
}

func TestPeerAuthenticationIsStrict(t *testing.T) {
	p := DesiredPeerAuthentication(testMesh())

	if p.Name != "api-mtls" || p.Namespace != "production" {
		t.Errorf("object is %s/%s, want production/api-mtls", p.Namespace, p.Name)
	}
	if mode := p.Spec.Mtls.GetMode(); mode != securityapi.PeerAuthentication_MutualTLS_STRICT {
		t.Errorf("mode = %v, want STRICT", mode)
	}
	if got := p.Spec.Selector.GetMatchLabels(); !maps.Equal(got, map[string]string{"app": "api"}) {
		t.Errorf("selector = %v", got)
	}
}

func TestValidate(t *testing.T) {
	caller := func(p string) func(*meshv1alpha1.ServiceMesh) {
		return func(sm *meshv1alpha1.ServiceMesh) { sm.Spec.AllowedPrincipals = []string{frontend, p} }
	}
	tests := []struct {
		name    string
		edit    func(*meshv1alpha1.ServiceMesh)
		wantErr string // empty means valid
	}{
		{"own namespace", func(*meshv1alpha1.ServiceMesh) {}, ""},
		{"ingress gateway", caller(GatewayPrincipal), ""},
		{"other namespace", caller("cluster.local/ns/other/sa/x"), `"cluster.local/ns/other/sa/x"`},
		{"anyone", caller("*"), `"*"`},
		{"any account", caller("cluster.local/ns/production/sa/*"), `"cluster.local/ns/production/sa/*"`},
		{"account prefix", caller("cluster.local/ns/production/sa/front*"), `"cluster.local/ns/production/sa/front*"`},
		{"no account", caller("cluster.local/ns/production/sa/"), `"cluster.local/ns/production/sa/"`},
		{"empty principal", caller(""), `""`},
		{"empty selector", func(sm *meshv1alpha1.ServiceMesh) { sm.Spec.Selector = map[string]string{} }, "selector"},
		{"empty service account", func(sm *meshv1alpha1.ServiceMesh) { sm.Spec.ServiceAccount = "" }, "serviceAccount"},
		{"bad service account name", func(sm *meshv1alpha1.ServiceMesh) { sm.Spec.ServiceAccount = "Not_A_Name" }, "serviceAccount"},
		{"empty method", func(sm *meshv1alpha1.ServiceMesh) { sm.Spec.AllowedMethods = []string{"GET", ""} }, `allowedMethods entry ""`},
		{"method with space", func(sm *meshv1alpha1.ServiceMesh) { sm.Spec.AllowedMethods = []string{"GET POST"} }, `"GET POST"`},
		{"empty path", func(sm *meshv1alpha1.ServiceMesh) { sm.Spec.AllowedPaths = []string{""} }, `allowedPaths entry ""`},
		{"path with tab", func(sm *meshv1alpha1.ServiceMesh) { sm.Spec.AllowedPaths = []string{"/a\tb"} }, `"/a\tb"`},
		{"bad selector key", func(sm *meshv1alpha1.ServiceMesh) { sm.Spec.Selector = map[string]string{"my app": "api"} }, `"my app"`},
		{"bad selector value", func(sm *meshv1alpha1.ServiceMesh) { sm.Spec.Selector = map[string]string{"app": "a*"} }, `"a*"`},
		{"prefixed label", func(sm *meshv1alpha1.ServiceMesh) { sm.Spec.Selector = map[string]string{"app.kubernetes.io/name": ""} }, ""},
		{"root namespace", func(sm *meshv1alpha1.ServiceMesh) { sm.Namespace, sm.Spec.AllowedPrincipals = "istio-system", nil }, "whole mesh"},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			sm := testMesh()
			tt.edit(sm)

			err := Validate(sm)

			switch {
			case tt.wantErr == "" && err != nil:
				t.Errorf("unexpected error: %v", err)
			case tt.wantErr != "" && (err == nil || !strings.Contains(err.Error(), tt.wantErr)):
				t.Errorf("error = %v, want one mentioning %s", err, tt.wantErr)
			}
		})
	}
}
