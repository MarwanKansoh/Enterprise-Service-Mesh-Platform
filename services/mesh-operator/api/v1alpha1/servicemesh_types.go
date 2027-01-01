package v1alpha1

import (
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
)

// ServiceMeshSpec says who may call one service. Mutual TLS is always strict.
type ServiceMeshSpec struct {
	// ServiceAccount the service runs as. It is created if missing.
	// +kubebuilder:validation:MinLength=1
	ServiceAccount string `json:"serviceAccount"`
	// Selector picks the service's pods by label.
	// +kubebuilder:validation:MinProperties=1
	Selector map[string]string `json:"selector"`
	// AllowedPrincipals lists the callers. If empty, nobody can call the service.
	AllowedPrincipals []string `json:"allowedPrincipals,omitempty"`
	// AllowedMethods limits the HTTP methods. If empty, any method is allowed.
	// +kubebuilder:validation:items:MinLength=1
	AllowedMethods []string `json:"allowedMethods,omitempty"`
	// AllowedPaths limits the HTTP paths. If empty, any path is allowed.
	// +kubebuilder:validation:items:MinLength=1
	AllowedPaths []string `json:"allowedPaths,omitempty"`
}

// ServiceMeshStatus reports whether the spec is in force.
type ServiceMeshStatus struct {
	// Phase is Ready or Error.
	Phase              string `json:"phase,omitempty"`
	ObservedGeneration int64  `json:"observedGeneration,omitempty"`
	// +listType=map
	// +listMapKey=type
	Conditions []metav1.Condition `json:"conditions,omitempty"`
}

// +kubebuilder:object:root=true
// +kubebuilder:subresource:status
// +kubebuilder:printcolumn:name="Phase",type=string,JSONPath=`.status.phase`
type ServiceMesh struct {
	metav1.TypeMeta   `json:",inline"`
	metav1.ObjectMeta `json:"metadata,omitempty"`

	Spec   ServiceMeshSpec   `json:"spec"`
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
