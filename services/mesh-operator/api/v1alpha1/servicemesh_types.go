package v1alpha1

import (
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
)

type ServiceMeshSpec struct {
	ServiceAccount     string            `json:"serviceAccount"`
	Selector          map[string]string `json:"selector"`
	AllowedPrincipals []string          `json:"allowedPrincipals,omitempty"`
	AllowedMethods    []string          `json:"allowedMethods,omitempty"`
	AllowedPaths      []string          `json:"allowedPaths,omitempty"`
	MTLSMode          string            `json:"mtlsMode,omitempty"`
}

type ServiceMeshStatus struct {
	Phase       string      `json:"phase,omitempty"`
	LastUpdated metav1.Time `json:"lastUpdated,omitempty"`
	Conditions  []Condition `json:"conditions,omitempty"`
}

type Condition struct {
	Type               string      `json:"type"`
	Status             string      `json:"status"`
	LastTransitionTime metav1.Time `json:"lastTransitionTime"`
	Reason             string      `json:"reason,omitempty"`
	Message            string      `json:"message,omitempty"`
}

// +kubebuilder:object:root=true
// +kubebuilder:subresource:status
type ServiceMesh struct {
	metav1.TypeMeta   `json:",inline"`
	metav1.ObjectMeta `json:"metadata,omitempty"`

	Spec   ServiceMeshSpec   `json:"spec,omitempty"`
	Status ServiceMeshStatus `json:"status,omitempty"`
}

// +kubebuilder:object:root=true
type ServiceMeshList struct {
	metav1.TypeMeta `json:",inline"`
	metav1.ListMeta `json:"metadata,omitempty"`
	Items           []ServiceMesh `json:"items"`
}

func init() {
	SchemeBuilder.Register(&ServiceMesh{}, &ServiceMeshList{})
}