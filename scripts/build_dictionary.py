#!/usr/bin/env python3
"""Rebuild the bundled English dictionary from skywind3000/ECDICT (MIT).

Download ecdict.csv and LICENSE at revision 39cfb9672c0906b63569e0453c2e6abfb9ab182a
from https://github.com/skywind3000/ECDICT, then pass the CSV path here.
"""
import argparse
import csv
import gzip
import re
import shutil
import struct
from pathlib import Path


def bucket(word):
    # One small compressed block per two-letter prefix, plus a catch-all for
    # one-letter words and punctuation in the second position.
    second = ord(word[1]) - 96 if len(word) > 1 and word[1].isalpha() else 0
    return (ord(word[0]) - 97) * 27 + second


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("csv", type=Path)
    source = parser.parse_args().csv
    output = Path(__file__).resolve().parents[1] / "app/assets/dictionary"
    output.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(source.with_name("LICENSE"), output / "LICENSE")
    entries = {}
    inflections = {}
    with source.open(encoding="utf-8-sig", newline="") as data:
        for row in csv.DictReader(data):
            word = row["word"].lower().replace("’", "'")
            if not re.fullmatch("[a-z]+(?:['-][a-z]+)*", word):
                continue
            senses = row["translation"].split(r"\n")
            gloss = r"\n".join(" ".join(s.split()) for s in senses if s.strip())
            if not gloss:
                continue
            # Keep headwords, frequency-listed words and technical terms.
            phonetic = row["phonetic"].strip().replace("ә", "ə")
            if (phonetic or row["tag"] or int(row["bnc"] or 0) or
                    int(row["frq"] or 0) or "[计]" in gloss or "[数]" in gloss):
                if word == row['word'] or word not in entries:
                    entries[word] = (phonetic, gloss)
            elif match := re.search(r"(?:^|/)0:([^/]+)", row["exchange"]):
                inflections[word] = match[1].lower()

    # Store inflected forms as a headword reference instead of duplicating
    # definitions or relying on suffix-stripping rules in the reader.
    for word, base in inflections.items():
        if word not in entries and base in entries and entries[base][1]:
            entries[word] = (base, "")
    blocks = [[] for _ in range(26 * 27)]
    for word, (pronunciation, gloss) in sorted(entries.items()):
        blocks[bucket(word)].append(f"{word}\t{pronunciation}\t{gloss}\n")
    table = bytearray(4 * (len(blocks) + 1))
    for i, lines in enumerate(blocks):
        struct.pack_into("<I", table, i * 4, len(table))
        if lines:
            table.extend(gzip.compress("".join(lines).encode(), mtime=0))
    struct.pack_into("<I", table, len(blocks) * 4, len(table))
    (output / "en-zh.bin").write_bytes(table)
    print(f"{len(entries):,} English entries, {len(table):,} bytes")


if __name__ == "__main__":
    main()
