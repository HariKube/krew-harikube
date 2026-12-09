KIND_CLUSTER_NAME ?= harikube-e2e
CERT_MANAGER_VERSION ?= v1.16.3
MIDDLEWARE_IMAGE ?= quay.io/harikube/harikube:dev-v0.16.4-1
MIDDLEWARE_CONTAINER ?= harikube-middleware-e2e
INSTALL_TEST_IMAGE ?= jetpackio/devbox:latest

.DEFAULT_GOAL := help

.PHONY: help build vet fmt-check unit lint validate test-e2e test-install clean _kind-create _kind-delete _cert-manager-install _cert-manager-uninstall _middleware-start _middleware-stop

help: ## Show this help message
	@grep -E '^[a-zA-Z][a-zA-Z0-9-]*:.*?## ' $(MAKEFILE_LIST) | awk 'BEGIN {FS = ":.*?## "}; {printf "  \033[36m%-14s\033[0m %s\n", $$1, $$2}'

build: ## Build the plugin binary to bin/kubectl-harikube
	mkdir -p bin
	go build -o bin/kubectl-harikube .

vet: ## Run go vet on all packages
	go vet ./...

fmt-check: ## Fail if any Go file is not gofmt-formatted (prints offending files)
	@out=$$(gofmt -l .); \
	if [ -n "$$out" ]; then \
		echo "The following files are not gofmt-formatted:"; \
		echo "$$out"; \
		exit 1; \
	fi

unit: ## Run unit tests with race detector (E2E tests skipped via HARIKUBE_E2E_SKIP=1)
	HARIKUBE_E2E_SKIP=1 go test ./... -race -count=1

lint: ## Run golangci-lint (provided by devbox)
	golangci-lint run ./...

validate: build vet fmt-check unit lint ## Run all validation: build, vet, fmt-check, unit, lint

# Internal building blocks (not shown in help); callable directly for partial runs.
_kind-create:
	kind create cluster --name $(KIND_CLUSTER_NAME) --config test/e2e/kind/config.yaml --wait 300s

_kind-delete:
	kind delete cluster --name $(KIND_CLUSTER_NAME)

_cert-manager-install:
	kubectl apply -f https://github.com/cert-manager/cert-manager/releases/download/$(CERT_MANAGER_VERSION)/cert-manager.yaml
	kubectl -n cert-manager wait --for=condition=Available deployment/cert-manager deployment/cert-manager-webhook deployment/cert-manager-cainjector --timeout=300s

_cert-manager-uninstall:
	kubectl delete -f https://github.com/cert-manager/cert-manager/releases/download/$(CERT_MANAGER_VERSION)/cert-manager.yaml --ignore-not-found

_middleware-start:
	-docker rm -f $(MIDDLEWARE_CONTAINER)
	docker run -d --name $(MIDDLEWARE_CONTAINER) --net=host $(MIDDLEWARE_IMAGE) --metrics-bind-address=0 --listen-address=0.0.0.0:23691 '--endpoint=sqlite:///db/main.db?_journal_mode=WAL&_busy_timeout=30000&_synchronous=NORMAL&_txlock=immediate&_stmt_cache_size=20&cache=shared'

_middleware-stop:
	-docker rm -f $(MIDDLEWARE_CONTAINER)

# HARIKUBE_E2E_SKIP_CLUSTER=1 reuses an existing cluster/middleware: no create, no teardown.
ifeq ($(HARIKUBE_E2E_SKIP_CLUSTER),1)
E2E_SETUP :=
E2E_TEARDOWN := true
else
E2E_SETUP := _middleware-start _kind-create _cert-manager-install
E2E_TEARDOWN := $(MAKE) _kind-delete _middleware-stop
endif

test-e2e: $(E2E_SETUP) ## Run the full e2e flow: middleware + kind + cert-manager, tests, then teardown (HARIKUBE_E2E_SKIP_CLUSTER=1 reuses existing)
	@KIND_SKIP_CREATE=1 go test ./test/e2e/... -v -count=1 -timeout 15m; rc=$$?; \
	$(E2E_TEARDOWN); \
	exit $$rc

test-install: ## Validate the README curl-install method inside a Docker container
	docker run --rm -v $(CURDIR):/src -w /src -e REPO -e VERSION $(INSTALL_TEST_IMAGE) bash -c 'command -v curl >/dev/null 2>&1 || command -v wget >/dev/null 2>&1 || { command -v apt-get >/dev/null 2>&1 && apt-get update -qq && apt-get install -y -qq curl ca-certificates >/dev/null; }; bash test/install/validate-install.sh'

clean: ## Remove the bin/ directory
	rm -rf bin
