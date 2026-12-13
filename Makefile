SWIFT_FLAGS ?= --jobs 4 --build-system native
PYTHON ?= python3
PROFILE ?= demo
EVIDENCE ?= .evidence/$(PROFILE)
BIN = $(shell swift build $(SWIFT_FLAGS) --show-bin-path)
APP = dist/Click Craft.app/Contents/MacOS/ClickCraft

.PHONY: bootstrap doctor build test demo bench acceptance verify docs release backend-test scheduler-bench package negative

bootstrap: doctor

doctor:
	swift --version
	$(PYTHON) --version
	uname -srm

build:
	swift build $(SWIFT_FLAGS)

test: build
	"$(BIN)/CraftChecks"
	$(PYTHON) -m compileall -q tools

package:
	swift build -c release $(SWIFT_FLAGS) $(if $(filter Linux,$(shell uname -s)),--static-swift-stdlib)
	tools/package.sh "$$(swift build -c release $(SWIFT_FLAGS) --show-bin-path)"

demo: package
	$(PYTHON) tools/campaign.py --app "$(APP)" --profile demo --output "$(EVIDENCE)"
	$(PYTHON) tools/verify.py "$(EVIDENCE)" --source "$$(git rev-parse HEAD)"

backend-test: demo

acceptance: package
	$(PYTHON) tools/campaign.py --app "$(APP)" --profile "$(PROFILE)" --output "$(EVIDENCE)"
	$(PYTHON) tools/verify.py "$(EVIDENCE)" --source "$$(git rev-parse HEAD)"

verify:
	$(PYTHON) tools/verify.py "$(EVIDENCE)" --source "$$(git rev-parse HEAD)"

negative:
	$(PYTHON) tools/negative.py "$(EVIDENCE)" --source "$$(git rev-parse HEAD)"

bench: scheduler-bench

scheduler-bench:
	swift build -c release $(SWIFT_FLAGS) --product click-craft
	$(PYTHON) tools/bench.py "$$(swift build -c release $(SWIFT_FLAGS) --show-bin-path)/click-craft"

docs:
	$(PYTHON) tools/docs.py --check

release:
	tools/stage-release.sh "$(TAG)"
