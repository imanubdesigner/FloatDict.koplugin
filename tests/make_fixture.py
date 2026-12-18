#!/usr/bin/env python3
"""Regenerate the StarDict fixtures used by tests/run.sh.

Usage (from the repository root):
    python3 tests/make_fixture.py [OUTPUT_DIR]      # default: tests/fixtures

Produces two tiny dictionaries:
    dz/     "Fixture fixture h"  dictzip (.dict.dz, chlen 64), .syn, sametypesequence=h
    plain/  "Fixture fixture x"  plain .dict, no .syn,            sametypesequence=x
"""
import os
import struct
import sys
import zlib

CHLEN = 64


def stardict_key(word: bytes):
    """stardict_strcmp: ASCII-caseless primary order, strcmp tiebreak."""
    folded = bytes(c + 32 if 65 <= c <= 90 else c for c in word)
    return (folded, word)


def write_dict(outdir, entries, syns, bookname, seqtype, dz):
    os.makedirs(outdir, exist_ok=True)
    entries = sorted(entries, key=lambda e: stardict_key(e[0].encode()))  # stable
    data = b""
    idx = b""
    for word, text in entries:
        payload = text.encode()
        idx += word.encode() + b"\0" + struct.pack(">II", len(data), len(payload))
        data += payload
    words = [w for w, _ in entries]

    syn_blob = b""
    ordered_syns = sorted(syns, key=lambda s: stardict_key(s[0].encode()))
    for form, target in ordered_syns:
        syn_blob += form.encode() + b"\0" + struct.pack(">I", words.index(target))

    base = os.path.join(outdir, "fixture")
    with open(base + ".idx", "wb") as f:
        f.write(idx)
    if syn_blob:
        with open(base + ".syn", "wb") as f:
            f.write(syn_blob)
    if dz:
        with open(base + ".dict.dz", "wb") as f:
            f.write(make_dictzip(data))
    else:
        with open(base + ".dict", "wb") as f:
            f.write(data)

    lines = [
        "StarDict's dict ifo file",
        "version=2.4.2",
        f"bookname={bookname}",
        f"wordcount={len(entries)}",
    ]
    if syn_blob:
        lines.append(f"synwordcount={len(ordered_syns)}")
    lines += [f"idxfilesize={len(idx)}", f"sametypesequence={seqtype}"]
    with open(base + ".ifo", "w", encoding="utf-8") as f:
        f.write("\n".join(lines) + "\n")


def make_dictzip(data: bytes) -> bytes:
    comp = zlib.compressobj(9, zlib.DEFLATED, -15)
    chunks = []
    for i in range(0, len(data), CHLEN):
        chunks.append(comp.compress(data[i:i + CHLEN]) + comp.flush(zlib.Z_FULL_FLUSH))
    tail = comp.flush(zlib.Z_FINISH)
    sizes = [len(c) for c in chunks]
    ra = struct.pack("<HHH", 1, CHLEN, len(sizes)) + b"".join(struct.pack("<H", s) for s in sizes)
    extra = b"RA" + struct.pack("<H", len(ra)) + ra
    header = b"\x1f\x8b\x08\x04" + b"\0\0\0\0" + b"\x02\xff" + struct.pack("<H", len(extra)) + extra
    trailer = struct.pack("<II", zlib.crc32(data) & 0xFFFFFFFF, len(data) & 0xFFFFFFFF)
    return header + b"".join(chunks) + tail + trailer


def main():
    out = sys.argv[1] if len(sys.argv) > 1 else os.path.join(os.path.dirname(__file__), "fixtures")

    write_dict(
        os.path.join(out, "dz"),
        entries=[
            ("apple", "<b>apple</b>: a fruit."),
            ("book", "<b>book</b>: bound pages, distinct from the capitalized entry."),
            ("book", "<b>book</b> (2): a second entry with the same headword."),
            ("Book", "<b>Book</b>: the capitalized entry."),
            ("zebra", "<b>zebra</b>: a striped animal."),
            ("яблуко", "<b>яблуко</b>: apple (Ukrainian)."),
        ],
        syns=[("apples", "apple"), ("books", "book"), ("яблуками", "яблуко"), ("зебра", "zebra")],
        bookname="Fixture fixture h", seqtype="h", dz=True,
    )

    write_dict(
        os.path.join(out, "plain"),
        entries=[
            ("cat", "<k>cat</k>kit<tr>kaet</tr> &amp; <b>feline</b>"),
            ("dog", "<k>dog</k>pes &lt;canine&gt;"),
        ],
        syns=[],
        bookname="Fixture fixture x", seqtype="x", dz=False,
    )


if __name__ == "__main__":
    main()
