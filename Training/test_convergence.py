import math
import unittest
from convergence import Plateau, split, groups, group_key


def row(i):
    return dict(user=f'Tone: warm\nDrafts: 1\nConversation:\nThem: Can you bring item {i}?',
                answer='What kind?', scenario=i)


class ConvergenceTests(unittest.TestCase):
    def test_no_conversation_leakage_or_warm_start_contamination(self):
        data = [row(i) for i in range(800)]
        data.extend(dict(item, user=item['user'].replace('warm','casual')) for item in data[:200])
        seed = dict(row(4))
        del seed['scenario']
        train, valid = split(data+[seed])
        self.assertGreater(len(valid), 40)
        self.assertFalse(set(map(group_key, train)) & set(map(group_key, valid)))
        self.assertIn(seed, train)
        self.assertEqual(split(data+[seed]), (train, valid))
        self.assertEqual(group_key(row(1)), group_key(dict(user='Conversation:\nYou: No\nThem: CAN YOU BRING ITEM 1!')))

    def test_best_loss_and_patience_are_distinct(self):
        state = Plateau(patience=3, delta=.002)
        self.assertTrue(state.observe(2.0,0))
        self.assertTrue(state.observe(1.999,1))
        self.assertEqual(state.stale,1)
        self.assertTrue(state.observe(1.996,2))
        self.assertEqual(state.stale,0)
        for n in (3,4,5):
            state.observe(2.1,n)
        self.assertTrue(state.converged)
        self.assertEqual(state.best_step,2)
        with self.assertRaises(ArithmeticError):
            state.observe(math.nan,6)

    def test_repeatable_token_budget(self):
        data = [([i]*(100+i), 60) for i in range(110)]
        a = groups(data,7)
        self.assertEqual(a,groups(data,7))
        self.assertNotEqual(a,groups(data,8))
        self.assertCountEqual([v[0][0] for g in a for v in g],range(110))
        for g in a:
            self.assertLessEqual(sum(len(x)-k for x,k in g),1024)
            self.assertLessEqual(len(g),16)
