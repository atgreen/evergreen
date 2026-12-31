## 9dbec530d230, first script launch
Median start-to-exit ms for one input (median absolute deviation in parentheses).

| Program | auto | racket |
| --- | ---: | ---: |
| sum | 350.3 (7.8) | 300.43 (4.7) |
| sumfp | 349.23 (7.1) | 303.37 (10) |
| fib | 350.61 (3.5) | 299.22 (6.7) |
| fibfp | 352.27 (9.5) | 308.46 (3.9) |
| tak | 357.19 (6.6) | 298.87 (5.8) |
| ctak | 356.14 (7.2) | 306.43 (7.1) |
| cpstak | 372.75 (8.3) | 303.91 (5.9) |
| deriv | 370 (8.2) | 302.17 (4.8) |
| diviter | 344.61 (6.7) | 308.22 (4) |
| divrec | 349.45 (4) | 303.62 (3.7) |
| array1 | 354.09 (6.9) | 299.61 (9) |
| nqueens | 354.42 (5.5) | 300.44 (7.7) |
| primes | 401.34 (6.3) | 306.61 (3.2) |
| pnpoly | 382.32 (2.8) | 313.23 (6.3) |
| fft | 375.36 (4.6) | 318.41 (5.8) |
| mbrot | 372.38 (5.7) | 314.03 (5.5) |
| string | 365.32 (3.4) | 306.33 (6.3) |
| parsing | 846.95 (7.4) | 428.09 (12) |
| read1 | 407.43 (7.2) | 312.98 (5.6) |
| scheme | 696.78 (7.6) | 569.55 (8.6) |

Ratios above 1 favor the denominator. Wins and losses count median times.

| Scope | Ratio | Geometric mean | 95% bootstrap interval | Wins | Losses |
| --- | --- | ---: | ---: | ---: | ---: |
| All 20 | racket/auto | 0.8174 | 0.8108–0.8232 | 0 | 20 |
| sum | racket/auto | 0.8576 | 0.831–0.8929 | 0 | 1 |
| sumfp | racket/auto | 0.8687 | 0.8331–0.9046 | 0 | 1 |
| fib | racket/auto | 0.8534 | 0.8106–0.8766 | 0 | 1 |
| fibfp | racket/auto | 0.8757 | 0.8458–0.9089 | 0 | 1 |
| tak | racket/auto | 0.8367 | 0.7975–0.8588 | 0 | 1 |
| ctak | racket/auto | 0.8604 | 0.8215–0.8906 | 0 | 1 |
| cpstak | racket/auto | 0.8153 | 0.8019–0.8578 | 0 | 1 |
| deriv | racket/auto | 0.8167 | 0.79–0.8416 | 0 | 1 |
| diviter | racket/auto | 0.8944 | 0.8638–0.9182 | 0 | 1 |
| divrec | racket/auto | 0.8688 | 0.8355–0.8811 | 0 | 1 |
| array1 | racket/auto | 0.8461 | 0.8026–0.8783 | 0 | 1 |
| nqueens | racket/auto | 0.8477 | 0.8096–0.8775 | 0 | 1 |
| primes | racket/auto | 0.764 | 0.7444–0.7836 | 0 | 1 |
| pnpoly | racket/auto | 0.8193 | 0.7979–0.853 | 0 | 1 |
| fft | racket/auto | 0.8483 | 0.8311–0.8765 | 0 | 1 |
| mbrot | racket/auto | 0.8433 | 0.8212–0.8672 | 0 | 1 |
| string | racket/auto | 0.8385 | 0.8146–0.8594 | 0 | 1 |
| parsing | racket/auto | 0.5055 | 0.4898–0.5247 | 0 | 1 |
| read1 | racket/auto | 0.7682 | 0.736–0.7864 | 0 | 1 |
| scheme | racket/auto | 0.8174 | 0.7976–0.836 | 0 | 1 |

## 9dbec530d230, repeat script launch
Median start-to-exit ms for one input (median absolute deviation in parentheses).

| Program | auto | racket |
| --- | ---: | ---: |
| sum | 348.94 (6) | 294.74 (6.3) |
| sumfp | 351.23 (5.2) | 306.15 (5.4) |
| fib | 351.6 (8.8) | 302.9 (2.7) |
| fibfp | 358.87 (3.9) | 302.49 (6.2) |
| tak | 353.55 (5.2) | 299.17 (2) |
| ctak | 359.82 (11) | 300.54 (3.6) |
| cpstak | 375.42 (9.4) | 302.61 (8.5) |
| deriv | 373.2 (4) | 307.52 (5.4) |
| diviter | 357.67 (7.4) | 310.9 (5.7) |
| divrec | 349.13 (4.9) | 303.39 (13) |
| array1 | 348.21 (6.3) | 291.69 (7.1) |
| nqueens | 350.52 (4.3) | 305 (6.4) |
| primes | 385.35 (2.6) | 308.67 (6.1) |
| pnpoly | 369.88 (3.6) | 309.36 (8.3) |
| fft | 376.43 (6.8) | 315.16 (8.7) |
| mbrot | 359.79 (6.3) | 306.18 (3.8) |
| string | 366.84 (6) | 309.37 (8.2) |
| parsing | 847.3 (6.4) | 428.45 (9.1) |
| read1 | 406.1 (9) | 312.36 (3.3) |
| scheme | 694.48 (9.4) | 556.79 (9.6) |

Ratios above 1 favor the denominator. Wins and losses count median times.

| Scope | Ratio | Geometric mean | 95% bootstrap interval | Wins | Losses |
| --- | --- | ---: | ---: | ---: | ---: |
| All 20 | racket/auto | 0.8165 | 0.8098–0.8228 | 0 | 20 |
| sum | racket/auto | 0.8447 | 0.821–0.8918 | 0 | 1 |
| sumfp | racket/auto | 0.8717 | 0.8534–0.9019 | 0 | 1 |
| fib | racket/auto | 0.8615 | 0.8308–0.8837 | 0 | 1 |
| fibfp | racket/auto | 0.8429 | 0.8255–0.8917 | 0 | 1 |
| tak | racket/auto | 0.8462 | 0.8191–0.8635 | 0 | 1 |
| ctak | racket/auto | 0.8353 | 0.7945–0.8637 | 0 | 1 |
| cpstak | racket/auto | 0.8061 | 0.7797–0.8433 | 0 | 1 |
| deriv | racket/auto | 0.824 | 0.804–0.8462 | 0 | 1 |
| diviter | racket/auto | 0.8692 | 0.8344–0.9006 | 0 | 1 |
| divrec | racket/auto | 0.869 | 0.8297–0.9093 | 0 | 1 |
| array1 | racket/auto | 0.8377 | 0.7838–0.8729 | 0 | 1 |
| nqueens | racket/auto | 0.8701 | 0.8126–0.8872 | 0 | 1 |
| primes | racket/auto | 0.801 | 0.7666–0.8082 | 0 | 1 |
| pnpoly | racket/auto | 0.8364 | 0.8171–0.8689 | 0 | 1 |
| fft | racket/auto | 0.8372 | 0.8101–0.8887 | 0 | 1 |
| mbrot | racket/auto | 0.851 | 0.8263–0.8749 | 0 | 1 |
| string | racket/auto | 0.8433 | 0.8093–0.8663 | 0 | 1 |
| parsing | racket/auto | 0.5057 | 0.493–0.5259 | 0 | 1 |
| read1 | racket/auto | 0.7692 | 0.7484–0.7923 | 0 | 1 |
| scheme | racket/auto | 0.8017 | 0.7803–0.8265 | 0 | 1 |
