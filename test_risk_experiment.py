import json
import unittest
from datetime import date

from risk_experiment import REPORT, examples, metrics, select_threshold


class RiskExperimentTests(unittest.TestCase):
    def test_september_labels_cannot_change_threshold_selection(self):
        rows = [('site', date(2012, month, day), (day, 50, 12, 1), 0, int(day > 5))
                for month in (7, 8) for day in range(1, 11)]
        held_out = [('site', date(2012, 9, day), (day, 50, 12, 1), 0, int(day <= 5))
                    for day in range(1, 11)]
        self.assertEqual(select_threshold(rows), select_threshold(rows + held_out))

    def test_pairs_never_cross_dates_or_regions(self):
        raw = (b'Bejaia Region Dataset\n31,08,2012,29,50,12,0,not fire\n'
               b'01,09,2012,31,41,9,0,fire\n03,09,2012,25,41,9,0,fire\n'
               b'Sidi-Bel Abbes Region Dataset\n04,09,2012,20,50,12,1,not fire\n')
        self.assertEqual(list(examples(raw)), [('Bejaia', date(2012, 9, 1), (29, 50, 12, 0), 0, 1)])

    def test_report_uses_unseen_dates_and_auditable_counts(self):
        report = json.loads(REPORT.read_text(encoding='utf-8'))
        cases = report['cases']
        self.assertEqual(len({(c['region'], c['day']) for c in cases}), 60)
        self.assertTrue(all(c['day'].startswith('2012-09-') for c in cases))
        self.assertEqual(metrics([c['observed'] for c in cases], [c['predicted'] for c in cases]), report['logistic'])
        transitions = report['transitions']
        self.assertEqual(transitions['test'], sum(c['previous_label'] == 0 for c in cases))
        self.assertTrue(all(c['previous_label'] == 0 for c in transitions['cases']))
        self.assertEqual(transitions['positives'],transitions['persistence']['missed'])
