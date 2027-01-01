# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

# Shortcuts for the build and test scripts. Each target runs the script
# the documentation names, so the scripts stay the source of truth.
# Run `make help` for the list.

EGCL := target/release/egcl
ANDROID_BIN := target/aarch64-linux-android/release
CLJ_SOURCES := languages/core.lisp $(wildcard languages/clojure/*.lisp)
SCM_SOURCES := languages/scheme/unicode.sexp languages/core.lisp $(wildcard languages/scheme/*.lisp languages/scheme/*.scm languages/scheme/srfi/*.sld)
IMAGE := build/compiler.cold
SOURCES := $(shell find abi compiler lisp runtime/src -type f \( -name "*.lisp" -o -name "*.rs" -o -name "*.S" \)) \
           abi/schema.sexp compiler/bootstrap/build-cold.sh Cargo.toml Cargo.lock runtime/Cargo.toml runtime/build.rs

.DEFAULT_GOAL := build
.PHONY: build release profile repl test test-library test-ansi test-ansi-combined test-bootstrap test-cold test-selfhost \
        test-preview test-golden test-asdf test-ffi test-sockets test-threads test-ports test-all lint packages s390x packages-s390x aarch64 packages-aarch64 android-runtime ppc64le packages-ppc64le android packages-android clean help

$(EGCL): $(SOURCES)
	compiler/bootstrap/build-cold.sh --bundle

# Building $(EGCL) also writes the image, but test-cold builds $(EGCL) alone.
$(IMAGE): | $(EGCL)
	test -f $@ || compiler/bootstrap/build-cold.sh --bundle

ifneq ($(filter Linux Darwin,$(shell uname -s)),)
EGCLCTL := target/release/egclctl
$(EGCLCTL): | $(EGCL)
	cargo build --release --locked --offline --bin egclctl
endif

build: $(EGCL) $(EGCLCTL) ## Build egcl with ASDF and UIOP, plus egclctl on Linux and macOS

.PHONY: lisps test-lisps test-lisps-standalone
lisps: $(EGCL) egscm egclj ## Build the three standalone Lisps

test-lisps: lisps ## Run the three Lisp suites with pinned Chibi and Clojure references
	python3 tests/languages/accept.py
	python3 tests/languages/t2-indirect-calls.py

test-lisps-standalone: lisps ## Check each Lisp with no other executables or tools on PATH
	python3 tests/languages/compiler.py
	python3 tests/languages/standalone.py

.PHONY: test-language-recovery test-language-words test-language-debugger
test-language-debugger: egscm egclj ## Stop in Scheme and Clojure functions with GDB (needs GDB and ptrace)
	python3 tests/languages/debugger.py

test-language-words: $(EGCL) egscm egclj ## Compare three standalone UTF-8 word counters with Python
	python3 tests/languages/words.py

test-language-recovery: egscm egclj ## Check automatic T1 to T2 promotion and fallback in all three Lisps
	python3 tests/languages/recovery.py

.PHONY: egclj test-egclj test-egclj-suite test-egclj-compatibility
egclj: target/release/egclj ## Build the standalone Clojure executable

target/release/egclj: $(EGCL) $(CLJ_SOURCES)
	EGCL_SAVE_LANGUAGE=1 $(EGCL) --no-init --load languages/clojure/build.lisp

test-egclj-suite: egclj ## Check pinned cross-dialect Clojure tests
	python3 tests/languages/clojure-suite.py --table build/clojure/suite.tsv

test-egclj-compatibility: egclj ## Verify the Clojure API inventory and required portable tests
	python3 tests/languages/clojure-coverage.py --evergreen-only --out build/clojure
	python3 tests/languages/clojure-set.py --upstream
	$(MAKE) test-egclj-suite

test-egclj: egclj ## Run standalone Clojure checks
	python3 tests/languages/clojure.py
	python3 tests/languages/clojure-cli.py
	python3 tests/languages/clojure-reader.py
	python3 tests/languages/clojure-edn.py
	python3 tests/languages/clojure-loops.py
	python3 tests/languages/clojure-vectors.py
	python3 tests/languages/clojure-maps.py
	python3 tests/languages/clojure-ordered.py
	python3 tests/languages/clojure-transients.py
	python3 tests/languages/clojure-arrays.py
	python3 tests/languages/clojure-set.py
	python3 tests/languages/clojure-data.py
	python3 tests/languages/clojure-walk.py
	python3 tests/languages/clojure-zip.py
	python3 tests/languages/clojure-lists.py
	python3 tests/languages/clojure-functions.py
	python3 tests/languages/clojure-numbers.py
	python3 tests/languages/clojure-sequences.py
	python3 tests/languages/clojure-transducers.py
	python3 tests/languages/clojure-text.py
	python3 tests/languages/clojure-net.py
	python3 tests/languages/clojure-macros.py
	python3 tests/languages/clojure-exceptions.py
	python3 tests/languages/clojure-bindings.py
	python3 tests/languages/clojure-metadata.py
	python3 tests/languages/clojure-callables.py
	python3 tests/languages/clojure-records.py
	python3 tests/languages/clojure-namespaces.py
	python3 tests/languages/clojure-concurrency.py
	python3 tests/languages/clojure-agents.py

.PHONY: egscm test-egscm test-egscm-trampoline test-r7rs test-scheme-packages
egscm: target/release/egscm ## Build the standalone Scheme executable

target/release/egscm: $(EGCL) $(SCM_SOURCES)
	EGCL_SAVE_LANGUAGE=1 $(EGCL) --no-init --load languages/scheme/build.lisp

# The shipped build compiles Scheme calls as native calls and copies a
# continuation's frames to enter it again. The trampolined variant it
# replaced returns every call to a dispatch loop. It is kept for
# comparison, and for the checks of its own loop and depth diagnostics.
target/release/egscm-trampoline: $(EGCL) $(SCM_SOURCES)
	EGSCM_DIRECT=0 EGSCM_OUTPUT=$@ EGCL_SAVE_LANGUAGE=1 $(EGCL) --no-init --load languages/scheme/build.lisp

test-egscm-trampoline: egscm target/release/egscm-trampoline ## Compare the shipped Scheme build with the trampolined one
	python3 tests/languages/scheme-direct.py
	EGSCM=target/release/egscm-trampoline python3 tests/languages/continuations.py
	EGSCM=target/release/egscm-trampoline EGSCM_TIERS=auto python3 tests/languages/scheme-reentry.py
	EGSCM=target/release/egscm-trampoline python3 tests/languages/scheme-pairs.py
	EGSCM=target/release/egscm-trampoline python3 tests/languages/scheme-helpers.py
	EGSCM=target/release/egscm-trampoline python3 tests/languages/scheme-vector-loops.py
	EGSCM=target/release/egscm-trampoline python3 tests/languages/scheme-floating.py
	EGSCM=target/release/egscm-trampoline python3 tests/languages/scheme-loop-tier.py
	EGSCM=target/release/egscm-trampoline python3 tests/languages/scheme-lazy.py
	EGSCM=target/release/egscm-trampoline python3 tests/languages/scheme-tail.py

test-egscm: egscm ## Run Scheme reader and standalone application checks
	$(EGCL) --no-init --load tests/languages/scheme-reader.lisp
	$(EGCL) --no-init --load tests/languages/scheme-rules.lisp
	python3 tests/languages/scheme.py
	python3 tests/languages/scheme-terminal.py
	python3 tests/languages/scheme-cycles.py
	python3 tests/languages/scheme-macros.py
	python3 tests/languages/scheme-forward.py
	python3 tests/languages/scheme-arithmetic.py
	python3 tests/languages/scheme-wide.py
	python3 tests/languages/scheme-prelude-loops.py
	EGSCM_WARM=5000000 python3 tests/languages/continuations.py
	python3 tests/languages/scheme-reentry.py
	python3 -B bench/scheme/check.py
	python3 tests/languages/scheme-derived.py
	python3 tests/languages/scheme-text.py
	python3 tests/languages/scheme-numbers.py
	python3 tests/languages/scheme-system.py
	python3 tests/languages/scheme-environments.py
	python3 tests/languages/scheme-load.py
	python3 tests/languages/scheme-r5rs.py
	python3 tests/languages/scheme-exports.py
	python3 tests/languages/scheme-libraries.py
	python3 tests/languages/scheme-paths.py
	python3 tests/languages/scheme-app.py
	python3 tests/languages/scheme-srfi.py
	python3 tests/languages/scheme-includes.py
	python3 tests/languages/scheme-cxr.py
	python3 tests/languages/scheme-ports.py
	python3 tests/languages/scheme-readiness.py
	python3 tests/languages/continuations.py

.PHONY: test-scheme-larceny
test-scheme-larceny: egscm ## Run the independent Larceny R7RS programs
	python3 tests/languages/larceny.py

test-scheme-packages: egscm ## Run pinned SRFI 64, Snow Fort and Akku suites
	python3 tests/languages/scheme-packages.py

test-r7rs: egscm ## Run the pinned Chibi R7RS checks (see tests/languages/README.md)
	python3 tests/languages/r7rs.py

release: ## Compile the bundled x86-64, AArch64 or s390x REPL and all linked Lisp definitions with T2
	compiler/bootstrap/build-cold.sh --bundle --release

profile: ## Build target/release/egcl with T1 profiling for automatic T2 promotion
	compiler/bootstrap/build-cold.sh --bundle --profile

repl: $(EGCL) ## Build if needed, then start the REPL
	$(EGCL)

test: test-library test-diagnostics test-bootstrap test-cold ## Quick checks to run before a pull request

test-library: $(EGCL) ## Compare the Lisp library with SBCL
	tests/library/run.sh

test-diagnostics: $(EGCL) ## Check the compiler's warnings (docs/diagnostics.md)
	$(EGCL) --noinform --no-userinit --load tests/diagnostics/check.lisp --eval '(egcl::%exit 0)' | tee /dev/stderr | grep -q '^DIAGNOSTICS-PASS$$'

test-ansi: $(EGCL) ## Run ANSI chapters from a local ansi-test checkout (see docs/ansi.md)
	python3 tests/ansi.py --egcl "$(EGCL)" $(ANSI_CHAPTERS)

test-ansi-combined: $(EGCL) ## Run the full ANSI suite in one Lisp image
	python3 tests/ansi.py --egcl "$(EGCL)" --combined

test-bootstrap: ## Check the SBCL-hosted bootstrap compiler
	tests/bootstrap/run.sh

test-cold: ## Rebuild a cold image and run the native image checks
	tests/selfhost/cold.sh

test-selfhost: ## Compare self-hosted compiler modules with SBCL
	tests/selfhost/run.sh

test-preview: ## Run the compiler preview tests (slow)
	cd runtime && cargo test --release --locked --offline --test preview

test-golden: ## Compare every port's T1 and hosted T2 output with tests/golden/objects.sha256
	tests/golden/run.sh

test-asdf: $(EGCL) ## Check the ASDF REPL over a pipe and a terminal
	python3 tests/asdf/repl.py
	python3 tests/asdf/arrays.py
	python3 tests/asdf/compile-file.py
	python3 tests/asdf/native-fasl.py
	python3 tests/asdf/embed.py
	python3 tests/asdf/definitions.py
	python3 tests/asdf/close-abort.py
	python3 tests/asdf/heap-limit.py
	python3 tests/asdf/stdin-debugger.py
	python3 tests/asdf/terminal.py
	python3 tests/asdf/color.py

test-ffi: $(EGCL) $(IMAGE) ## Call C fixtures through EGCL-FFI, including embedded libraries
	python3 tests/ffi/scalars.py
	python3 tests/ffi/aggregates.py
	python3 tests/ffi/embedded.py
	python3 tests/ffi/callbacks.py

test-sockets: $(EGCL) $(IMAGE) ## Connect, listen and transfer over loopback sockets
	python3 tests/sockets/sockets.py
	python3 tests/sockets/fibers.py
	python3 tests/sockets/fiber-races.py

test-threads: $(EGCL) $(EGCLCTL) ## Run Lisp threads in parallel: GC, specials, locks, waits
	tests/threads/run.sh

test-ports: $(EGCL) ## Check interfaces ports rely on: EGCL-POSIX, MACROEXPAND-ALL, CL::*TYPE-EXPANDERS*, macro blocks, long DEFSETF
	tests/ports/run.sh

test-all: test test-selfhost test-preview test-asdf test-ffi test-sockets test-threads test-ports ## Every suite above

lint: ## Run Clippy, check the generated library helper table and Core operation lists
	cargo clippy --release --locked --offline
	sbcl --script compiler/bootstrap/library-helpers.lisp --check
	python3 tests/contracts.py

packages: release ## Build x86-64 DEBs, archives and the shared source RPM (see packaging/linux)
	packaging/linux/build.sh

s390x: ## Cross-build target/s390x-unknown-linux-gnu/release/egcl (needs QEMU)
	compiler/bootstrap/build-cross.sh s390x

packages-s390x: ## Package the s390x build, and egcl-target-s390x-linux for x86-64
	packaging/linux/build-cross.sh s390x

aarch64: ## Cross-build target/aarch64-unknown-linux-gnu/release/egcl (needs QEMU)
	compiler/bootstrap/build-cross.sh aarch64

packages-aarch64: ## Package the aarch64 build, and egcl-target-aarch64-linux for x86-64
	packaging/linux/build-cross.sh aarch64

ppc64le: ## Cross-build target/powerpc64le-unknown-linux-gnu/release/egcl (needs QEMU)
	compiler/bootstrap/build-cross.sh ppc64le

packages-ppc64le: ## Package the ppc64le build, and egcl-target-ppc64le-linux for x86-64
	packaging/linux/build-cross.sh ppc64le

android: $(ANDROID_BIN)/egcl $(ANDROID_BIN)/egscm $(ANDROID_BIN)/egclj ## Build the three static ARM64 Android CLIs with the NDK and QEMU

$(ANDROID_BIN)/egcl: $(SOURCES) compiler/bootstrap/build-cross.sh
	compiler/bootstrap/build-cross.sh android

# Save each frontend under the target runtime so its launcher and image
# both belong to Android. With binfmt the runner can be left empty.
$(ANDROID_BIN)/egscm: $(ANDROID_BIN)/egcl $(SCM_SOURCES)
	EGCL_SAVE_LANGUAGE=1 EGSCM_OUTPUT=$@ $(EGCL_CROSS_RUNNER) $< --no-init --load languages/scheme/build.lisp

$(ANDROID_BIN)/egclj: $(ANDROID_BIN)/egcl $(CLJ_SOURCES)
	EGCL_SAVE_LANGUAGE=1 EGCLJ_OUTPUT=$@ $(EGCL_CROSS_RUNNER) $< --no-init --load languages/clojure/build.lisp

android-runtime: $(EGCL) $(ANDROID_BIN)/egcl ## Build the API 4 app runtime in build/android-runtime from release and android builds (needs ANDROID_NDK_HOME)
	python3 packaging/android/build-runtime.py --ndk "$$ANDROID_NDK_HOME" --output build/android-runtime \
	    --image x86_64-linux-android=target/release/egcl \
	    --image aarch64-linux-android=target/aarch64-linux-android/release/egcl

packages-android: android android-runtime ## Package three Android CLI archives, QEMU launchers and the APK runtime
	packaging/linux/build-cross.sh android
	packaging/android/package-runtime.sh build/android-runtime

clean: ## Remove Cargo output and built images
	cargo clean
	rm -rf build

help: ## List these targets
	@grep -E '^[a-z0-9-]+:.*## ' $(MAKEFILE_LIST) | \
	    awk -F ':.*## ' '{printf "  %-16s %s\n", $$1, $$2}'
