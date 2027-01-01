# Enterprise Service Mesh Platform Makefile

.PHONY: help install validate deploy clean test local-tools local-cluster local-down operator-deploy operator-logs

# Variables
CLUSTER_NAME ?= mesh-cluster
REGION ?= us-west-2
ENVIRONMENT ?= prod
NAMESPACE ?= default

help: ## Display this help message
	@echo "Enterprise Service Mesh Platform"
	@echo "================================"
	@awk 'BEGIN {FS = ":.*##"; printf "\nUsage:\n  make \033[36m<target>\033[0m\n"} /^[a-zA-Z_-]+:.*?##/ { printf "  \033[36m%-15s\033[0m %s\n", $$1, $$2 } /^##@/ { printf "\n\033[1m%s\033[0m\n", substr($$0, 5) } ' $(MAKEFILE_LIST)

##@ Infrastructure

eks-deploy: ## Deploy EKS clusters
	@echo "🚀 Deploying EKS cluster: $(CLUSTER_NAME)"
	cd infra/eks && eksctl create cluster -f cluster.yaml --name $(CLUSTER_NAME) --region $(REGION)

eks-destroy: ## Destroy EKS clusters
	@echo "🗑️  Destroying EKS cluster: $(CLUSTER_NAME)"
	cd infra/eks && eksctl delete cluster --name $(CLUSTER_NAME) --region $(REGION)

terraform-init: ## Initialize Terraform
	cd infra/eks && terraform init

terraform-plan: ## Plan Terraform deployment
	cd infra/eks && terraform plan

terraform-apply: ## Apply Terraform configuration
	cd infra/eks && terraform apply -auto-approve

##@ Local cluster

local-tools: ## Download the pinned kind and Istio into .local/
	./scripts/local.sh tools

local-cluster: ## Create the local kind cluster
	./scripts/local.sh cluster

local-down: ## Delete the local kind cluster
	./scripts/local.sh down

##@ Service Mesh

istio-install: ## Install Istio service mesh
	@echo "🕸️  Installing Istio on $(CLUSTER_NAME)"
	./infra/istio/install.sh $(CLUSTER_NAME) $(ENVIRONMENT)

istio-uninstall: ## Uninstall Istio service mesh
	@echo "🗑️  Uninstalling Istio"
	./scripts/with-cluster istioctl uninstall --purge -y
	./scripts/with-cluster kubectl delete namespace istio-system

policies-apply: ## Apply security policies
	@echo "🔒 Applying security policies"
	kubectl apply -f policies/default-deny.yaml
	kubectl apply -f policies/service-policies.yaml
	kubectl apply -f policies/opa-policies.yaml

policies-validate: ## Validate security policies
	@echo "✅ Validating security policies"
	find policies/ -name "*.yaml" -exec istioctl analyze -f {} \;

##@ Operator

CONTROLLER_GEN = go run sigs.k8s.io/controller-tools/cmd/controller-gen@v0.23.0

operator-generate: ## Generate the operator's deepcopy code and CRD
	@echo "⚙️  Generating operator code"
	mkdir -p services/mesh-operator/deploy
	cd services/mesh-operator && $(CONTROLLER_GEN) object paths=./api/...
	cd services/mesh-operator && $(CONTROLLER_GEN) crd paths=./api/... output:crd:stdout > deploy/crd.yaml

operator-build: ## Build mesh operator
	@echo "🔨 Building mesh operator"
	cd services/mesh-operator && go build -o bin/manager .

operator-deploy: ## Deploy mesh operator
	@echo "🚀 Deploying mesh operator"
	./scripts/with-cluster kubectl apply -f services/mesh-operator/deploy/namespace.yaml
	./scripts/with-cluster kubectl apply -f services/mesh-operator/deploy/
	./scripts/with-cluster kubectl -n mesh-system rollout status deployment/mesh-operator --timeout=120s

operator-logs: ## View operator logs
	./scripts/with-cluster kubectl logs -n mesh-system deployment/mesh-operator -f

##@ Observability

tracing-deploy: ## Deploy distributed tracing
	@echo "🔍 Deploying Jaeger tracing"
	kubectl apply -f services/tracing/jaeger-deployment.yaml
	kubectl apply -f services/tracing/telemetry-config.yaml

monitoring-deploy: ## Deploy monitoring stack
	@echo "📊 Deploying monitoring stack"
	kubectl apply -f https://raw.githubusercontent.com/istio/istio/release-1.20/samples/addons/prometheus.yaml
	kubectl apply -f https://raw.githubusercontent.com/istio/istio/release-1.20/samples/addons/grafana.yaml
	kubectl apply -f https://raw.githubusercontent.com/istio/istio/release-1.20/samples/addons/kiali.yaml

##@ Validation

validate-all: ## Validate entire mesh configuration
	@echo "🔍 Validating mesh configuration"
	./scripts/meshctl validate --all

validate-namespace: ## Validate specific namespace
	@echo "🔍 Validating namespace: $(NAMESPACE)"
	./scripts/meshctl validate --namespace $(NAMESPACE)

security-audit: ## Perform security audit
	@echo "🔐 Performing security audit"
	./scripts/meshctl security audit --namespace $(NAMESPACE)

##@ Service Management

service-register: ## Register a new service (requires SERVICE_NAME)
	@if [ -z "$(SERVICE_NAME)" ]; then echo "❌ SERVICE_NAME is required"; exit 1; fi
	@echo "📝 Registering service: $(SERVICE_NAME)"
	./scripts/meshctl register --service $(SERVICE_NAME) --namespace $(NAMESPACE)

service-status: ## Check service mesh status
	@echo "📊 Checking mesh status"
	./scripts/meshctl status

##@ CI/CD

deploy-canary: ## Deploy canary version (requires SERVICE_NAME, VERSION)
	@if [ -z "$(SERVICE_NAME)" ] || [ -z "$(VERSION)" ]; then echo "❌ SERVICE_NAME and VERSION are required"; exit 1; fi
	@echo "🐤 Deploying canary: $(SERVICE_NAME):$(VERSION)"
	./scripts/deploy-pipeline.yaml canary-deploy $(SERVICE_NAME) $(NAMESPACE) $(VERSION) 10

rollback: ## Rollback service (requires SERVICE_NAME)
	@if [ -z "$(SERVICE_NAME)" ]; then echo "❌ SERVICE_NAME is required"; exit 1; fi
	@echo "🔄 Rolling back: $(SERVICE_NAME)"
	./scripts/deploy-pipeline.yaml rollback $(SERVICE_NAME) $(NAMESPACE)

##@ Development

test: local-tools ## Run tests
	@echo "🧪 Running tests"
	tests/unit/run.sh
	cd services/mesh-operator && go test ./...

lint: ## Run linting
	@echo "🔍 Running linters"
	cd services/mesh-operator && golangci-lint run

fmt: ## Format code
	@echo "🎨 Formatting code"
	cd services/mesh-operator && go fmt ./...

##@ Utilities

clean: ## Clean up resources
	@echo "🧹 Cleaning up"
	kubectl delete -f policies/ --ignore-not-found=true
	kubectl delete -f services/tracing/ --ignore-not-found=true

port-forward-jaeger: ## Port forward to Jaeger UI
	@echo "🔍 Port forwarding to Jaeger (http://localhost:16686)"
	kubectl port-forward -n istio-system svc/jaeger-query 16686:16686

port-forward-grafana: ## Port forward to Grafana
	@echo "📊 Port forwarding to Grafana (http://localhost:3000)"
	kubectl port-forward -n istio-system svc/grafana 3000:3000

port-forward-kiali: ## Port forward to Kiali
	@echo "🕸️  Port forwarding to Kiali (http://localhost:20001)"
	kubectl port-forward -n istio-system svc/kiali 20001:20001

##@ Full Deployment

deploy-all: eks-deploy istio-install policies-apply operator-deploy tracing-deploy monitoring-deploy ## Deploy complete platform
	@echo "🎉 Enterprise Service Mesh Platform deployed successfully!"
	@echo ""
	@echo "Next steps:"
	@echo "  1. Register your services: make service-register SERVICE_NAME=myapp"
	@echo "  2. Validate configuration: make validate-all"
	@echo "  3. Access dashboards:"
	@echo "     - Jaeger: make port-forward-jaeger"
	@echo "     - Grafana: make port-forward-grafana"
	@echo "     - Kiali: make port-forward-kiali"

destroy-all: istio-uninstall eks-destroy ## Destroy complete platform
	@echo "💥 Enterprise Service Mesh Platform destroyed"