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

    def icc(self):
        kind, count, offset = self.tags[34675]
        assert kind == 7 and count > 128
        profile_at, = self.read("I", offset)
        profile = self.data[profile_at:profile_at + count]
        assert len(profile) == count and profile[36:40] == b"acsp"
        return profile


if __name__ == "__main__":
    new, control = map(TIFF, sys.argv[1:3])
    assert (new.width, new.height) == (control.width, control.height) == (768, 512)
    narrow = control.row(256, 8)
    deep = new.row(256, 16)
    print(f"768×512 · unsigned RGB16 · embedded ICC {len(new.icc())} bytes")
    for index, label in enumerate("RGB"):
        ixs = range(8 * 3 + index, 760 * 3 + index, 3)
        bins = defaultdict(set)
        for i in ixs:
            bins[narrow[i]].add(deep[i])
        distinct = len({deep[i] for i in ixs})
        recovered = sum(len(values) > 1 for values in bins.values())
        assert distinct > 256 and recovered > 50
        print(f"{label}: {distinct} levels vs {len(bins)} at 8-bit; {recovered} 8-bit bins have multiple original levels")

    if len(sys.argv) == 4:
        edited = TIFF(sys.argv[3])
        assert (edited.width, edited.height) == (768, 512)
        assert edited.icc() == new.icc()
        assert not ({34853, 34665, 271, 272, 306, 315} & set(edited.tags))
        actual = edited.row(256, 16)

        def smooth(edge0, edge1, value):
            t = min(1, max(0, (value - edge0) / (edge1 - edge0)))
            return t * t * (3 - 2 * t)

        def luma(rgb):
            return sum(x * y for x, y in zip(rgb, (0.2126, 0.7152, 0.0722)))

        def to_linear(c):
            c = max(0.0, c)
            return c / 12.92 if c < 0.04045 else ((c + 0.055) / 1.055) ** 2.4

        def to_encoded(c):
            c = max(0.0, c)
            return c * 12.92 if c < 0.0031308 else 1.055 * c ** (1 / 2.4) - 0.055

        def expected(pixel):
            # Independent numeric check using the fixed nine-slider smoke recipe:
            # white balance gains and exposure act on linear light.
            temp, tint = 0.12, -0.07
            gain = (2 ** (temp * 0.60 - tint * 0.18), 2 ** (tint * 0.35), 2 ** (-temp * 0.60 - tint * 0.18))
            norm = luma(gain)
            rgb = [to_encoded(to_linear(value / 65535) * g / norm * 2 ** (7 / 50))
                   for value, g in zip(pixel, gain)]
            gray = luma(rgb)
            contrast = [((gray + (x - gray) * 0.76) - 0.42) * (1 - 0.18 * 0.65) + 0.42
                        for x in rgb]
            y = luma(contrast)
            endpoints = (-0.34 * smooth(0.5, 1, y) * 0.28
                         + 0.14 * (1 - smooth(0, 0.5, y)) * 0.22
                         - 0.07 * smooth(0.72, 1, y) * 0.24
                         + 0.09 * (1 - smooth(0, 0.28, y)) * 0.20)
            return tuple(round(min(1, max(0, x + endpoints)) * 65535) for x in contrast)

        bins = [defaultdict(set) for _ in range(3)]
        errors = [[], [], []]
        for i in range(8 * 3, 760 * 3, 3):
            predicted = expected(deep[i:i + 3])
            for c in range(3):
                bins[c][tuple(narrow[i:i + 3])].add(actual[i + c])
                errors[c].append(abs(predicted[c] - actual[i + c]))
        print("Same ICC for edited RGB16 · compatible with independent tone calculation")
        for c, label in enumerate("RGB"):
            levels = len(set(actual[8 * 3 + c:760 * 3 + c:3]))
            recovered = sum(len(values) > 1 for values in bins[c].values())
            maximum = max(errors[c])
            assert levels > 256 and recovered > 50
            # Allow less than 1/4 of one 8-bit level for color-management rounding.
            assert maximum <= 64
            print(f"{label}: {levels} edited levels; {recovered} shared 8-bit RGB bins split; max color error {maximum}/65535")
