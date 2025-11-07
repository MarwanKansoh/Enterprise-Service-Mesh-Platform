package controllers

import (
	"context"
	"fmt"
	"time"

	"github.com/go-logr/logr"
	corev1 "k8s.io/api/core/v1"
	"k8s.io/apimachinery/pkg/api/errors"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/apimachinery/pkg/runtime"
	ctrl "sigs.k8s.io/controller-runtime"
	"sigs.k8s.io/controller-runtime/pkg/client"
	"sigs.k8s.io/controller-runtime/pkg/controller/controllerutil"

	meshv1alpha1 "github.com/enterprise-mesh/operator/api/v1alpha1"
)

type ServiceMeshReconciler struct {
	client.Client
	Scheme *runtime.Scheme
	Log    logr.Logger
}

func (r *ServiceMeshReconciler) Reconcile(ctx context.Context, req ctrl.Request) (ctrl.Result, error) {
	log := r.Log.WithValues("servicemesh", req.NamespacedName)

	var serviceMesh meshv1alpha1.ServiceMesh
	if err := r.Get(ctx, req.NamespacedName, &serviceMesh); err != nil {
		if errors.IsNotFound(err) {
			return ctrl.Result{}, nil
		}
		return ctrl.Result{}, err
	}

	if err := r.ensureServiceAccount(ctx, &serviceMesh); err != nil {
		log.Error(err, "Failed to ensure service account")
		return ctrl.Result{RequeueAfter: time.Minute}, err
	}

	serviceMesh.Status.Phase = "Ready"
	serviceMesh.Status.LastUpdated = metav1.Now()
	if err := r.Status().Update(ctx, &serviceMesh); err != nil {
		return ctrl.Result{}, err
	}

	log.Info("ServiceMesh reconciled successfully")
	return ctrl.Result{RequeueAfter: time.Hour}, nil
}

func (r *ServiceMeshReconciler) ensureServiceAccount(ctx context.Context, sm *meshv1alpha1.ServiceMesh) error {
	sa := &corev1.ServiceAccount{
		ObjectMeta: metav1.ObjectMeta{
			Name:      sm.Spec.ServiceAccount,
			Namespace: sm.Namespace,
		},
	}

	if err := controllerutil.SetControllerReference(sm, sa, r.Scheme); err != nil {
		return err
	}

	return r.Client.Create(ctx, sa)
}

func (r *ServiceMeshReconciler) SetupWithManager(mgr ctrl.Manager) error {
	return ctrl.NewControllerManagedBy(mgr).
		For(&meshv1alpha1.ServiceMesh{}).
		Owns(&corev1.ServiceAccount{}).
		Complete(r)
}