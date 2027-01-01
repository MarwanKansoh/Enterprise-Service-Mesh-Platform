package controllers

import (
	"context"
	"errors"
	"fmt"
	"maps"
	"strings"
	"time"

	"google.golang.org/protobuf/proto"
	securityv1 "istio.io/client-go/pkg/apis/security/v1"
	corev1 "k8s.io/api/core/v1"
	"k8s.io/apimachinery/pkg/api/equality"
	apierrors "k8s.io/apimachinery/pkg/api/errors"
	"k8s.io/apimachinery/pkg/api/meta"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/apimachinery/pkg/runtime"
	ctrl "sigs.k8s.io/controller-runtime"
	"sigs.k8s.io/controller-runtime/pkg/builder"
	"sigs.k8s.io/controller-runtime/pkg/client"
	"sigs.k8s.io/controller-runtime/pkg/controller/controllerutil"
	"sigs.k8s.io/controller-runtime/pkg/predicate"

	meshv1alpha1 "github.com/enterprise-mesh/operator/api/v1alpha1"
)

const (
	conditionReady = "Ready"

	reasonReconciled   = "Reconciled"
	reasonInvalidSpec  = "InvalidSpec"
	reasonNameConflict = "NameConflict"
	reasonApplyFailed  = "ApplyFailed"

	// A foreign object is not watched, so a conflict is rechecked on a timer.
	conflictRecheck = time.Minute
)

// ServiceMeshReconciler turns each ServiceMesh into a service account, a
// PeerAuthentication and an AuthorizationPolicy.
type ServiceMeshReconciler struct {
	client.Client
	Scheme *runtime.Scheme
}

// generated is one Istio object that belongs to a ServiceMesh.
type generated struct {
	desired, current client.Object
	// same and copySpec act on current, comparing it with or taking desired's spec.
	same     func() bool
	copySpec func()
	exists   bool
}

// generatedObjects lists the Istio objects in the order they are applied. The
// AuthorizationPolicy comes first, so a refused one leaves the other unchanged.
func generatedObjects(sm *meshv1alpha1.ServiceMesh) []*generated {
	wantPA, havePA := DesiredPeerAuthentication(sm), &securityv1.PeerAuthentication{}
	wantAP, haveAP := DesiredAuthorizationPolicy(sm), &securityv1.AuthorizationPolicy{}
	return []*generated{
		{
			desired: wantAP, current: haveAP,
			same:     func() bool { return proto.Equal(&haveAP.Spec, &wantAP.Spec) },
			copySpec: func() { wantAP.Spec.DeepCopyInto(&haveAP.Spec) },
		},
		{
			desired: wantPA, current: havePA,
			same:     func() bool { return proto.Equal(&havePA.Spec, &wantPA.Spec) },
			copySpec: func() { wantPA.Spec.DeepCopyInto(&havePA.Spec) },
		},
	}
}

// Reconcile reports an invalid spec, an object the server refuses as invalid and
// a name conflict in the status. Other API errors are returned so they are
// retried, and a failed write is also reported in the status.
func (r *ServiceMeshReconciler) Reconcile(ctx context.Context, req ctrl.Request) (ctrl.Result, error) {
	sm := &meshv1alpha1.ServiceMesh{}
	if err := r.Get(ctx, req.NamespacedName, sm); err != nil {
		return ctrl.Result{}, client.IgnoreNotFound(err)
	}
	// Recreating objects now would hold up a foreground deletion.
	if !sm.DeletionTimestamp.IsZero() {
		return ctrl.Result{}, nil
	}

	if err := Validate(sm); err != nil {
		return ctrl.Result{}, r.setStatus(ctx, sm, reasonInvalidSpec, err.Error())
	}

	// Check every name before writing, so a conflict never leaves half the objects changed.
	objects := generatedObjects(sm)
	for _, o := range objects {
		err := r.Get(ctx, client.ObjectKeyFromObject(o.desired), o.current)
		switch {
		case apierrors.IsNotFound(err):
		case err != nil:
			return ctrl.Result{}, err
		case !metav1.IsControlledBy(o.current, sm):
			message := fmt.Sprintf("%T %q exists and was not created by this ServiceMesh", o.current, o.current.GetName())
			return ctrl.Result{RequeueAfter: conflictRecheck}, r.setStatus(ctx, sm, reasonNameConflict, message)
		default:
			o.exists = true
		}
	}

	if err := r.ensureServiceAccount(ctx, sm); err != nil {
		return ctrl.Result{}, r.applyFailed(ctx, sm, err)
	}
	for _, o := range objects {
		err := r.apply(ctx, sm, o)
		// Retrying cannot help: Istio's webhook refuses with BadRequest, the schema with Invalid.
		if apierrors.IsInvalid(err) || apierrors.IsBadRequest(err) {
			return ctrl.Result{}, r.setStatus(ctx, sm, reasonInvalidSpec, err.Error())
		}
		if err != nil {
			return ctrl.Result{}, r.applyFailed(ctx, sm, err)
		}
	}

	return ctrl.Result{}, r.setStatus(ctx, sm, reasonReconciled, "security rules are in place")
}

// applyFailed reports a failed write, so the status does not stay Ready, and
// returns the error for retry. Conflicts are ordinary races and only retried.
func (r *ServiceMeshReconciler) applyFailed(ctx context.Context, sm *meshv1alpha1.ServiceMesh, err error) error {
	if apierrors.IsConflict(err) || apierrors.IsAlreadyExists(err) {
		return err
	}
	return errors.Join(err, r.setStatus(ctx, sm, reasonApplyFailed, err.Error()))
}

// ensureServiceAccount creates the account if it is missing. It gets no owner,
// because running pods may still depend on it after the ServiceMesh is gone.
func (r *ServiceMeshReconciler) ensureServiceAccount(ctx context.Context, sm *meshv1alpha1.ServiceMesh) error {
	key := client.ObjectKey{Namespace: sm.Namespace, Name: sm.Spec.ServiceAccount}
	err := r.Get(ctx, key, &corev1.ServiceAccount{})
	if !apierrors.IsNotFound(err) {
		return err
	}
	sa := &corev1.ServiceAccount{ObjectMeta: metav1.ObjectMeta{Namespace: key.Namespace, Name: key.Name}}
	return client.IgnoreAlreadyExists(r.Create(ctx, sa))
}

func (r *ServiceMeshReconciler) apply(ctx context.Context, sm *meshv1alpha1.ServiceMesh, o *generated) error {
	if !o.exists {
		if err := controllerutil.SetControllerReference(sm, o.desired, r.Scheme); err != nil {
			return err
		}
		return r.Create(ctx, o.desired)
	}
	labels, annotations := o.current.GetLabels(), o.current.GetAnnotations()
	tampered := hasIstioKey(labels) || hasIstioKey(annotations)
	if o.same() && !tampered {
		return nil
	}
	maps.DeleteFunc(labels, isIstioKey)
	maps.DeleteFunc(annotations, isIstioKey)
	o.copySpec()
	return r.Update(ctx, o.current)
}

// isIstioKey reports whether a label or annotation is in an istio.io domain.
// Istio reads these, and some switch a rule off (istio.io/dry-run) or detach it
// from the control plane (istio.io/rev).
func isIstioKey(key, _ string) bool {
	domain, _, found := strings.Cut(key, "/")
	return found && (domain == "istio.io" || strings.HasSuffix(domain, ".istio.io"))
}

func hasIstioKey(m map[string]string) bool {
	for key, value := range m {
		if isIstioKey(key, value) {
			return true
		}
	}
	return false
}

// setStatus records the outcome, writing only if the status differs.
func (r *ServiceMeshReconciler) setStatus(ctx context.Context, sm *meshv1alpha1.ServiceMesh, reason, message string) error {
	phase, status := "Error", metav1.ConditionFalse
	if reason == reasonReconciled {
		phase, status = "Ready", metav1.ConditionTrue
	}

	before := sm.Status.DeepCopy()
	sm.Status.Phase = phase
	sm.Status.ObservedGeneration = sm.Generation
	meta.SetStatusCondition(&sm.Status.Conditions, metav1.Condition{
		Type:               conditionReady,
		Status:             status,
		Reason:             reason,
		Message:            message,
		ObservedGeneration: sm.Generation,
	})
	if equality.Semantic.DeepEqual(before, &sm.Status) {
		return nil
	}
	return r.Status().Update(ctx, sm)
}

// SetupWithManager watches ServiceMesh specs and the Istio objects they own,
// so edits and deletions of those objects are corrected.
func (r *ServiceMeshReconciler) SetupWithManager(mgr ctrl.Manager) error {
	return ctrl.NewControllerManagedBy(mgr).
		For(&meshv1alpha1.ServiceMesh{}, builder.WithPredicates(predicate.GenerationChangedPredicate{})).
		Owns(&securityv1.PeerAuthentication{}).
		Owns(&securityv1.AuthorizationPolicy{}).
		Complete(r)
}
