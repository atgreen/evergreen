## 1b08dabdfceb, input multiplier 1
Median milliseconds per input batch (median absolute deviation in parentheses).

| Program | t2 | auto | racket |
| --- | ---: | ---: | ---: |
| sum | 0.09344 (0.00046) | 0.30719 (0.00056) | 0.061477 (0.00014) |
| sumfp | 0.061424 (0.00037) | 0.062561 (0.0002) | 0.30729 (0.0015) |
| fib | 0.071359 (0.00018) | 0.29815 (0.00086) | 0.050444 (6e-05) |
| fibfp | missing/failed | missing/failed | missing/failed |
| tak | 0.10552 (0.00027) | 0.15407 (0.00037) | 0.033167 (4.3e-05) |
| ctak | missing/failed | missing/failed | missing/failed |
| cpstak | missing/failed | missing/failed | missing/failed |
| deriv | missing/failed | missing/failed | missing/failed |
| diviter | missing/failed | missing/failed | missing/failed |
| divrec | missing/failed | missing/failed | missing/failed |
| array1 | missing/failed | missing/failed | missing/failed |
| nqueens | missing/failed | missing/failed | missing/failed |
| primes | missing/failed | missing/failed | missing/failed |
| pnpoly | missing/failed | missing/failed | missing/failed |
| fft | missing/failed | missing/failed | missing/failed |
| mbrot | missing/failed | missing/failed | missing/failed |
| string | missing/failed | missing/failed | missing/failed |
| parsing | missing/failed | missing/failed | missing/failed |
| read1 | missing/failed | missing/failed | missing/failed |
| scheme | missing/failed | missing/failed | missing/failed |

Ratios above 1 favor the denominator. Wins and losses count median times.

| Scope | Ratio | Geometric mean | 95% bootstrap interval | Wins | Losses |
| --- | --- | ---: | ---: | ---: | ---: |
| All 20 | t2/auto | insufficient complete samples | | | |
| All 20 | racket/auto | insufficient complete samples | | | |
| All 20 | racket/t2 | insufficient complete samples | | | |
| sum | t2/auto | 0.3042 | 0.3023–0.3054 | 0 | 1 |
| sum | racket/auto | 0.2001 | 0.1994–0.2012 | 0 | 1 |
| sum | racket/t2 | 0.6579 | 0.6545–0.6624 | 0 | 1 |
| sumfp | t2/auto | 0.9818 | 0.9743–0.9896 | 0 | 1 |
| sumfp | racket/auto | 4.912 | 4.882–4.964 | 1 | 0 |
| sumfp | racket/t2 | 5.003 | 4.96–5.056 | 1 | 0 |
| fib | t2/auto | 0.2393 | 0.2381–0.2404 | 0 | 1 |
| fib | racket/auto | 0.1692 | 0.1683–0.1697 | 0 | 1 |
| fib | racket/t2 | 0.7069 | 0.704–0.709 | 0 | 1 |
| tak | t2/auto | 0.6849 | 0.6823–0.6879 | 0 | 1 |
| tak | racket/auto | 0.2153 | 0.2143–0.216 | 0 | 1 |
| tak | racket/t2 | 0.3143 | 0.3127–0.3154 | 0 | 1 |
