.PHONY: compile test test-locked test-local test-eunit test-ct test-dialyzer \
        test-live test-live-local docs local-docs prepare-build verify-release-lock \
        lint-secrets lint-secrets-history lint-secrets-tree lint-secrets-staged \
        lint-rebar3-attestation lint-rebar3-pin require-live-key

ROOT_DIR := $(abspath $(dir $(lastword $(MAKEFILE_LIST))))
REBAR3 ?= rebar3
export HOST_UID ?= $(shell id -u)
export HOST_GID ?= $(shell id -g)
COMPOSE_LOCKED ?= docker compose -f docker-compose.test.yml -f docker-compose.locked.yml
export REBAR3_VERSION ?= 3.28.0
REBAR3_URL = https://github.com/erlang/rebar3/releases/download/$(REBAR3_VERSION)/rebar3
GITLEAKS_IMAGE ?= ghcr.io/gitleaks/gitleaks:v8.30.1@sha256:c00b6bd0aeb3071cbcb79009cb16a60dd9e0a7c60e2be9ab65d25e6bc8abbb7f
GITLEAKS_SOURCE ?= .
GITLEAKS_FLAGS ?=
GITLEAKS_TREE_FLAGS ?=

compile:
	$(REBAR3) compile

test: test-locked

test-locked: LOCKED_COMMAND := make test-local local-docs
docs: LOCKED_COMMAND := make local-docs
test-live: LOCKED_COMMAND := make test-live-local
test-live: LOCKED_ENV := -e TYPESAFE_API_KEY
test-live: require-live-key

require-live-key:
	@test -n "$$TYPESAFE_API_KEY" || { echo "Set TYPESAFE_API_KEY to run the live suite." >&2; exit 1; }

verify-release-lock:
	@test -s rebar.lock || { echo "ERROR: rebar.lock is required for a locked build." >&2; exit 1; }

prepare-build:
	@mkdir -p _build
	@test -w _build || { echo "ERROR: the host _build directory is not writable." >&2; exit 1; }

test-locked docs test-live: verify-release-lock prepare-build
	@set -eu; \
	work="$$(mktemp -d "$${TMPDIR:-/tmp}/erl-jev-locked-XXXXXXXX")"; \
	project="$$(basename "$$work" | tr '[:upper:]' '[:lower:]')"; \
	trap 'status=$$?; $(COMPOSE_LOCKED) -p "$$project" down --volumes --rmi local || status=1; rmdir "$$work" || status=1; exit $$status' EXIT; \
	$(COMPOSE_LOCKED) -p "$$project" run --rm --build -T $(LOCKED_ENV) test $(LOCKED_COMMAND)

test-local:
	$(MAKE) test-eunit
	$(MAKE) test-ct
	$(MAKE) test-dialyzer
	$(REBAR3) cover

test-eunit:
	ERL_JEV_LIVE=0 $(REBAR3) eunit

test-ct:
	$(REBAR3) ct --dir test

test-dialyzer:
	$(REBAR3) dialyzer

test-live-local: require-live-key
	ERL_JEV_LIVE=1 $(REBAR3) eunit --module=erl_jev_live_tests

local-docs:
	$(REBAR3) ex_doc
	test -s doc/index.html
	test -s doc/api-reference.html

lint-secrets: lint-secrets-history lint-secrets-tree

lint-secrets-history lint-secrets-tree:
	docker run --rm \
		--user "$$(id -u):$$(id -g)" \
		--network none \
		--read-only \
		--cap-drop=ALL \
		--tmpfs /tmp:rw,noexec,nosuid,size=16m \
		-v "$(ROOT_DIR):/repo:ro" \
		-w /repo \
		$(GITLEAKS_IMAGE) $(GITLEAKS_SCAN) $(GITLEAKS_SOURCE) $(GITLEAKS_SCAN_FLAGS) --redact --no-banner --verbose

lint-secrets-history: GITLEAKS_SCAN := git
lint-secrets-history: GITLEAKS_SCAN_FLAGS = $(GITLEAKS_FLAGS)
lint-secrets-tree: GITLEAKS_SCAN := dir
lint-secrets-tree: GITLEAKS_SCAN_FLAGS = $(GITLEAKS_TREE_FLAGS)

lint-secrets-staged: GITLEAKS_FLAGS := --pre-commit --staged
lint-secrets-staged: lint-secrets-history

lint-rebar3-pin:
	@set -eu; \
	pinned_version="$$(sed -n 's/^ARG REBAR3_VERSION=//p' Dockerfile.test)"; \
	pinned_sha256="$$(sed -n 's/^ARG REBAR3_SHA256=//p' Dockerfile.test)"; \
	attested_sha256="$${ATTESTED_REBAR3_SHA256:-}"; \
	if [ "$$pinned_version" != "$$REBAR3_VERSION" ] || \
		! printf '%s\n' "$$attested_sha256" | grep -Eq '^[0-9a-f]{64}$$' || \
		[ "$$pinned_sha256" != "$$attested_sha256" ]; then \
		echo "ERROR: Dockerfile.test rebar3 pin differs from the attested release." >&2; \
		exit 1; \
	fi; \
	printf 'Verified Dockerfile.test rebar3 %s (%s)\n' "$$pinned_version" "$$pinned_sha256"

lint-rebar3-attestation:
	@set -e; \
	tmp="$$(mktemp -d)"; \
	trap 'rm -rf "$$tmp"' EXIT; \
	curl -fsSL "$(REBAR3_URL)" -o "$$tmp/rebar3"; \
	gh attestation verify "$$tmp/rebar3" \
		--repo erlang/rebar3 \
		--signer-workflow erlang/rebar3/.github/workflows/publish.yml \
		--deny-self-hosted-runners; \
	digest="$$(sha256sum "$$tmp/rebar3")"; \
	$(MAKE) lint-rebar3-pin ATTESTED_REBAR3_SHA256="$${digest%% *}"

