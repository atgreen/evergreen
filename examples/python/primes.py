# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""A generator, a class with special methods and an exception."""


def primes():
    found = []
    candidate = 2
    while True:
        if all(candidate % p for p in found if p * p <= candidate):
            found.append(candidate)
            yield candidate
        candidate += 1


class Sieve:
    def __init__(self, limit):
        self.limit = limit

    def __iter__(self):
        for p in primes():
            if p > self.limit:
                return
            yield p

    def __len__(self):
        return sum(1 for _ in self)

    def __repr__(self):
        return f"Sieve({self.limit})"


sieve = Sieve(50)
print(sieve, len(sieve), list(sieve)[-3:])
try:
    print(list(Sieve("fifty")))
except TypeError as error:
    print("TypeError:", error)
