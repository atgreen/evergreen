def make_adder(n):
    def add(x):
        return n + (x or 2)
    return add

add40 = make_adder(40)
print(add40(0), add40(3))
