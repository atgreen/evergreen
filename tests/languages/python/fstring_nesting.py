# f-strings that reuse their own quotes, and template strings.
name, items, d = "Ada", [1, 2, 3], {"k": "v"}
print(f"{name!r:>8}|{d["k"]}|{", ".join(str(i) for i in items)}|{f"{name}"}")
print(f'{f' {name}\n' if name else ''}end', f"{'it\'s'} {"a" + 'b'} {{literal}} {len("}")}")
print(f"""{
    name.upper()
} and {d['k']!s}""", f"{items[0]:{">"}{4}}|", f"{3 + 4 = }", rf"\d{name}\n")
t = t"Hello {name}, you have {len(items):>3} items{d['k']!r}"
print(type(t).__name__, t.strings, t.values, [type(i).__name__ for i in t.interpolations], t.interpolations[1].format_spec, t.interpolations[2].conversion, len(list(t)), type(t"").__name__)
