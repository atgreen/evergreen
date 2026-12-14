"""Insert exclusive FASL timers only in a disposable build tree."""
import sys
from pathlib import Path

lab = Path(sys.argv[1]).resolve()
assert lab != Path(__file__).resolve().parents[2]
src = lab / "runtime/src"
timer = Path(__file__).resolve().parents[1] / "startup/timer.rs"
phases = ["end"]


def change(path, old, new):
    text = path.read_text()
    assert text.count(old) == 1, old
    path.write_text(text.replace(old, new))


def measure(name, form, path="fasl"):
    # The noncollecting adapter never accepts a fixnum for a code vector.
    # Probe-only positive operation indices push timers, zero pops one.
    phases.append(name)
    change(lab / f"compiler/bootstrap/{path}.lisp", form,
           f"(progn (egcl-prim:install-code 0 {len(phases)-1}) "
           f"(prog1 {form} (egcl-prim:install-code 0 0)))")


measure("read", "(read-sequence data file)")
measure("checksum", "(= digest (fasl-checksum data))")
measure("write_checksum", "(fasl-word header (fasl-checksum data))")
measure("section", "(cons at end)")
measure("decode", "(decode-metadata nil data (car metadata) (cdr metadata))")
measure("actions", "(apply-fasl-action s (materialize-literal w (car action) t) (cdr action) data)")
measure("materialize", "(materialize-literal w (car action) t)")
measure("core", """(loop for (nil op . args) in (aref core 4) do
              (egcl.abi::decode-operands (egcl.abi::core-contract op) args (aref core 3)))""")
measure("resolve", """(dotimes (j (length links))
            (setf (aref links j) (fasl-link s (aref links j) installed)))""")
measure("retain", "(setf (gethash fn *loaded-core*) (aref body 1))")
measure("load", "(load-native-file s file)", "resident")
measure("source", "(source-text file)")
measure("process", "(process-source s in)")
measure("action_build", "(fasl-action s form data)")
measure("encode", "(encode-metadata (session-world s) action)")
measure("emit", "(emit-seed core 1 1)", "helpers")
measure("write", "(write-native-file path data)")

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
change(src / "bin/egcl/main.rs", "let result = native::run();",
       "let result = native::run(); egcl_runtime::timing::report();")
change(src / "code/helpers.rs", "arena.install(heap, code, pools, bounds)", """
        if code == 0 {
            crate::timing::mark(pools >> 1);
            return Ok(heap.nil());
        }
        let _timer = crate::timing::enter(if pools == heap.nil() {"preflight"} else {"install"});
        arena.install(heap, code, pools, bounds)""")
change(src / "code.rs", "let helpers = context.helpers.as_deref();",
       'let _timer = crate::timing::enter("slow_poll"); let helpers = context.helpers.as_deref();')
change(src / "heap.rs", "// No forwarding or root mutation until every possible promotion fits.",
       'let _timer = crate::timing::gc();')
