import unittest
import corpus

class Contract(unittest.TestCase):
    def test_delimiters_and_count(self):
        self.assertEqual(corpus.clean('Thanks!\n###\nReally appreciate it.', 2), 'Thanks!\n###\nReally appreciate it.')
        for v in ['Okay', 'Fine\n###\nfine!', 'Draft 1: hi\n###\nSure', '<think>secret</think>\n###\nSure', 'A\n###\nB\n###\nC']:
            self.assertIsNone(corpus.clean(v,2))
    def test_no_leakage(self):
        rows = corpus.examples()
        self.assertEqual(rows,corpus.examples())
        self.assertEqual(len(rows), len({r['id'] for r in rows}))
        self.assertEqual({1,2,3,4},{r['count'] for r in rows})
        self.assertTrue(all('###' not in r['user'] and r['user'].endswith(r['chat']) for r in rows))
        self.assertGreater(len({r['chat'] for r in rows}),200)
        self.assertEqual(7,len({r['tone'] for r in rows}))

    def test_guidance_is_separate_from_quoted_text(self):
        extra=[row for row in corpus.examples() if 'My intent: ' in row['user']]
        self.assertGreater(len(extra),150)
        self.assertTrue(all('My intent:' not in r['chat'] for r in extra))
        self.assertTrue(any('Style only: ' in r['user'] for r in extra))
        self.assertTrue(any(r['chat'].count('\n')>=2 for r in extra))
