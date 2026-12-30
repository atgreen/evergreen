# SPDX-License-Identifier: GPL-3.0-or-later WITH Classpath-exception-2.0
import sys

# Split on exactly the separators the other counters use, so other
# Unicode spaces stay inside words.
text = sys.stdin.read()
for separator in "\r\t\n":
    text = text.replace(separator, " ")

counts = {}
for word in text.split(" "):
    if word:
        counts[word] = counts.get(word, 0) + 1

for word in sorted(counts):
    print(word, counts[word])
