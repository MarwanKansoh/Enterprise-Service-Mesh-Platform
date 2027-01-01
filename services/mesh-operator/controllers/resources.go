package controllers

import (
	"errors"
	"fmt"
	"maps"
	"slices"
	"strings"
	"unicode"

	securityapi "istio.io/api/security/v1"
	typeapi "istio.io/api/type/v1beta1"
	securityv1 "istio.io/client-go/pkg/apis/security/v1"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/apimachinery/pkg/util/validation"

	meshv1alpha1 "github.com/enterprise-mesh/operator/api/v1alpha1"
)

// GatewayPrincipal is the ingress gateway's identity, the one caller allowed
// from outside a service's own namespace.
const GatewayPrincipal = "cluster.local/ns/istio-system/sa/istio-ingressgateway-service-account"

// rootNamespace is Istio's root namespace. An AuthorizationPolicy there selects
// pods in every namespace, and a PeerAuthentication with a selector is ignored.
const rootNamespace = "istio-system"

// Validate reports why a spec cannot be applied, or nil if it can.
func Validate(sm *meshv1alpha1.ServiceMesh) error {
	if sm.Namespace == rootNamespace {
		return fmt.Errorf("namespace %q is not allowed: rules there would apply to the whole mesh", rootNamespace)
	}
	if msgs := validation.IsDNS1123Subdomain(sm.Spec.ServiceAccount); len(msgs) > 0 {
		return fmt.Errorf("serviceAccount %q is not a valid name: %s", sm.Spec.ServiceAccount, strings.Join(msgs, "; "))
	}
	// An empty selector would apply the rules to the whole namespace.
	if len(sm.Spec.Selector) == 0 {
		return errors.New("selector must not be empty")
	}
	// Sorted, so the same spec always reports the same label.
	for _, key := range slices.Sorted(maps.Keys(sm.Spec.Selector)) {
		if msgs := validation.IsQualifiedName(key); len(msgs) > 0 {
			return fmt.Errorf("selector key %q is not a valid label key: %s", key, strings.Join(msgs, "; "))
		}
		value := sm.Spec.Selector[key]
		if msgs := validation.IsValidLabelValue(value); len(msgs) > 0 {
			return fmt.Errorf("selector value %q is not a valid label value: %s", value, strings.Join(msgs, "; "))
		}
	}
	if err := validateEntries("allowedMethods", sm.Spec.AllowedMethods); err != nil {
		return err
	}
	if err := validateEntries("allowedPaths", sm.Spec.AllowedPaths); err != nil {
		return err
	}
	ownAccounts := "cluster.local/ns/" + sm.Namespace + "/sa/"
	for _, p := range sm.Spec.AllowedPrincipals {
		if p == GatewayPrincipal {
			continue
		}
		name, ok := strings.CutPrefix(p, ownAccounts)
		if !ok || len(validation.IsDNS1123Subdomain(name)) > 0 {
			return fmt.Errorf("allowed principal %q must be the ingress gateway or name one account as %s<name>", p, ownAccounts)
		}
	}
	return nil
}

func validateEntries(field string, values []string) error {
	for _, v := range values {
		if v == "" || strings.ContainsFunc(v, unicode.IsSpace) {
			return fmt.Errorf("%s entry %q must not be empty or contain whitespace", field, v)
		}
	}
	return nil
}

// DesiredPeerAuthentication requires mutual TLS of every caller of the selected pods.
func DesiredPeerAuthentication(sm *meshv1alpha1.ServiceMesh) *securityv1.PeerAuthentication {
	return &securityv1.PeerAuthentication{
		ObjectMeta: metav1.ObjectMeta{Name: sm.Name + "-mtls", Namespace: sm.Namespace},
		Spec: securityapi.PeerAuthentication{
			Selector: selector(sm),
			Mtls:     &securityapi.PeerAuthentication_MutualTLS{Mode: securityapi.PeerAuthentication_MutualTLS_STRICT},
		},
	}
}

// DesiredAuthorizationPolicy allows a request only if its caller, method and
// path all match. With no callers it has no rules, so nothing is allowed.
func DesiredAuthorizationPolicy(sm *meshv1alpha1.ServiceMesh) *securityv1.AuthorizationPolicy {
	p := &securityv1.AuthorizationPolicy{
		ObjectMeta: metav1.ObjectMeta{Name: sm.Name + "-authz", Namespace: sm.Namespace},
		Spec: securityapi.AuthorizationPolicy{
			Selector: selector(sm),
			Action:   securityapi.AuthorizationPolicy_ALLOW,
		},
	}
	if len(sm.Spec.AllowedPrincipals) == 0 {
		return p
	}
	rule := &securityapi.Rule{
		From: []*securityapi.Rule_From{{Source: &securityapi.Source{Principals: sm.Spec.AllowedPrincipals}}},
	}
	if len(sm.Spec.AllowedMethods) > 0 || len(sm.Spec.AllowedPaths) > 0 {
		rule.To = []*securityapi.Rule_To{{Operation: &securityapi.Operation{
			Methods: sm.Spec.AllowedMethods,
			Paths:   sm.Spec.AllowedPaths,
		}}}
	}
	p.Spec.Rules = []*securityapi.Rule{rule}
	return p
}

func selector(sm *meshv1alpha1.ServiceMesh) *typeapi.WorkloadSelector {
	return &typeapi.WorkloadSelector{MatchLabels: sm.Spec.Selector}
}
