# Keep this file short. Every target is a plain command you could type yourself.

SHELL_SCRIPTS := $(shell find . -name '*.sh' -not -path './data/*')

.PHONY: check shellcheck go-check build images

check: shellcheck go-check

shellcheck:
	shellcheck -S warning $(SHELL_SCRIPTS)

# Runs once go.mod exists. Fails if anything outside the standard library is required.
go-check:
	@if [ -f go.mod ]; then \
		test -z "$$(gofmt -l .)" || { gofmt -l .; exit 1; }; \
		go vet ./... || exit 1; \
		go test ./... || exit 1; \
		if grep -q '^require' go.mod; then echo 'go.mod: dependencies need a decision record'; exit 1; fi; \
	else echo 'go-check: no go.mod yet, skipped'; fi

build:
	go build -o bin/rawrr ./cmd/rawrr

# make images                      all images
# make images IMAGES="arch forwarder" OPENCODE_VERSION=2.2.6
IMAGES ?= forwarder arch ubuntu fedora
OPENCODE_VERSION ?=
images:
	for name in $(IMAGES); do \
		podman build --pull=newer $(if $(OPENCODE_VERSION),--build-arg OPENCODE_VERSION=$(OPENCODE_VERSION)) \
			-t localhost/rawrr/$$name:latest -f images/$$name/Containerfile images || exit 1; \
	done
