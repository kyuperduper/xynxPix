"""Independently compare our synthetic uncompressed RGB TIFF at 8 vs 16 bits."""
from collections import defaultdict
from pathlib import Path
from struct import unpack_from
import sys


class TIFF:
    def __init__(self, path):
        self.data = Path(path).read_bytes()
        self.order = {"II": "<", "MM": ">"}[self.data[:2].decode("ascii")]
        magic, offset = self.read("HI", 2)
        assert magic == 42
        entries, = self.read("H", offset)
        self.tags = {}
        for i in range(entries):
            p = offset + 2 + 12 * i
            tag, kind, count = self.read("HHI", p)
            assert tag not in self.tags
            self.tags[tag] = (kind, count, p + 8)
        self.width, = self.number(256)
        self.height, = self.number(257)
        self.stride, = self.number(277)
        assert self.stride == 3 and self.number(259) == (1,)
        assert self.number(262) == (2,) and self.number(284) == (1,)

    def read(self, layout, offset):
        return unpack_from(self.order + layout, self.data, offset)

    def number(self, tag):
        kind, count, offset = self.tags[tag]
        n, fmt = {3: (2, "H"), 4: (4, "I")}[kind]
        if n * count > 4:
            offset, = self.read("I", offset)
        return self.read(fmt * count, offset)

    def row(self, y, bit_depth):
        assert self.number(258) == (bit_depth,) * 3
        strip_height, = self.number(278)
        strip, row = divmod(y, strip_height)
        offset = self.number(273)[strip] + row * self.width * 3 * (bit_depth // 8)
        return self.read(("H" if bit_depth == 16 else "B") * self.width * 3, offset)

    def icc_size(self):
        kind, count, offset = self.tags[34675]
        assert kind == 7 and count > 128
        profile_at, = self.read("I", offset)
        assert self.data[profile_at + 36:profile_at + 40] == b"acsp"
        return count


if __name__ == "__main__":
    new, control = map(TIFF, sys.argv[1:3])
    assert (new.width, new.height) == (control.width, control.height) == (768, 512)
    narrow = control.row(256, 8)
    deep = new.row(256, 16)
    print(f"768×512 · unsigned RGB16 · embedded ICC {new.icc_size()} bytes")
    for index, label in enumerate("RGB"):
        ixs = range(8 * 3 + index, 760 * 3 + index, 3)
        bins = defaultdict(set)
        for i in ixs:
            bins[narrow[i]].add(deep[i])
        distinct = len({deep[i] for i in ixs})
        recovered = sum(len(values) > 1 for values in bins.values())
        assert distinct > 256 and recovered > 50
        print(f"{label}: {distinct} levels vs {len(bins)} at 8-bit; {recovered} 8-bit bins have multiple original levels")
