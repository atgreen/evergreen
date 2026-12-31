# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
"""_tokenize for egpy. tokenize.py imports this module at load time and
uses TokenizerIter only when it is asked for tokens. egpy's own lexer
does not record the exact text and end of each token, so tokenizing
through this module is not supported yet."""


class TokenizerIter:
    def __init__(self, source, *, extra_tokens=False, encoding=None):
        raise NotImplementedError("egpy cannot tokenize Python source for the tokenize module yet")

    def __iter__(self):
        return self

    def __next__(self):
        raise StopIteration
