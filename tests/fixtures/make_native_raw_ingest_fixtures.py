"""Create deterministic, personal-data-free CFA DNG fixtures. No image dependencies."""
import argparse
import binascii
from pathlib import Path
import struct
import zlib

# Below the native decoder's supported sensor dimensions, some macOS
# versions reject a structurally sound Bayer file before reading its geometry.
W, H = 768, 512

def pack(form, *args):
    return struct.pack('<' + form, *args)

def dng(orientation, tonal_ramp=False, scene=None):
    # Baseline Bayer payload: narrow bright red rectangle at the top-left,
    # cyan square near the lower right, different blue/green slopes elsewhere.
    cfa = (0, 1, 1, 2)
    def cell(x, y):
        if scene is not None:
            return scene((x + 0.5) / W, (y + 0.5) / H)[cfa[(y % 2) * 2 + x % 2]]
        if tonal_ramp:
            # Same values across each Bayer row give a neutral sensor ramp.
            # There are more than 256 possible samples before development.
            return 128 + 4*x
        channel = cfa[(y % 2)*2 + x % 2]
        x, y = int(x * 144 / W), int(y * 96 / H)
        if 24 < x < 52 and 17 < y < 38:
            return (3598, 330, 162)[channel]
        if 73 < x < 105 and 50 < y < 78:
            return (350, 2370, 3530)[channel]
        return (370 + 9*x, 401 + 14*y, 310 + 5*x + 9*y)[channel]
    data = pack('H' * (W*H), *(cell(x,y) for y in range(H) for x in range(W)))
    one = pack('II',1,1)
    matrix = pack('ii' * 9, 6880,10000, -1750,10000, -700,10000,
                  -3200,10000, 11200,10000, 2075,10000,
                   140,10000, 670,10000, 4370,10000)
    fields = {
        254: (4, 1, pack('I',0)),           # full-size subfile
        256: (4, 1, pack('I',W)),
        257: (4, 1, pack('I',H)),
        258: (3, 1, pack('H',16)),          # 12-bit sample in a 16-bit slot
        259: (3, 1, pack('H',1)),           # uncompressed
        262: (3, 1, pack('H',32803)),       # CFA plane
        271: (2, 8, b'Fixture\0'),
        272: (2, 11, b'Bayer DNG1\0'),
        273: (4, 1, None),                 # strip data offset, patched below
        274: (3, 1, pack('H',orientation)),
        277: (3, 1, pack('H',1)),
        278: (4, 1, pack('I',H)),
        279: (4, 1, pack('I',len(data))),
        284: (3, 1, pack('H',1)),
        33421: (3, 2, pack('HH',2,2)),
        33422: (1, 4, bytes(cfa)),
        34853: (4, 1, None),                 # synthetic GPS IFD, patched below
        50706: (1, 4, bytes((1,4,0,0))),    # DNG version
        50707: (1, 4, bytes((1,1,0,0))),    # backward version
        50708: (2, 20, b'Fixture Bayer DNG1\x00\x00'),
        50710: (1, 3, bytes((0,1,2))),      # CFA plane colors
        50711: (3, 1, pack('H',1)),
        50713: (3, 2, pack('HH',1,1)),
        50714: (5, 1, pack('II',128,1)),
        50717: (4, 1, pack('I',4095)),
        50718: (5, 2, one + one),
        50719: (4, 2, pack('II',0,0)),
        50720: (4, 2, pack('II',W,H)),
        50721: (10, 9,matrix),
        50728: (5, 3, one * 3),             # as-shot neutral RGB
        50778: (3, 1, pack('H',21)),         # D65
        50829: (4, 4, pack('IIII',0,0,H,W))
    }
    header = b'II' + pack('HIH',42,8,len(fields))
    shape = len(header) + 12*len(fields) + 4
    chunks = bytearray()
    table = bytearray()
    placeholders = {}
    for tag,(kind,count,value) in sorted(fields.items()):
        table.extend(pack('HHI',tag,kind,count))
        if value is None:
            placeholders[tag] = len(table)
            table.extend(b'\0' * 4)
        elif len(value) > 4:
            if len(chunks) % 2: chunks.extend(b'\0')
            table.extend(pack('I',shape+len(chunks)))
            chunks.extend(value)
        else:
            table.extend(value.ljust(4,b'\0'))
    if len(chunks) % 2: chunks.extend(b'\0')
    gps_start = shape + len(chunks)
    gps_rational_start = gps_start + 2 + 5 * 12 + 4
    gps_ifd = pack('H',5)
    gps_ifd += pack('HHI',0,1,4) + bytes((2,3,0,0))
    gps_ifd += pack('HHI',1,2,2) + b'N\0\0\0'
    gps_ifd += pack('HHII',2,5,3,gps_rational_start)
    gps_ifd += pack('HHI',3,2,2) + b'E\0\0\0'
    gps_ifd += pack('HHII',4,5,3,gps_rational_start+24)
    # Fixed synthetic values; no person's location/source is involved.
    gps_ifd += pack('I',0) + pack('I'*12,1,1,2,1,3,1,4,1,5,1,6,1)
    chunks.extend(gps_ifd)
    if len(chunks) % 2: chunks.extend(b'\0')
    for tag, value in {273: shape+len(chunks), 34853: gps_start}.items():
        place = placeholders[tag]
        table[place:place+4] = pack('I',value)
    return header + table + pack('I',0) + chunks + data

def synthetic_group(x, y):
    # Four diagram actors drawn into a Bayer scene. They are not real people or
    # material for measuring facial-detection accuracy. Keep the center row
    # and the surrounding gradients well away from sensor clipping.
    base = (510 + int(x * 1130), 710 + int(y * 780), 925 + int(x * 675))
    shirts = [(1930, 750, 490), (520, 1770, 1680), (1630, 1260, 510), (820, 800, 2010)]
    for cx, shirt in zip((.15, .38, .61, .84), shirts):
        dx, dy = x - cx, y - .42
        if abs(dx) < .096 and .485 < y < .81:
            base = shirt
        if (dx/.074)**2 + (dy/.105)**2 < 1:
            base = (2410 + int(dx * 540), 1510 + int(y * 305), 1120 + int(x * 460))
            if y < .36:
                base = (485, 422, 390)
            if (abs(abs(dx) - .027) < .007 and abs(dy - .003) < .009):
                base = (402, 392, 349)
            if abs(dx) < .023 and .459 < y < .470:
                base = (1160, 760, 660)
    return base

def png():
    def chunk(tag, data):
        joined = tag + data
        return struct.pack('>I',len(data)) + joined + struct.pack('>I',binascii.crc32(joined))
    return (b'\x89PNG\x0d\x0a\x1a\x0a' +
            chunk(b'IHDR',struct.pack('>IIBBBBB',2,2,8,2,0,0,0)) +
            chunk(b'IDAT',zlib.compress(bytes((0,228,47,128,120,218,9,0,12,191,246,47,51,88)))) +
            chunk(b'IEND',b''))

if __name__ == '__main__':
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument('output', type=Path)
    path = cli.parse_args().output
    path.mkdir(parents=True,exist_ok=True)
    for name, blob in {
        'bayer-upright.dng': dng(1),
        'bayer-ramp.dng': dng(1, tonal_ramp=True),
        'bayer-portrait.dng': dng(6),
        'bayer-synthetic-group.dng': dng(1, scene=synthetic_group),
        'truncated-sensor.dng': dng(1)[:36],
        'disguised-raster.dng': png(),
        'ordinary-raster.png': png(),
    }.items():
        (path/name).write_bytes(blob)
