import unittest

from vector_geography import decode_tile, geometry_paths


def encode_varint(value):
    out = bytearray()
    while value >= 128:
        out.append((value & 127) | 128)
        value >>= 7
    out.append(value)
    return bytes(out)


def field(number, value):
    if isinstance(value, bytes):
        return encode_varint(number * 8 + 2) + encode_varint(len(value)) + value
    return encode_varint(number * 8) + encode_varint(value)


class VectorGeographyTests(unittest.TestCase):
    def test_standard_mvt_polygon_and_properties(self):
        commands = [9, 2, 2, 26, 18, 0, 0, 18, 17, 0, 15]
        feature = field(1, 123) + field(2, b'\x00\x00') + field(3, 3) + field(4, b''.join(map(encode_varint, commands)))
        layer = field(15, 2) + field(1, b'land') + field(2, feature) + field(3, b'kind') + field(4, field(1, b'forest')) + field(5, 4096)
        decoded = decode_tile(field(3, layer))['land']['features'][0]
        self.assertEqual(decoded['properties'], {'kind': 'forest'})
        self.assertEqual(decoded['paths'], [[[1, 1], [10, 1], [10, 10], [1, 10], [1, 1]]])
        self.assertTrue(decoded['has_id'])

    def test_malformed_geometry_is_rejected(self):
        with self.assertRaises(ValueError):
            geometry_paths([9, 2])
        with self.assertRaises(ValueError):
            decode_tile(b'not a vector tile')


if __name__ == '__main__':
    unittest.main()
