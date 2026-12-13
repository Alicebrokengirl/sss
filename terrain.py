"""Sample Terrarium elevation tiles at the centres of the model grid (metres)."""

from concurrent.futures import ThreadPoolExecutor
from functools import lru_cache
from io import BytesIO
from math import asinh, ceil, floor, pi, radians, tan

from monitoring import fetch_bytes


ZOOM = 12
SIZE = 256
SOURCE = 'AWS Terrain Tiles · Terrarium'


def pixel(lon, lat):
    scale = SIZE * (1 << ZOOM)
    return ((lon + 180) / 360 * scale - .5,
            (1 - asinh(tan(radians(lat))) / pi) * scale / 2 - .5)


@lru_cache(maxsize=48)
def load_tile(key):
    from PIL import Image

    x, y = key
    raw = fetch_bytes(f'https://s3.amazonaws.com/elevation-tiles-prod/terrarium/{ZOOM}/{x}/{y}.png')
    with Image.open(BytesIO(raw), formats=['PNG']) as image:
        if image.size != (SIZE, SIZE):
            raise ValueError('Unexpected DEM dimensions')
        return image.convert('RGB').tobytes()


def grid_heights(frame, cell, loader=load_tile):
    """Bilinear sampling across tile seams. A partial DEM is never used."""
    columns, rows = ceil(frame.width / cell), ceil(frame.height / cell)
    samples = {}
    keys = set()
    for col in range(columns):
        for row in range(rows):
            x, y = pixel(*frame.unproject((col + .5) * cell, (row + .5) * cell))
            samples[col, row] = x, y
            for i in (floor(x), floor(x)+1):
                for j in (floor(y), floor(y)+1):
                    keys.add((i // SIZE, j // SIZE))
    with ThreadPoolExecutor(max_workers=4) as workers:
        tiles = dict(zip(keys, workers.map(loader, keys)))

    def height(i, j):
        offset = 3 * ((j % SIZE) * SIZE + i % SIZE)
        r, g, b = tiles[i // SIZE, j // SIZE][offset:offset+3]
        value = r * 256 + g + b / 256 - 32768
        if not -500 <= value <= 9000:
            raise ValueError('Missing DEM sample')
        return value

    heights = {}
    for key, (x, y) in samples.items():
        i, j = floor(x), floor(y)
        u, v = x - i, y - j
        heights[key] = (1-v) * ((1-u)*height(i,j) + u*height(i+1,j)) + v * ((1-u)*height(i,j+1) + u*height(i+1,j+1))
    return heights


def with_terrain(village, frame, cell):
    try:
        heights = grid_heights(frame, cell)
    except (ImportError, OSError, ValueError, SyntaxError):
        return village, {'status': 'flat', 'source': SOURCE}
    return {**village, 'elevation_m': heights}, {
        'status': 'available', 'source': SOURCE,
        'min_m': round(min(heights.values()), 1), 'max_m': round(max(heights.values()), 1),
        'profile_m': [round(heights[col, ceil(frame.height / cell)//2], 1)
                      for col in range(ceil(frame.width / cell))],
    }
