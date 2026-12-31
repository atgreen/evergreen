# The match statement.
class Point:
    __match_args__ = ("x", "y")
    def __init__(self, x, y): self.x, self.y = x, y
class Color:
    RED = 1
    GREEN = 2
def describe(value):
    match value:
        case 0:
            return "zero"
        case -1 | -2:
            return "small negative"
        case 1.5:
            return "one and a half"
        case "hello" | "hi":
            return "greeting"
        case None:
            return "none"
        case True:
            return "true"
        case Color.RED:
            return "red"
        case []:
            return "empty list"
        case [x]:
            return f"one item {x}"
        case [x, y]:
            return f"pair {x} {y}"
        case [first, *rest] if len(rest) > 3:
            return f"long {first} +{len(rest)}"
        case [first, *middle, last]:
            return f"ends {first} {last} middle {middle}"
        case {"kind": "circle", "r": r}:
            return f"circle {r}"
        case {"kind": kind, **others}:
            return f"shape {kind} {sorted(others)}"
        case Point(x=0, y=0):
            return "origin"
        case Point(x, y) if x == y:
            return f"diagonal {x}"
        case Point(x, y):
            return f"point {x},{y}"
        case int(n) | float(n) if n > 100:
            return f"big number {n}"
        case int() | float() as number:
            return f"number {number}"
        case str(text):
            return f"text {text!r}"
        case (a, b, *_) as whole:
            return "unreachable"
        case {}:
            return "some mapping"
        case _:
            return f"other {type(value).__name__}"
for v in [0, -2, 1.5, "hi", None, True, 1, [], [7], (1, 2), [1, 2, 3, 4, 5], [1, 2, 3], range(3),
          {"kind": "circle", "r": 2}, {"kind": "square", "side": 1, "id": 9}, Point(0, 0), Point(3, 3),
          Point(1, 2), 500, 2.5, 42, "word", b"bytes", {}, {"a": 1}, object(), 3 + 4j, set()]:
    print(describe(v))
def nested(command):
    match command.split():
        case ["go", ("north" | "south") as direction]:
            return "go " + direction
        case ["take", *items] if items:
            return "take " + " and ".join(items)
        case ["quit" | "exit"]:
            return "bye"
        case [verb, {"x": 1}] | [verb]:
            return "verb " + verb
        case other:
            return f"unknown {other}"
for c in ["go north", "go west", "take a b", "take", "quit", "dance", ""]:
    print(nested(c))
match = [1, 2]
match.append(3)
case = match[0]
print(match, case, (lambda match: match + 1)(1))
match (1, (2, 3)):
    case (a, (b, c)):
        print(a + b + c)
match {"p": Point(1, [2, 3])}:
    case {"p": Point(x=1, y=[_, last])}: print("deep", last)
match 3 + 4j:
    case 3 + 4j: print("complex literal")
match "abc":
    case [*chars]: print("a string is not a sequence")
    case str(): print("a string")
