import json
import os
import unittest
from datetime import datetime, timedelta, timezone
from unittest.mock import patch

from meteosat import MeteosatSource, parse_cap
from monitoring import UkraineBoundary


CAP = b'''<alert xmlns="urn:oasis:names:tc:emergency:cap:1.2"><status>Actual</status><info><area>
<polygon>50.45,30.52 50.46,30.52 50.46,30.53 50.45,30.53 50.45,30.52</polygon></area></info></alert>'''


class MeteosatTests(unittest.TestCase):
    def test_catalog_geometry_is_never_used_as_a_fire_detection(self):
        now = datetime(2026, 12, 10, 12, tzinfo=timezone.utc)
        catalog = {'features': [{'id': 'product', 'geometry': {'coordinates': [0, 0]},
            'properties': {'date': '2026-12-10T11:40:00Z/2026-12-10T11:50:00Z', 'links': {'sip-entries': []}}}]}
        source = MeteosatSource(fetch=lambda url: json.dumps(catalog).encode(), clock=lambda: now)
        with patch.dict(os.environ, {'EUMETSAT_CONSUMER_KEY': '', 'EUMETSAT_CONSUMER_SECRET': ''}):
            source.poll()
        self.assertEqual(source.metadata['catalog_status'], 'available')
        self.assertEqual(source.metadata['status'], 'credentials_missing')
        self.assertEqual(source.observations(), [])

    def test_cap_parser_filters_test_alerts_and_rejects_entities(self):
        records = parse_cap(CAP, 'product', '2026-12-10T11:50:00Z', UkraineBoundary())
        self.assertEqual(len(records), 1)
        self.assertEqual(records[0]['source_id'], 'meteosat')
        self.assertEqual(records[0]['confidence'], 'unknown')
        self.assertEqual(parse_cap(CAP.replace(b'Actual', b'Test'), 'product', '2026-12-10T11:50:00Z', UkraineBoundary()), [])
        with self.assertRaises(ValueError):
            parse_cap(b'<!DOCTYPE alert>' + CAP, 'product', '2026-12-10T11:50:00Z', UkraineBoundary())

    def test_verified_cap_is_kept_as_stale_when_source_fails(self):
        now = datetime(2026, 12, 10, 12, tzinfo=timezone.utc)
        catalog = {'features': [{'id': 'product', 'properties': {'date': '2026-12-10T11:40:00Z/2026-12-10T11:50:00Z',
            'links': {'sip-entries': [{'title': 'product.xml', 'href': 'https://api.eumetsat.int/product.xml'}]}}}]}
        source = MeteosatSource(fetch=lambda url: json.dumps(catalog).encode(), clock=lambda: now)
        with patch.dict(os.environ, {'EUMETSAT_CONSUMER_KEY': 'test-key', 'EUMETSAT_CONSUMER_SECRET': 'test-secret'}), \
                patch.object(source, '_token', return_value='test-token'), patch('meteosat.authenticated_fetch', return_value=CAP):
            source.poll()
        self.assertEqual(source.metadata['status'], 'ready')
        self.assertEqual(len(source.observations()), 1)
        now += timedelta(minutes=11)
        source.fetch = lambda url: b'not json'
        source.poll()
        self.assertEqual(source.metadata['status'], 'unavailable')
        self.assertTrue(source.observations()[0]['source_stale'])
        self.assertNotIn('test-secret', json.dumps(source.metadata))


if __name__ == '__main__':
    unittest.main()
