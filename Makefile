SHELL := /bin/bash

IMAGE ?= launch-build-agent-azure:local
PLATFORM ?= linux/amd64
BATS ?= bats
CONTAINER_STRUCTURE_TEST_IMAGE ?= gcr.io/gcp-runtimes/container-structure-test:latest

.PHONY: build test structure-test check

build:
	docker buildx build --platform "$(PLATFORM)" --load --tag "$(IMAGE)" .

test:
	$(BATS) tests/start.sh.bats

structure-test: build
	docker run --rm \
		-v /var/run/docker.sock:/var/run/docker.sock \
		-v "$(CURDIR):/workspace:ro" \
		"$(CONTAINER_STRUCTURE_TEST_IMAGE)" \
		test --image "$(IMAGE)" --config /workspace/tests/container-structure-test.yaml

check: test structure-test
