# x86-64 register entry for stack rest lists

The caller is T1. The callee is either T1 or assigned T2. Both callee
versions use mapped stack cells and the same 12-cell limit. The control
uses the packet drain. The candidate takes the register entry up to six
total arguments. Only the callee binding changes between timings.

```lisp
(defun subtotal (&rest amounts)
  (declare (dynamic-extent amounts))
  (let ((sum 0))
    (tagbody again
      (if amounts
          (progn (setq sum (+ sum (car amounts)) amounts (cdr amounts)) (go again))
          nil))
    sum))

(defun invoices (n)
  (let ((total 0))
    (tagbody again
      (if (< 0 n)
          (progn (setq total (+ total (subtotal n 1 2 3 4)) n (- n 1)) (go again))
          nil))
    total))
```

On an Intel Core Ultra 7 255H running Linux, pin the release native test
process to CPU 4. Lower each function once and install both versions
of SUBTOTAL in the same code window. For the control, pass NIL for SITE
to REST-ENTRY-PLAN alone so EMIT-REST-CONS still uses the stack.
Use one warmup pair and 14 measured pairs per configuration, reversing
binding order every round. Time a single invocation of INVOICES with
N = 100,000 and verify the result 5,001,050,000. The measured interval
includes the caller loop. Neither path used nursery bytes.

| Tier | Nursery capacity in cells | Packet ns/iteration | Register ns/iteration | Median paired ratio | Observed range |
|---|---:|---:|---:|---:|---:|
| T1 | 500128 | 27.73 | 11.57 | 0.407 | 0.371–0.530 |
| T2 | 500128 | 23.38 | 6.38 | 0.273 | 0.262–0.290 |
| T1 | 32768 | 26.62 | 9.32 | 0.350 | 0.322–0.625 |
| T2 | 32768 | 23.06 | 6.17 | 0.268 | 0.262–0.281 |

Times are medians. The small nursery uses the collecting entry point.
Code placement was fixed per version, so the ratios include layout
effects. The native pipeline separately forces moving collections with
nested references on both sides of the six-argument boundary.
