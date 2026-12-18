---
name: profile-performance-gap
description: Investigate why a real application is slower than a reference implementation or earlier build. Use matched flamegraphs, call counts and executed assembly to find the largest avoidable work, prioritize experiments and verify end-to-end gains. Use for performance investigations and regressions, especially EGCL versus SBCL.
---

# Profile a performance gap

Start with the user's unit of work. State the measured gap in seconds and the saving needed to meet the target. For Evergreen, read [the EGCL field guide](references/egcl.md) for commands, controls and examples.

## Establish a fair comparison

- Verify identical inputs, outputs, validation, dependency versions, optimization policy and timed boundaries. Separate cold startup, loading, warmup and steady state. Record build identities, CPU placement, concurrent work, memory limits and GC settings.
- Measure unprofiled elapsed time first. Collect comparable profiles over the same request. Match sample events and clocks, check stack depth, missing roots, unresolved addresses and lost samples. Keep unknown time visible.
- If elapsed greatly exceeds active CPU, investigate waits, scheduling, contention or I/O before optimizing instructions. Separate concurrent worker CPU from main-thread CPU. Never sum overlapping intervals as elapsed savings.
- For a heap hypothesis, measure allocated bytes, collection time, live data and peak memory. Sweep one setting with the workload fixed. Even free collection saves at most the time it delays completion. Allocation, barriers and cache traffic may remain.

## Follow the widest excess paths

Read a conventional flamegraph from its bottom caller upward. Width is inclusive sampled time. Horizontal position has no time ordering. Reverse the visual direction for an inverted graph.

1. Match **operations** across implementations. One may inline or fuse several calls. For each thread and phase convert sample fractions to seconds using its own measured CPU interval and matching event. For variable sampling periods use weighted counts. Compare on one scale.
2. Rank sibling paths by excess seconds, keeping negative differences visible. Descend through the largest plausible savings. Compare the parent's remaining self or unclassified time too. Never add an ancestor to its descendants. For aligned CSVs, use [the ranking helper](scripts/rank_paths.py) described below.
3. At each edge ask **why does the parent need this child?** Check whether the reference skips the operation, runs it fewer times, reuses an existing result, changes representation, or does less work per call. Measure calls per request, bytes, copies, traversals, conversions and checks. Vary input sizes to expose growth.
4. At the first material divergence, inspect both executed implementations side by side. Confirm the actual tier, hot basic blocks, guards, spills, calls and cold fallback. A missing frame alone cannot distinguish inlining from elimination. Verify the explanation with counters or a controlled intervention.
5. Estimate recoverable seconds and uncertainty before coding. A path's inclusive cost bounds the direct saving from eliminating it. Its excess over the reference is a prioritization clue. Charge downstream GC or other shared work separately and establish causality. Revisit siblings when the likely saving shrinks.

## Test the explanation cheaply

Record the call path, proposed removal, semantic obligations, expected counter change, time estimate, independent workload and rejection criterion. Prefer eliminating unnecessary repeated work at its source. Use a microbenchmark to test a mechanism only after connecting it to an application path.

- Exercise a minimal correct prototype. Check representative cases, boundary conditions and fallback behavior. Preserve evaluation order, errors, identity, mutation, dynamic scope and callbacks where applicable.
- Alternate or randomize paired runs. First use a few pairs to disprove weak ideas cheaply. Verify the intended operation actually disappeared. Revert only your own unsuccessful experiment and retain its measurements.
- For promising changes run independent workloads and enough fresh unprofiled groups to estimate uncertainty. Report median elapsed times, paired ratios and intervals, CPU, memory and regressions. Fewer instructions alone do not establish an elapsed win.
- Report the remaining ratio to the reference and the fraction of the original gap closed, (baseline − candidate) / (baseline − reference), when the denominator is positive. Refresh charts and raw evidence. Reprofile the changed application before choosing the next target.

## Rank aligned profiles

Run `python3 <skill-dir>/scripts/rank_paths.py FILE.csv`. The first three CSV columns must contain a slash-separated operation path, subject inclusive CPU seconds and reference inclusive CPU seconds. Include each parent. Direct children must partition disjoint subsets of their parent. Extra columns are ignored. Use one thread or disjoint phase at a time.

The helper ranks siblings and displays time outside recorded children. That remainder includes omitted calls as well as self time. It cannot establish causality or align raw stacks. Inspect the actual stacks before deciding what to change.
