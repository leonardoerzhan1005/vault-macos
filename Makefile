# Vault build entry points — same commands on CI, Remote Control and your Mac.
SHELL       := /bin/bash
SCHEME      ?= Vault
DERIVED     ?= build/DerivedData
# CI passes SIGN="CODE_SIGNING_ALLOWED=NO"; on your Mac leave it empty to sign with DEVELOPMENT_TEAM.
SIGN        ?=

.PHONY: gen build test core-test it run clean

gen:
	xcodegen generate --quiet

build: gen
	@mkdir -p build
	xcodebuild -project Vault.xcodeproj -scheme $(SCHEME) -configuration Debug \
	  -destination 'platform=macOS' -derivedDataPath $(DERIVED) $(SIGN) build \
	  > build/xcodebuild.log 2>&1; status=$$?; \
	  grep -E '(error|warning): ' build/xcodebuild.log | sort -u | head -200; \
	  tail -3 build/xcodebuild.log; exit $$status

core-test:
	cd Packages/VaultCore && swift test

test: core-test

it:
	docker compose -f IntegrationTests/docker-compose.yml up -d
	for i in $$(seq 1 60); do nc -z 127.0.0.1 2222 && break; sleep 1; done; sleep 2
	cd Packages/VaultCore && VAULT_IT=1 swift test; status=$$?; \
	  cd ../.. && docker compose -f IntegrationTests/docker-compose.yml down; exit $$status

run: build
	open $(DERIVED)/Build/Products/Debug/Vault.app

clean:
	rm -rf build Vault.xcodeproj
