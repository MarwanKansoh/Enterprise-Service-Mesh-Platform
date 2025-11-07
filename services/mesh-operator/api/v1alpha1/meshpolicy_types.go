package v1alpha1

import (
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
)

type MeshPolicySpec struct {
	PolicyType   string            `json:"policyType"`
	Rules        []PolicyRule      `json:"rules"`
	Enforcement  string            `json:"enforcement,omitempty"`
	Compliance   ComplianceConfig  `json:"compliance,omitempty"`
}

type PolicyRule struct {
	Name        string            `json:"name"`
	Selector    map[string]string `json:"selector"`
	Action      string            `json:"action"`
	Conditions  []string          `json:"conditions,omitempty"`
}

type ComplianceConfig struct {
	Required    bool     `json:"required"`
	Standards   []string `json:"standards,omitempty"`
	AuditLevel  string   `json:"auditLevel,omitempty"`
}

type MeshPolicyStatus struct {
	Phase       string      `json:"phase,omitempty"`
	LastUpdated metav1.Time `json:"lastUpdated,omitempty"`
	Violations  int         `json:"violations,omitempty"`
}

// +kubebuilder:object:root=true
// +kubebuilder:subresource:status
type MeshPolicy struct {
	metav1.TypeMeta   `json:",inline"`
	metav1.ObjectMeta `json:"metadata,omitempty"`

	Spec   MeshPolicySpec   `json:"spec,omitempty"`
	Status MeshPolicyStatus `json:"status,omitempty"`
}

// +kubebuilder:object:root=true
type MeshPolicyList struct {
	metav1.TypeMeta `json:",inline"`
	metav1.ListMeta `json:"metadata,omitempty"`
	Items           []MeshPolicy `json:"items"`
}

func init() {
	SchemeBuilder.Register(&MeshPolicy{}, &MeshPolicyList{})
}