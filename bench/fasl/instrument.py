# SPDX-FileCopyrightText: Copyright (C) 2026 Anthony Green <green@moxielogic.com>
# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0

"""Insert exclusive FASL timers only in a disposable build tree."""
import sys
from pathlib import Path

lab = Path(sys.argv[1]).resolve()
assert lab != Path(__file__).resolve().parents[2]
src = lab / "runtime/src"
timer = Path(__file__).resolve().parents[1] / "startup/timer.rs"
phases = ["end"]
request = "--request" in sys.argv[2:]
load_only = "--load-only" in sys.argv[2:]


def change(path, old, new, count=1):
    text = path.read_text()
    assert text.count(old) == count, old
    path.write_text(text.replace(old, new))


def measure(name, form, path="fasl", *, multiple=False, count=1):
    if load_only and name != "load":
        return
    # The noncollecting adapter never accepts a fixnum for a code vector.
    # Probe-only positive operation indices push timers, zero pops one.
    if name not in phases:
        phases.append(name)
    keep = "multiple-value-prog1" if multiple else "prog1"
    # SBCL also loads the template source and has no EGCL-PRIM package.
    guard = "#+egcl " if path in ("../template", "../front", "environment", "literals", "metadata") else ""
    change(lab / f"compiler/bootstrap/{path}.lisp", form,
           f"(progn {guard}(egcl-prim:install-code 0 {phases.index(name)}) "
           f"({keep} {form} {guard}(egcl-prim:install-code 0 0)))", count)


if "--gensym" in sys.argv[2:]:
    packages = (lab / "lisp/packages.lisp").read_text()
    creation = ('(%new-symbol (%gensym-name (if explicit "G" prefix) number) nil)'
                if "(defun %gensym-name " in packages else
                '(make-symbol (format nil "~A~D" (if explicit "G" prefix) number))')
    measure("gensym", creation, "../../lisp/packages")

measure("read", "(read-sequence data file)")
measure("checksum", "(= digest (fasl-checksum data))")
measure("write_checksum", "(fasl-word header (fasl-checksum data))")
measure("section", "(cons at end)")
measure("decode", "(decode-metadata nil data p (cdr metadata) high symbols locations)")
measure("match", "(match-fasl-pattern pattern data p n symbols)")
measure("actions", """(apply-fasl-action s (materialize-literal w (first action) t (fourth action))
                                  (second action) data (third action) (and (fourth action) cache))""")
measure("materialize", "(materialize-literal w (first action) t (fourth action))")
if "--native" in sys.argv or "--literals" in sys.argv:
    measure("lookup", "(target-symbol w a b :literal)", "literals")
    # Charge the resident identity check and its fallback to the same
    # phase as the first lookup. Also support builds without this path.
    literals = (lab / "compiler/bootstrap/literals.lisp").read_text()
    start = literals.find("(let ((home (symbol-package b)))")
    if start != -1:
        end = literals.index("(target-symbol w a (symbol-name b) :literal)", start)
        end += len("(target-symbol w a (symbol-name b) :literal)))")
        measure("lookup", literals[start:end], "literals")
if "--native" in sys.argv:
    if sys.argv[2:] != ["--native"]:
        raise ValueError("--native needs its own detailed build")
    measure("read_native", "(read-native-file s file)", multiple=True)
    measure("worker", "(live-helper-pools pools (aref body 1) localp nil nil cache)")
    # Start after evaluating the arguments. A single-body definition
    # installs its code as the third argument to PUBLISH-LOADED-FUNCTION.
    resident = (lab / "compiler/bootstrap/resident.lisp").read_text()
    begin = resident.index("(let ((publish (session-publisher-key s))")
    end = resident.index("\n  name)", begin)
    measure("publish", resident[begin:end], "resident")
if "--literals" in sys.argv:
    # One timer per graph for the final pass. Only interned symbols
    # get individual timers during the initial construction pass.
    literals = lab / "compiler/bootstrap/literals.lisp"
    text = literals.read_text()
    begin = text.index("(dotimes (i (length objects))", text.index(";; Visit each shell"))
    end = text.index("\n    (aref objects 0)", begin)
    measure("edges", text[begin:end], "literals")
    # Time one complete fill per table, excluding shell allocation.
    begin = text.index("(dolist (entry tables)") + len("(dolist (entry tables)")
    end = text.index("\n    ;; Only conses", begin)
    measure("table_fill", text[begin:end].strip()[:-1], "literals")
    measure("keyword", "(materialize-keyword w a)", "literals", count=3)
measure("core", "(check-fasl-core nodes count high locations)")
measure("resolve", """(dotimes (j (length links))
      (setf (aref links j) (fasl-link s (aref links j) installed)))""")
measure("retain", "(setf (gethash fn *loaded-core*) (cons name body))")
measure("load", "(load-native-file s file)", "resident")
measure("source", "(source-text file)")
# Keep the process CPU total in phases.py distinct from the source walk.
measure("process_source", "(process-source s in print)")
measure("action_build", "(fasl-action s form data symbols)")
measure("encode", "(encode-metadata (session-world s) program symbols)")
measure("emit", "(emit-seed core 1 1)", "helpers")
measure("write", "(write-native-file path data)")
if "--compiler" in sys.argv:
    measure("graph", "(literal-graph world root (if symbols :fasl t))", "metadata")
    measure("lower", """(lower-seed unit definition #'slot :lift #'lift
                             :helper-slot (unless closed-layouts #'special-slot))""", "helpers")
    measure("finish", "(finish-object c definition revision frame homes arity minimum rest-p)",
            "../template")
    # Only the collection path in COMPILE-FILE, excluding layout relocation.
    path = lab / "compiler/bootstrap/fasl.lisp"
    change(path, "(let ((fields (fasl-core-fields core)))",
           "(let ((fields (progn (fasl-core-fields core))))")
    measure("pack_core", "(progn (fasl-core-fields core))")

if "--lower" in sys.argv:
    if "--compiler" not in sys.argv or load_only:
        raise ValueError("--lower needs --compiler without --load-only")
    # These LOWER-SEED call sites consume only the primary expansion.
    # Keep the markers outside each call to include argument processing.
    for expr in ("test", "source", "function", "(car (last xs))",
                 "protected", "yes", "no", "(car (last body))"):
        measure("expand", f"(expand-for-core {expr} env)", "../front")
    measure("expand", "(expand-for-core producer env)", "../front", count=5)
    measure("expand", "(expand-for-core result env)", "../front", count=2)
    measure("lexical", "(assoc x vars)", "../front", count=3)
    # Time slot resolution at the caller so RETURN-FROM SLOT-FOR cannot
    # bypass a marker. Exclude the local function definition itself.
    for expr in ("(list (guard-error-name s op))", "(list (intern name library))",
                 '(list (intern "%REALIZE-PATHS" packages))',
                 '(list (standard-name s "FDEFINITION"))', "form", "x"):
        measure("slot", f"(slot-for {expr})", "../front")
    measure("slot", "(slot-for (list name))", "../front", count=2)
    measure("core_push", "(push (list* (incf id) op operands) ops)", "../front")
    measure("lexical_pass", "(when lift (finish-lexicals))", "../front")
    measure("exit_pass", "(lower-local-exits ops)", "../front")
    # Support the baseline for paired probes without relaxing the site count.
    source = (lab / "compiler/bootstrap/environment.lisp").read_text()
    validator = "validate-expansion" if "(validate-expansion " in source else "literal-graph"
    measure("validate_other", f"({validator} (session-world s) next)", "environment")
    phases.append("validate_expansion")

if request:
    # Only wrap primary-value or discarded results in ASDF. These are
    # disposable copies of the library and resident compiler.
    for name, form in (
        ("operate", "(apply 'operate 'load-op system keys)"),
        ("plan", "(apply 'make-plan plan-class operation component\n"
                 "                       :forcing (forcing *asdf-session*) plan-options)"),
        ("execute", "(perform-plan plan)"),
        ("perform", "(perform-with-restarts o c)"),
        ("asd", "(load* pathname :external-format (encoding-external-format (detect-encoding pathname)))"),
        ("registry", "(compute-source-registry parameter)"),
        ("translations", "(initialize-output-translations)"),
        ("needed", "(needed-in-image-p operation component)"),
        ("status", "(compute-action-status plan operation component t)"),
        ("dependencies", "(component-depends-on operation component)"),
        ("dependency_spec", "(resolve-dependency-spec component dep-c-spec)"),
        ("input_stamps", "(mapcar #'get-file-stamp in-files)"),
        ("output_stamps", "(mapcar (if just-done 'register-file-stamp 'get-file-stamp) out-files)"),
        ("fasl_dispatch", "(load* fasl)"),
    ):
        measure(name, form, "../../lisp/asdf")
    if "--planning" in sys.argv:
        asdf = "../../lisp/asdf"
        measure("outputs", "(not (output-files o c))", asdf)
        measure("cache_read", "(gethash key (session-cache *asdf-session*))", asdf,
                multiple=True)
        measure("cache_write", "(setf (gethash key (asdf-cache)) value-list)", asdf)
        measure("stamp_date", "(safe-file-write-date normalized-namestring)", asdf)
        measure("stamp_namestring", "(with-pathname-defaults () (namestring resolved))", asdf)
        absolute = ("(ensure-absolute-pathname\n"
                    "                      (physicalize-pathname pathname)\n"
                    "                      'get-pathname-defaults)")
        measure("stamp_resolve", "(resolve-symlinks*\n                     " + absolute + ")", asdf)
        measure("stamp_absolute", absolute, asdf)
        measure("applicable", "(%applicable-methods methods args descriptor)", "../../lisp/mop")
    phases.extend(["begin_form", "finish_repl"])
    resident = lab / "compiler/bootstrap/resident.lisp"
    # The driver supplies six one-line forms, with no intervening comments.
    # Switch before reading each form from its line, then at EOF.
    change(resident, "(unless line\n          (when pending",
           f"(if line (egcl-prim:install-code 0 {len(phases)-2}) "
           f"(egcl-prim:install-code 0 {len(phases)-1}))\n"
           "        (unless line\n          (when pending")

if "--emitter" in sys.argv[2:]:
    # Mark the whole finalization pass and its inner byte loop separately.
    # OCTETS has already bound its &rest list on entry to the marker.
    template = (lab / "compiler/template.lisp").read_text()
    if "--compiler" not in sys.argv:
        measure("finish", "(finish-object c definition revision frame homes arity minimum rest-p)",
                "../template")
    else:
        # --compiler already marks FINISH. Time the producers of the two
        # record lists and the private label allocations on both revisions.
        measure("reference", "(push (list (pc code) kind target) (body-code-fixups code))",
                "../template")
        measure("resume", "(push (list id phase (pc c)) (body-code-resumes c))",
                "../template")
        label = "(fresh-label)" if "(defun fresh-label " in template else "(gensym)"
        measure("fresh_label", label, "../template", count=74)
    # Use the same boundaries for both revisions of these two loops.
    for name, start, stop in (("word32", "(labels ((word32 (x)", "             (triple (a kind b)"),
                              ("little", "(defun little (code value width)", "    (setf (body-code-cursor")):
        begin = template.index("(dotimes", template.index(start))
        body = template[begin:template.index(stop, begin)].rstrip()
        if name == "word32":
            body = body[:-1]  # Drop the local function's closing parenthesis.
        assert body.count("(") == body.count(")")
        measure(name, body, "../template")
    if "--widths" in sys.argv[2:]:
        # Separate the local EMIT in EMIT-BASELINE from the global OCTETS.
        # Use the counters only. Walking BYTES perturbs the timings.
        for name, dest in (("local", "c"), ("octets", "code")):
            base = len(phases)
            phases.extend(f"{name}_{i}" for i in range(32))
            phases.append(f"{name}_32plus")
            loop = f"(append-octets {dest} bytes)"
            change(lab / "compiler/template.lisp", loop,
                   f"(progn #+egcl (egcl-prim:install-code 0 (+ {base} (let ((n (length bytes))) (if (< n 32) n 32)))) "
                   f"(prog1 {loop} #+egcl (egcl-prim:install-code 0 0)))")
    else:
        measure("octets", "(append-octets code bytes)", "../template")

if "--actions" in sys.argv[2:]:
    # Only time the final dispatch, after all native bodies are installed.
    # APPLY-FASL-ACTION's caller discards the result.
    kinds = ("package declaim select execute condition generic method constant "
             "special function modify place macro compiler-macro type layout "
             "constant-init reader-method short-defsetf declaration long-defsetf inline-function").split()
    cases = []
    for kind in kinds:
        cases.append(f"(:{kind} {len(phases)})")
        phases.append("action_" + kind.replace("-", "_"))
    if "--initializers" in sys.argv[2:]:
        # Group by file stem, so e.g. STRINGS includes both libraries.
        choices = []
        for stem in ("enc-jpn", "jpn-table", "gbk-map", "enc-ksc-5601",
                     "iso-2022-jp-constants", "enc-iso-8859", "enc-gbk", "strings"):
            choices.append(f'((equal stem "{stem}") {len(phases)})')
            phases.append("init_" + stem)
        default = phases.index("action_execute")
        cases[kinds.index("execute")] = (
            f"(:execute (let ((stem (pathname-name *load-truename*))) "
            f"(cond {' '.join(choices)} (t {default}))))")
    src_text = (lab / "compiler/bootstrap/fasl.lisp").read_text()
    start = src_text.index("(ecase kind", src_text.index("(defun apply-fasl-effect"))
    dispatch = src_text[start:src_text.index("(defun fasl-name-key", start)].rstrip()[:-2]
    assert dispatch.count("(") == dispatch.count(")")
    change(lab / "compiler/bootstrap/fasl.lisp", dispatch,
           f"(progn (egcl-prim:install-code 0 (ecase kind {' '.join(cases)})) "
           f"(prog1 {dispatch} (egcl-prim:install-code 0 0)))")

if "--imports" in sys.argv[2:]:
    # Observe the named path separately from local and special imports.
    measure("named", "(helper-callable s (second link))")
    measure("helper", "(gethash name (session-helpers s))", "helpers")
    measure("classify", "(source-function-name-p s name)", "helpers")
    measure("existing", "(or (gethash name links)\n                         (setf (gethash name links) (cons fn nil)))", "helpers")
    measure("new_cell", "(setf (gethash name links) (cons fn nil))", "helpers")

(src / "timing.rs").write_text(timer.read_text() + """
thread_local! {
    static STACK: RefCell<Vec<(&'static str, Scope)>> = const { RefCell::new(Vec::new()) };
}
pub fn gc() -> Scope {
    STACK.with_borrow(|stack| {
        enter(if stack.iter().any(|(name, _)| *name == "load") { "gc_load" } else { "gc_other" })
    })
}
pub fn mark(index: usize) {
    let labels = """ + str(phases).replace("'", '"') + """;
    STACK.with_borrow_mut(|stack| {
        if index == 0 { stack.pop().unwrap(); }
        else { stack.push((labels[index], enter(labels[index]))); }
    });
}
""")
with (src / "lib.rs").open("a") as f:
    f.write("\npub mod timing;\n")
# A Lisp error can bypass a pop marker. When thread exit drops the
# remaining scopes, CLOCK may already have been destroyed.
change(src / "timing.rs", "switch(self.0);",
       "let _ = CLOCK.try_with(|_| switch(self.0));")
if "--actions" in sys.argv and "--initializers" in sys.argv:
    # Distinguish the first 15 calls from this file in a fresh process.
    # Keep the same label in the timer stack for allocation attribution.
    change(src / "timing.rs", "else { stack.push((labels[index], enter(labels[index]))); }",
           """else {
            let mut name = labels[index];
            if name == "init_enc-jpn" {
                thread_local! { static N: std::cell::Cell<usize> = const { std::cell::Cell::new(0) }; }
                let names = """ + str([f"jpn_{n:02}" for n in range(1, 16)]).replace("'", '"') + """;
                name = names.get(N.get()).copied().unwrap_or("jpn_extra");
                N.set(N.get() + 1);
            }
            stack.push((name, enter(name)));
        }""")
change(src / "bin/egcl/main.rs", "let result = native::run();",
       "let result = native::run(); egcl_runtime::timing::report();")
# In load-only mode keep installation and slow polls in their enclosing
# scope. Only collector time has a separate timer.
install_timer = '' if load_only else (
    'let _timer = crate::timing::enter(if pools == heap.nil() {"preflight"} else {"install"});')
change(src / "code/helpers.rs", "let installed = arena.install(heap, code, pools, bounds)?;", """
        if code == 0 {
            crate::timing::mark(pools >> 1);
            return Ok(heap.nil());
        }
        """ + install_timer + """
        let installed = arena.install(heap, code, pools, bounds)?;""")
if not load_only:
    if "--reuse" in sys.argv[2:]:
        hit = "&& let Some(obj) = self.preflight.take(start >> 1, &bytes)\n        {"
        change(src / "code/helpers.rs", hit,
               hit + '\n            let _reuse = crate::timing::enter("reuse");')
    change(src / "code.rs", "let helpers = context.helpers.as_deref();",
           'let _timer = crate::timing::enter("slow_poll"); let helpers = context.helpers.as_deref();')
change(src / "heap.rs", "// No forwarding or root mutation until every possible promotion fits.",
       'let _timer = crate::timing::gc();')

if request:
    change(src / "bin/egcl/main.rs", "let result = native::run();",
           "let result = { egcl_runtime::timing::start(); native::run() };")
    change(src / "timing.rs", "if index == 0 { stack.pop().unwrap(); }", """
        if labels[index] == "begin_form" || labels[index] == "finish_repl" {
            assert!(stack.is_empty());
            thread_local! { static FORMS: std::cell::Cell<usize> = const { std::cell::Cell::new(0) }; }
            if labels[index] == "begin_form" {
                FORMS.set(FORMS.get() + 1);
                stage(match FORMS.get() { 1 => "ready", 2 => "request", _ => "check" });
            } else {
                assert_eq!(FORMS.get(), 6);
                stage("shutdown");
            }
        } else if index == 0 { stack.pop().unwrap(); }""")

if "--native" in sys.argv:
    # Keep driver compilation and first use outside native LOAD. Only
    # change the stage at the outer boundary, preserving nested phases.
    change(src / "timing.rs", "if index == 0 { stack.pop().unwrap(); }",
           """if index == 0 {
            let (label, scope) = stack.pop().unwrap();
            drop(scope);
            if label == "load" && stack.is_empty() { stage("outside"); }
        } else if labels[index] == "load" && stack.is_empty() {
            stage("native");
            stack.push(("load", enter("load")));
        }""")

if "--collections" in sys.argv[2:]:
    heap = src / "heap.rs"
    for field in ("allocated", "promoted"):
        change(src / "heap/objects.rs", f"    {field}: usize,", f"    pub(super) {field}: usize,")
    change(heap, "let _timer = crate::timing::gc();", """let _timer = crate::timing::gc();
        let start = std::time::Instant::now();
        let cons_bytes = (self.next - self.survivors) * STRIDE;
        let object_bytes = self.objects.allocated;
        let promoted = self.objects.promoted;
        let hash_count = self.hashes.len();
        let root_count = roots.len();
        let mut swept = false;""")
    change(heap, "let needed = self.sweep(roots);", "swept = true; let needed = self.sweep(roots);")
    change(heap, "let previous_moves = self.objects.string_moves;",
           "let sweep_end = start.elapsed(); let previous_moves = self.objects.string_moves;")
    change(heap, "for slot in roots {", "let setup_end = start.elapsed(); for slot in roots {")
    change(heap, "for i in 0..self.cards.len() {",
           "let roots_end = start.elapsed(); for i in 0..self.cards.len() {")
    change(heap, "while let Some(dest) = evacuation.work.pop() {",
           "let cards_end = start.elapsed(); while let Some(dest) = evacuation.work.pop() {")
    change(heap, "// Drop dead hash entries before any address can be reused.",
           "let trace_end = start.elapsed();")
    change(heap, "evacuation.stats.vector_moves += evacuation.objects.packed_moves;",
           "let hash_end = start.elapsed(); evacuation.stats.vector_moves += evacuation.objects.packed_moves;")
    objects = src / "heap/objects.rs"
    change(objects, "fn finish(self, space: &mut Objects) {",
           "fn finish(self, space: &mut Objects) -> (usize, usize, u128, u128) {")
    source = objects.read_text()
    clear = "space.fresh.clear();"
    if "struct ClosurePages {" in source:
        fresh = "space.fresh.owners.len() + space.closures.live"
        clear += "\n        space.closures.clear();"
    elif "struct Nursery {" in source:
        fresh = "space.fresh.ordinary.owners.len() + space.fresh.closures.live"
    else:
        fresh = "space.fresh.owners.len()" if "struct Fresh {" in source else "space.fresh.len()"
    change(objects, clear, f"""let counts = ({fresh}, space.survivors.len());
        let start = std::time::Instant::now();
        {clear}
        let cleared = start.elapsed();""")
    change(objects, "space.survivors = self.survivors;", """space.survivors = self.survivors;
        (counts.0, counts.1, cleared.as_nanos(), (start.elapsed()-cleared).as_nanos())""")
    change(heap, "evacuation.objects.finish(&mut self.objects);",
           "let cleanup = evacuation.objects.finish(&mut self.objects);")
    change(heap, "Ok(evacuation.stats)", """let finish = start.elapsed();
        eprintln!("gc {} {} {} {} {} {} {} {} {} {} {} {} {} {} {} {} {} {} {} {} {}",
            swept as u8, cons_bytes, object_bytes, promoted, hash_count, root_count,
            evacuation.stats.copied, evacuation.stats.promoted, evacuation.stats.scanned_cards,
            sweep_end.as_nanos(), (setup_end-sweep_end).as_nanos(), (roots_end-setup_end).as_nanos(),
            (cards_end-roots_end).as_nanos(), (trace_end-cards_end).as_nanos(),
            (hash_end-trace_end).as_nanos(), (finish-hash_end).as_nanos(), finish.as_nanos(),
            cleanup.0, cleanup.1, cleanup.2, cleanup.3);
        Ok(evacuation.stats)""")

if "--allocations" in sys.argv[2:]:
    # Managed consing is published in batches. Charge each batch to the
    # innermost marker, including when it was flushed by a poll.
    change(src / "heap.rs", "self.next += (next - start) / STRIDE;",
           "crate::timing::allocate(next - start); self.next += (next - start) / STRIDE;")
    change(src / "heap.rs", "self.next += 1;",
           "crate::timing::allocate(STRIDE); self.next += 1;")
    change(src / "timing.rs", "pub fn report() {", """thread_local! {
    static ALLOCATED: std::cell::Cell<usize> = const { std::cell::Cell::new(0) };
    static CONS: RefCell<BTreeMap<&'static str, usize>> = RefCell::new(BTreeMap::new());
}
pub fn allocate(bytes: usize) {
    ALLOCATED.set(ALLOCATED.get() + bytes);
}
fn charge() {
    let phase = STACK.with_borrow(|stack| stack.last().map_or("other", |(name, _)| *name));
    CONS.with_borrow_mut(|map| *map.entry(phase).or_default() += ALLOCATED.replace(0));
}
pub fn report() {
    charge();
    CONS.with_borrow(|map| {
        for (phase, bytes) in map { eprintln!("cons {phase} {bytes}"); }
    });""")
    change(src / "timing.rs", "pub fn mark(index: usize) {",
           "pub fn mark(index: usize) { charge();")
    if request:
        change(src / "timing.rs", "CONS: RefCell<BTreeMap<&'static str, usize>>",
               "CONS: RefCell<BTreeMap<(&'static str, &'static str), usize>>")
        change(src / "timing.rs", "map.entry(phase)", "map.entry((CLOCK.with_borrow(|t| t.stage), phase))")
        change(src / "timing.rs", 'for (phase, bytes) in map { eprintln!("cons {phase}',
               'for ((stage, phase), bytes) in map { eprintln!("cons {stage}.{phase}')

if "--census" in sys.argv[2:]:
    # Disposable single-mutator probe. Record cumulative object allocation
    # at file and collection boundaries. Count each forwarded buffer once.
    if "--collections" not in sys.argv:
        raise ValueError("--census requires --collections")
    objects = src / "heap/objects.rs"
    source = objects.read_text()
    insert = "self.fresh.ordinary.insert(value, object);" if "struct Nursery {" in source else "self.fresh.insert(value, object);"
    change(objects, insert, f"crate::timing::object_bytes(object.bytes());\n        {insert}")
    if "self.allocated = allocated;" in source:
        change(objects, "self.allocated = allocated;",
               "crate::timing::object_bytes(allocated - self.allocated);\n        self.allocated = allocated;")
    change(objects, "pub(super) packed_moves: usize,", """pub(super) packed_moves: usize,
    pub(super) moved: [usize; 8],""")
    copy = "let copy = source.copy();" if "struct ClosurePages {" in source else "let copy = source.clone();"
    change(objects, copy, copy + """
        let kind = match &copy {
            Object::PackedVector(_) => 0,
            Object::String(_) => 1,
            Object::Slots(_) if copy.header().unwrap() as u32 == SIMPLE_VECTOR_LAYOUT => 2,
            _ => 3,
        };
        self.moved[kind + if fresh { 0 } else { 4 }] += copy.bytes();""")
    change(objects, "    pub fn contains(&self, word: usize)", """
    pub(super) fn occupancy(&self) -> (usize, usize) {
        (self.survivors.len(), self.survivors.capacity())
    }
    pub fn contains(&self, word: usize)""")
    change(heap, "let cleanup = evacuation.objects.finish(&mut self.objects);",
           """crate::timing::census("gc", evacuation.objects.moved, evacuation.objects.occupancy());
        let cleanup = evacuation.objects.finish(&mut self.objects);""")
    change(src / "code/files.rs", "let file = match File::open(path) {",
           """let file = match File::open(&path) {""")
    files = src / "code/files.rs"
    arg = "Source::Disk(file)" if "Source::Disk(file)" in files.read_text() else "file"
    register = f"self.register({arg})\n    }}"
    change(files, register, """if path.ends_with(".fasl") {
            crate::timing::opened(&path);
        }
        """ + register)
    with (src / "timing.rs").open("a") as f:
        f.write("""
thread_local! {
    static TOTAL: std::cell::Cell<usize> = const { std::cell::Cell::new(0) };
    static LAST: RefCell<String> = RefCell::new("-".into());
}
pub fn object_bytes(n: usize) { TOTAL.set(TOTAL.get() + n); }
pub fn opened(path: &str) {
    LAST.replace(path.rsplit('/').next().unwrap().to_owned());
    census("open", [0; 8], (0,0));
}
pub fn census(event: &str, moved: [usize; 8], (live, capacity): (usize, usize)) {
    let stage = CLOCK.with_borrow(|t| t.stage);
    let phase = STACK.with_borrow(|s| s.last().map_or("other", |(name, _)| *name));
    let [a,b,c,d,e,f,g,h] = moved;
    LAST.with_borrow(|file| eprintln!("census {stage} {event} {phase} {} {a} {b} {c} {d} {e} {f} {g} {h} {live} {capacity} {file}", TOTAL.get()));
}
""")

if "--cpu" in sys.argv:
    # Disposable Linux x86-64 builds. CLOCK_THREAD_CPUTIME_ID excludes
    # descheduling. Prefix nested phases to reconstruct inclusive LOAD.
    timing = src / "timing.rs"
    change(timing, "time::{Duration, Instant}", "time::Duration")
    change(timing, "since: Instant,", "since: Duration,")
    change(timing, "since: Instant::now()", "since: cpu_now()")
    change(timing, "let now = Instant::now();", "let now = cpu_now();")
    change(timing, "pub fn enter(name: &'static str) -> Scope {", """
fn cpu_now() -> Duration {
    unsafe extern "C" {
        fn clock_gettime(clock: i32, ts: *mut [i64; 2]) -> i32;
    }
    let mut ts = [0i64; 2];
    // Linux x86-64 timespec contains two signed 64-bit words.
    assert_eq!(unsafe { clock_gettime(3, &mut ts) }, 0);
    Duration::new(ts[0] as u64, ts[1] as u32)
}

thread_local! {
    static DEPTH: std::cell::Cell<usize> = const { std::cell::Cell::new(0) };
}
pub fn enter(name: &'static str) -> Scope {
    let name = if DEPTH.get() == 0 { name } else {
        match name {
""" + "".join(f'            "{n}" => "inside_{n}",\n' for n in
              phases + ["preflight", "install", "slow_poll", "gc_load", "gc_other", "reuse"]) + """
            _ => panic!("unexpected timer {name}"),
        }
    };""")
    change(timing, "if index == 0 { stack.pop().unwrap(); }",
           """if index == 0 {
            let (name, scope) = stack.pop().unwrap();
            if name == "load" { DEPTH.set(DEPTH.get() - 1); }
            drop(scope);
        }""")
    change(timing, "stack.push((labels[index], enter(labels[index])));",
           """stack.push((labels[index], enter(labels[index])));
            if labels[index] == "load" { DEPTH.set(DEPTH.get() + 1); }""")

if "--lower" in sys.argv:
    # The expander also runs at top level. Separate validation on the
    # LOWER-SEED path from validation in other contexts.
    change(src / "timing.rs", "STACK.with_borrow_mut(|stack| {", f"""
    STACK.with_borrow_mut(|stack| {{
        let index = if index == {phases.index("validate_other")}
            && stack.iter().any(|(name, _)| *name == "expand") {{
            {phases.index("validate_expansion")}
        }} else {{ index }};""")
