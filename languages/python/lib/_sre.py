# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""Pattern and Match objects for CPython 3.14's re module. The matcher
itself is egpy's _sre_engine."""
import _sre_engine

MAGIC = 20230612
CODESIZE = 4
MAXREPEAT = 1073741823
MAXGROUPS = 1073741823

_run = _sre_engine.run


def getcodesize():
    return CODESIZE


def ascii_iscased(ch):
    return ch < 128 and (65 <= ch <= 90 or 97 <= ch <= 122)


def ascii_tolower(ch):
    return ch + 32 if 65 <= ch <= 90 else ch


def unicode_iscased(ch):
    return _sre_engine.cased(ch)


def unicode_tolower(ch):
    return _sre_engine.lower(ch)


def compile(pattern, flags, code, groups, groupindex, indexgroup):
    return Pattern(pattern, flags, _sre_engine.code(code), groups, groupindex, indexgroup)


class Template:
    def __init__(self, pattern, parts):
        self.parts = parts

    def expand(self, match):
        parts = self.parts
        empty = parts[0][:0]
        out = [parts[0]]
        for i in range(1, len(parts), 2):
            value = match.group(parts[i])
            out.append(empty if value is None else value)
            out.append(parts[i + 1])
        return empty.join(out)


def template(pattern, parts):
    return Template(pattern, parts)


class Pattern:
    def __init__(self, pattern, flags, code, groups, groupindex, indexgroup):
        self.pattern = pattern
        self.flags = flags
        self._code = code
        self.groups = groups
        self.groupindex = groupindex
        self._indexgroup = indexgroup
        self._isbytes = not isinstance(pattern, str) and pattern is not None

    def _bounds(self, string, pos, endpos):
        if isinstance(string, str):
            if self._isbytes:
                raise TypeError("cannot use a bytes pattern on a string-like object")
        elif not self._isbytes and self.pattern is not None:
            if isinstance(string, (bytes, bytearray, memoryview)):
                raise TypeError("cannot use a string pattern on a bytes-like object")
            raise TypeError(f"expected string or bytes-like object, got {type(string).__name__!r}")
        n = len(string)
        if pos < 0:
            pos = 0
        elif pos > n:
            pos = n
        if endpos < 0:
            endpos = 0
        elif endpos > n:
            endpos = n
        return pos, endpos

    def _match(self, string, pos, endpos, mode):
        pos, endpos = self._bounds(string, pos, endpos)
        found = _run(self._code, string, pos, endpos, mode, self.groups)
        if found is None:
            return None
        return Match(self, string, pos, endpos, found)

    def match(self, string, pos=0, endpos=9223372036854775807):
        return self._match(string, pos, endpos, 0)

    def fullmatch(self, string, pos=0, endpos=9223372036854775807):
        return self._match(string, pos, endpos, 1)

    def search(self, string, pos=0, endpos=9223372036854775807):
        return self._match(string, pos, endpos, 2)

    def finditer(self, string, pos=0, endpos=9223372036854775807):
        pos, endpos = self._bounds(string, pos, endpos)
        code, groups = self._code, self.groups
        mode = 2
        while pos <= endpos:
            found = _run(code, string, pos, endpos, mode, groups)
            if found is None:
                return
            yield Match(self, string, pos, endpos, found)
            pos = found[2]
            # After an empty match, the next one may not be empty at the same place.
            mode = 6 if found[1] == found[2] else 2

    def findall(self, string, pos=0, endpos=9223372036854775807):
        groups = self.groups
        if groups == 0:
            return [m.group() for m in self.finditer(string, pos, endpos)]
        empty = string[:0]
        if groups == 1:
            return [m.group(1) if m.group(1) is not None else empty
                    for m in self.finditer(string, pos, endpos)]
        return [tuple(empty if g is None else g for g in m.groups())
                for m in self.finditer(string, pos, endpos)]

    def scanner(self, string, pos=0, endpos=9223372036854775807):
        return Scanner(self, string, pos, endpos)

    def _replacer(self, repl):
        if callable(repl):
            return repl
        slash = "\\" if isinstance(repl, str) else b"\\"
        if slash not in repl:
            return lambda match: repl
        import re
        return re._compile_template(self, repl).expand

    def subn(self, repl, string, count=0):
        replace = self._replacer(repl)
        out = []
        last = 0
        n = 0
        for match in self.finditer(string):
            if count and n >= count:
                break
            start, end = match.span()
            out.append(string[last:start])
            out.append(replace(match))
            last = end
            n += 1
        out.append(string[last:])
        return string[:0].join(out), n

    def sub(self, repl, string, count=0):
        return self.subn(repl, string, count)[0]

    def split(self, string, maxsplit=0):
        out = []
        last = 0
        n = 0
        for match in self.finditer(string):
            if maxsplit and n >= maxsplit:
                break
            start, end = match.span()
            out.append(string[last:start])
            out.extend(match.groups())
            last = end
            n += 1
        out.append(string[last:])
        return out

    def __repr__(self):
        return f"re.compile({self.pattern!r})"

    def __eq__(self, other):
        return (isinstance(other, Pattern) and self.pattern == other.pattern
                and self.flags == other.flags)

    def __hash__(self):
        return hash((self.pattern, self.flags))

    def __copy__(self):
        return self

    def __deepcopy__(self, memo):
        return self

    def __class_getitem__(cls, item):
        return cls

    def __reduce__(self):
        import re
        return re._compile, (self.pattern, self.flags)


class Scanner:
    def __init__(self, pattern, string, pos, endpos):
        self.pattern = pattern
        self._string = string
        self._pos, self._endpos = pattern._bounds(string, pos, endpos)
        self._advance = False

    def _next(self, mode):
        pattern = self.pattern
        if self._pos > self._endpos:
            return None
        found = _run(pattern._code, self._string, self._pos, self._endpos,
                     mode + (4 if self._advance else 0), pattern.groups)
        if found is None:
            self._pos = self._endpos + 1
            return None
        self._advance = found[1] == found[2]
        match = Match(pattern, self._string, self._pos, self._endpos, found)
        self._pos = found[2]
        return match

    def match(self):
        return self._next(0)

    def search(self):
        return self._next(2)


class Match:
    def __init__(self, pattern, string, pos, endpos, found):
        self.re = pattern
        self.string = string
        self.pos = pos
        self.endpos = endpos
        self._found = found
        index = found[0]
        self.lastindex = index if index > 0 else None

    @property
    def lastgroup(self):
        index = self.lastindex
        if index is None or index >= len(self.re._indexgroup) + 1:
            return None
        names = self.re._indexgroup
        return names[index] if index < len(names) else None

    def _index(self, group):
        if isinstance(group, int):
            if 0 <= group <= self.re.groups:
                return group
        else:
            try:
                return self.re.groupindex[group]
            except (KeyError, TypeError):
                pass
        raise IndexError("no such group")

    def span(self, group=0):
        i = self._index(group)
        found = self._found
        if i == 0:
            return found[1], found[2]
        start, end = found[1 + 2 * i], found[2 + 2 * i]
        if start < 0 or end < 0:
            return -1, -1
        return start, end

    def start(self, group=0):
        return self.span(group)[0]

    def end(self, group=0):
        return self.span(group)[1]

    @property
    def regs(self):
        return tuple(self.span(i) for i in range(self.re.groups + 1))

    def _group(self, group, default=None):
        start, end = self.span(group)
        if start < 0:
            return default
        return self.string[start:end]

    def group(self, *groups):
        if not groups:
            return self._group(0)
        if len(groups) == 1:
            return self._group(groups[0])
        return tuple(self._group(g) for g in groups)

    def __getitem__(self, group):
        return self._group(group)

    def groups(self, default=None):
        return tuple(self._group(i, default) for i in range(1, self.re.groups + 1))

    def groupdict(self, default=None):
        return {name: self._group(index, default) for name, index in self.re.groupindex.items()}

    def expand(self, template):
        import re
        return re._compile_template(self.re, template).expand(self)

    def __bool__(self):
        return True

    def __copy__(self):
        return self

    def __deepcopy__(self, memo):
        return self

    def __class_getitem__(cls, item):
        return cls

    def __repr__(self):
        return f"<re.Match object; span={self.span()!r}, match={self.group()!r}>"
