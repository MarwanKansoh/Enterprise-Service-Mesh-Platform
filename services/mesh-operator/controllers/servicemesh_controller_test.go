package controllers

import (
	"context"
	"slices"
	"testing"

	securityapi "istio.io/api/security/v1"
	securityv1 "istio.io/client-go/pkg/apis/security/v1"
	corev1 "k8s.io/api/core/v1"
	apierrors "k8s.io/apimachinery/pkg/api/errors"
	"k8s.io/apimachinery/pkg/api/meta"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/apimachinery/pkg/runtime"
	"k8s.io/apimachinery/pkg/types"
	clientgoscheme "k8s.io/client-go/kubernetes/scheme"
	ctrl "sigs.k8s.io/controller-runtime"
	"sigs.k8s.io/controller-runtime/pkg/client"
	"sigs.k8s.io/controller-runtime/pkg/client/fake"

	meshv1alpha1 "github.com/enterprise-mesh/operator/api/v1alpha1"
)

var (
	meshKey    = types.NamespacedName{Namespace: "production", Name: "api"}
	accountKey = types.NamespacedName{Namespace: "production", Name: "api"}
	mtlsKey    = types.NamespacedName{Namespace: "production", Name: "api-mtls"}
	authzKey   = types.NamespacedName{Namespace: "production", Name: "api-authz"}
)

func newReconciler(t *testing.T, objs ...client.Object) *ServiceMeshReconciler {
	t.Helper()
	scheme := runtime.NewScheme()
	for _, add := range []func(*runtime.Scheme) error{
		clientgoscheme.AddToScheme, meshv1alpha1.AddToScheme, securityv1.AddToScheme,
	} {
		if err := add(scheme); err != nil {
			t.Fatal(err)
		}
	}
	c := fake.NewClientBuilder().WithScheme(scheme).WithObjects(objs...).
		WithStatusSubresource(&meshv1alpha1.ServiceMesh{}).Build()
	return &ServiceMeshReconciler{Client: c, Scheme: scheme}
}

func reconcile(t *testing.T, r *ServiceMeshReconciler) {
	t.Helper()
	if _, err := r.Reconcile(context.Background(), ctrl.Request{NamespacedName: meshKey}); err != nil {
		t.Fatalf("reconcile: %v", err)
	}
}

func get[T client.Object](t *testing.T, r *ServiceMeshReconciler, key types.NamespacedName, obj T) T {
	t.Helper()
	if err := r.Get(context.Background(), key, obj); err != nil {
		t.Fatalf("get %s: %v", key, err)
	}
	return obj
}

func assertMissing(t *testing.T, r *ServiceMeshReconciler, key types.NamespacedName, obj client.Object) {
	t.Helper()
	if err := r.Get(context.Background(), key, obj); !apierrors.IsNotFound(err) {
		t.Errorf("%T %s should not exist, get returned %v", obj, key, err)
	}
}

func update(t *testing.T, r *ServiceMeshReconciler, obj client.Object) {
	t.Helper()
	if err := r.Update(context.Background(), obj); err != nil {
		t.Fatalf("update: %v", err)
	}
}

func assertStatus(t *testing.T, r *ServiceMeshReconciler, phase, reason string) {
	t.Helper()
	sm := get(t, r, meshKey, &meshv1alpha1.ServiceMesh{})
	if sm.Status.Phase != phase {
		t.Errorf("phase = %q, want %q", sm.Status.Phase, phase)
	}
	if sm.Status.ObservedGeneration != sm.Generation {
		t.Errorf("observedGeneration = %d, want %d", sm.Status.ObservedGeneration, sm.Generation)
	}
	cond := meta.FindStatusCondition(sm.Status.Conditions, "Ready")
	if cond == nil {
		t.Fatal("no Ready condition")
	}
	wantStatus := metav1.ConditionFalse
	if phase == "Ready" {
		wantStatus = metav1.ConditionTrue
	}
	if cond.Status != wantStatus || cond.Reason != reason {
		t.Errorf("condition = %s/%s, want %s/%s", cond.Status, cond.Reason, wantStatus, reason)
	}
}

func principals(t *testing.T, r *ServiceMeshReconciler) []string {
	t.Helper()
	p := get(t, r, authzKey, &securityv1.AuthorizationPolicy{})
	if len(p.Spec.Rules) != 1 || len(p.Spec.Rules[0].From) != 1 {
		t.Fatalf("rules = %v, want one rule with one From", p.Spec.Rules)
	}
	return p.Spec.Rules[0].From[0].Source.Principals
}

func TestCreatesAllObjects(t *testing.T) {
	r := newReconciler(t, testMesh())

	reconcile(t, r)

	get(t, r, accountKey, &corev1.ServiceAccount{})
	get(t, r, mtlsKey, &securityv1.PeerAuthentication{})
	get(t, r, authzKey, &securityv1.AuthorizationPolicy{})
	assertStatus(t, r, "Ready", "Reconciled")
}

func TestSecondReconcileChangesNothing(t *testing.T) {
	r := newReconciler(t, testMesh())
	versions := func() []string {
		return []string{
			get(t, r, meshKey, &meshv1alpha1.ServiceMesh{}).ResourceVersion,
			get(t, r, accountKey, &corev1.ServiceAccount{}).ResourceVersion,
			get(t, r, mtlsKey, &securityv1.PeerAuthentication{}).ResourceVersion,
			get(t, r, authzKey, &securityv1.AuthorizationPolicy{}).ResourceVersion,
		}
	}
	reconcile(t, r)
	before := versions()

	reconcile(t, r)

	if after := versions(); !slices.Equal(before, after) {
		t.Errorf("resource versions changed from %v to %v", before, after)
	}
}

func TestExistingServiceAccountUntouched(t *testing.T) {
	r := newReconciler(t, testMesh(), &corev1.ServiceAccount{ObjectMeta: metav1.ObjectMeta{
		Name: "api", Namespace: "production", Labels: map[string]string{"team": "payments"},
	}})

	reconcile(t, r)

	sa := get(t, r, accountKey, &corev1.ServiceAccount{})
	if sa.Labels["team"] != "payments" || len(sa.OwnerReferences) != 0 {
		t.Errorf("account changed: labels %v, owners %v", sa.Labels, sa.OwnerReferences)
	}
	assertStatus(t, r, "Ready", "Reconciled")
}

func TestServiceAccountHasNoOwner(t *testing.T) {
	r := newReconciler(t, testMesh())

	reconcile(t, r)

	if owners := get(t, r, accountKey, &corev1.ServiceAccount{}).OwnerReferences; len(owners) != 0 {
		t.Errorf("account owners = %v, want none", owners)
	}
	sm := testMesh()
	for _, obj := range []client.Object{
		get(t, r, mtlsKey, &securityv1.PeerAuthentication{}),
		get(t, r, authzKey, &securityv1.AuthorizationPolicy{}),
	} {
		if !metav1.IsControlledBy(obj, sm) {
			t.Errorf("%T owners = %v, want the ServiceMesh as controller", obj, obj.GetOwnerReferences())
		}
	}
}

func TestRepairsEditedPolicy(t *testing.T) {
	r := newReconciler(t, testMesh())
	reconcile(t, r)

	authz := get(t, r, authzKey, &securityv1.AuthorizationPolicy{})
	authz.Spec.Rules[0].From[0].Source.Principals = []string{"*"}
	update(t, r, authz)
	mtls := get(t, r, mtlsKey, &securityv1.PeerAuthentication{})
	mtls.Spec.Mtls.Mode = securityapi.PeerAuthentication_MutualTLS_PERMISSIVE
	update(t, r, mtls)

	reconcile(t, r)

	if got := principals(t, r); !slices.Equal(got, []string{frontend}) {
		t.Errorf("principals = %v, want %v", got, frontend)
	}
	mtls = get(t, r, mtlsKey, &securityv1.PeerAuthentication{})
	if mode := mtls.Spec.Mtls.GetMode(); mode != securityapi.PeerAuthentication_MutualTLS_STRICT {
		t.Errorf("mode = %v, want STRICT", mode)
	}
}

func TestRecreatesDeletedPolicy(t *testing.T) {
	r := newReconciler(t, testMesh())
	reconcile(t, r)
	if err := r.Delete(context.Background(), get(t, r, authzKey, &securityv1.AuthorizationPolicy{})); err != nil {
		t.Fatal(err)
	}

	reconcile(t, r)

	get(t, r, authzKey, &securityv1.AuthorizationPolicy{})
}

func TestDoesNotOverwriteUnownedPolicy(t *testing.T) {
	r := newReconciler(t, testMesh(), &securityv1.AuthorizationPolicy{
		ObjectMeta: metav1.ObjectMeta{Name: "api-authz", Namespace: "production"},
	})
	before := get(t, r, authzKey, &securityv1.AuthorizationPolicy{}).ResourceVersion

	reconcile(t, r)

	after := get(t, r, authzKey, &securityv1.AuthorizationPolicy{})
	if after.ResourceVersion != before || len(after.Spec.Rules) != 0 || len(after.OwnerReferences) != 0 {
		t.Errorf("foreign policy was changed: %v", after)
	}
	assertMissing(t, r, mtlsKey, &securityv1.PeerAuthentication{})
	assertMissing(t, r, accountKey, &corev1.ServiceAccount{})
	assertStatus(t, r, "Error", "NameConflict")
}

func TestDoesNotOverwriteUnownedPeerAuthentication(t *testing.T) {
	r := newReconciler(t, testMesh(), &securityv1.PeerAuthentication{
		ObjectMeta: metav1.ObjectMeta{Name: "api-mtls", Namespace: "production"},
	})

	reconcile(t, r)

	if p := get(t, r, mtlsKey, &securityv1.PeerAuthentication{}); p.Spec.Mtls != nil {
		t.Errorf("foreign PeerAuthentication was changed: %v", p)
	}
	assertMissing(t, r, authzKey, &securityv1.AuthorizationPolicy{})
	assertStatus(t, r, "Error", "NameConflict")
}

func TestInvalidSpecKeepsLastRules(t *testing.T) {
	r := newReconciler(t, testMesh())
	reconcile(t, r)
	sm := get(t, r, meshKey, &meshv1alpha1.ServiceMesh{})
	sm.Spec.AllowedPrincipals = []string{"cluster.local/ns/other/sa/x"}
	update(t, r, sm)

	reconcile(t, r)

	if got := principals(t, r); !slices.Equal(got, []string{frontend}) {
		t.Errorf("principals = %v, want the earlier %v", got, frontend)
	}
	assertStatus(t, r, "Error", "InvalidSpec")
}

func TestRecoversFromError(t *testing.T) {
	sm := testMesh()
	sm.Spec.AllowedPrincipals = []string{"*"}
	r := newReconciler(t, sm)
	reconcile(t, r)
	assertStatus(t, r, "Error", "InvalidSpec")
	assertMissing(t, r, accountKey, &corev1.ServiceAccount{})

	sm = get(t, r, meshKey, &meshv1alpha1.ServiceMesh{})
	sm.Spec.AllowedPrincipals = []string{frontend}
	update(t, r, sm)
	reconcile(t, r)

	assertStatus(t, r, "Ready", "Reconciled")
}

func TestLeavesDeletedMeshAlone(t *testing.T) {
	sm := testMesh()
	now := metav1.Now()
	sm.DeletionTimestamp, sm.Finalizers = &now, []string{"foregroundDeletion"}
	r := newReconciler(t, sm)

	reconcile(t, r)

	assertMissing(t, r, authzKey, &securityv1.AuthorizationPolicy{})
}
