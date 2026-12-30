# Control flow, truth and comparisons.
def classify(n):
    if n < 0:
        return "negative"
    elif n == 0:
        return "zero"
    elif n < 10:
        return "small"
    else:
        return "large"

print([classify(n) for n in (-5, 0, 3, 99)])

total = 0
i = 0
while i < 10:
    i += 1
    if i % 2:
        continue
    if i > 8:
        break
    total += i
else:
    print("no break")
print(total, i)

for x in range(3):
    pass
else:
    print("for else ran", x)

found = None
for word in ["apple", "banana", "cherry"]:
    if word.startswith("b"):
        found = word
        break
else:
    found = "none"
print(found)

# Nested loops with break and continue
pairs = []
for a in range(4):
    for b in range(4):
        if b > a:
            break
        if (a + b) % 2:
            continue
        pairs.append((a, b))
print(pairs)

# Chained comparisons evaluate the middle operand once.
calls = []
def mid():
    calls.append("mid")
    return 5
print(1 < mid() < 10, 1 < mid() > 10, calls)
print(1 < 2 < 3 < 4, 3 > 2 > 2, 1 == 1.0 == True)

# Truth of many values
values = [0, 1, -1, 0.0, 2.5, "", "a", [], [0], (), (0,), {}, {0: 0}, set(), None, True, False, range(0), range(2)]
print([bool(v) for v in values])
print([not v for v in values])

# Conditional expression and boolean values
x = 7
print("odd" if x % 2 else "even", x > 3 and x < 10, x < 3 or x > 5)
print(not 0, not "a", (0 or "") or [], 3 and 0)

# Big integers stay exact
print(2 ** 100, -(2 ** 70) // 3, (2 ** 64) % 7, 10 ** 20 + 1 - 10 ** 20)
n = 9223372036854775807
print(n + 1, n * n, -n - 2)

# Range loops with bounds that are not small integers
for k in range(n, n + 3):
    print(k, end=" ")
print()
for k in range(10, 0, -3):
    print(k, end=" ")
print()
for k in range(3, 3):
    print("never")

# Loop variables are visible after the loop
for last in range(5):
    pass
print(last)

def countdown(n):
    out = []
    while n:
        out.append(n)
        n -= 1
    return out
print(countdown(5))

# Identity
a = [1]
b = a
print(a is b, a is not [1], None is None, a == [1])

# Walrus
data = [1, 2, 3, 4]
if (n := len(data)) > 3:
    print("long", n)
print([y for x in data if (y := x * x) > 4])
