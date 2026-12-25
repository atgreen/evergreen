EGCL ?= ../../target/release/egcl
PYTHON ?= python3
CPUSET ?=

CONCURRENCY ?= 100,500,1000
REPEATS ?= 3
CARRIERS ?= $(shell getconf _NPROCESSORS_ONLN 2>/dev/null || echo 4)
MODES ?= fibers,threads
SCENARIOS ?= sleep,yield

RESULTS_DIR ?= results
REPORT_DIR ?= report
PLOTS_DIR ?= $(REPORT_DIR)/plots
RAW_CSV ?= $(RESULTS_DIR)/benchmark.csv
REPORT_MD ?= $(REPORT_DIR)/benchmark-report.md
SLO_P99_MS ?= 50
SLO_SWEEP_MS ?= 10,20,50,100
PUB_CONCURRENCY ?= 100,500,1000,2000,5000,10000,15000,20000,25000
PUB_REPEATS ?= 11
PUB_SCENARIOS ?= yield,sleep
ISOLATE_PROCESSES ?= 1

BENCH_SCRIPT := run-benchmarks.lisp
REPORT_SCRIPT := generate_report.py
TASKSET_PREFIX := $(if $(strip $(CPUSET)),taskset -c $(CPUSET),)

.PHONY: all benchmark report clean publication

all: benchmark
	$(MAKE) report

benchmark:
ifeq ($(EGCL),../../target/release/egcl)
	$(MAKE) -C ../.. build
endif
	mkdir -p $(RESULTS_DIR)
	rm -f $(RAW_CSV)
	if [ "$(ISOLATE_PROCESSES)" = "1" ]; then \
		first=1; \
		total_cases=`echo $(SCENARIOS) | tr ',' ' ' | wc -w`; \
		total_concurrency=`echo $(CONCURRENCY) | tr ',' ' ' | wc -w`; \
		total_modes=`echo $(MODES) | tr ',' ' ' | wc -w`; \
		total=$$((total_cases * total_concurrency * $(REPEATS) * total_modes)); \
		n=0; \
		for scenario in `echo $(SCENARIOS) | tr ',' ' '`; do \
			for concurrency in `echo $(CONCURRENCY) | tr ',' ' '`; do \
				repeat=1; \
				while [ $$repeat -le $(REPEATS) ]; do \
					for mode in `echo $(MODES) | tr ',' ' '`; do \
						append_arg=""; \
						if [ $$first -eq 0 ]; then append_arg="--append"; fi; \
						n=$$((n + 1)); \
						echo "[case $$n/$$total] scenario=$$scenario concurrency=$$concurrency repeat=$$repeat mode=$$mode"; \
						FIBER_BENCH_ARGS="--output $(RAW_CSV) \
							--concurrency $$concurrency \
							--repeats 1 \
							--carriers $(CARRIERS) \
							--modes $$mode \
							--scenarios $$scenario \
							--quiet $$append_arg" \
						$(TASKSET_PREFIX) "$(EGCL)" --no-init --load $(BENCH_SCRIPT) --eval '(uiop:quit)'  || exit 1; \
						first=0; \
					done; \
					repeat=$$((repeat + 1)); \
				done; \
			done; \
		done; \
	else \
		FIBER_BENCH_ARGS="--output $(RAW_CSV) \
			--concurrency $(CONCURRENCY) \
			--repeats $(REPEATS) \
			--carriers $(CARRIERS) \
			--modes $(MODES) \
			--scenarios $(SCENARIOS)" \
		$(TASKSET_PREFIX) "$(EGCL)" --no-init --load $(BENCH_SCRIPT) --eval '(uiop:quit)'; \
	fi

report: $(RAW_CSV)
	mkdir -p $(PLOTS_DIR)
	mkdir -p $(RESULTS_DIR)/.mplconfig
	MPLBACKEND=Agg MPLCONFIGDIR=$(RESULTS_DIR)/.mplconfig $(PYTHON) $(REPORT_SCRIPT) \
		--input $(RAW_CSV) \
		--report $(REPORT_MD) \
		--plots-dir $(PLOTS_DIR) \
		--slo-p99-ms $(SLO_P99_MS) \
		--slo-sweep-ms $(SLO_SWEEP_MS)

clean:
	rm -f $(RAW_CSV) $(REPORT_MD)
	rm -f $(PLOTS_DIR)/*.png

publication:
	$(MAKE) all \
		CONCURRENCY=$(PUB_CONCURRENCY) \
		REPEATS=$(PUB_REPEATS) \
		CARRIERS=$(CARRIERS) \
		MODES=fibers,threads \
		SCENARIOS=$(PUB_SCENARIOS) \
		SLO_P99_MS=$(SLO_P99_MS) \
		SLO_SWEEP_MS=$(SLO_SWEEP_MS)
