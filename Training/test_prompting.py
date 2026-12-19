import unittest
from unittest.mock import Mock
from corpus import SYSTEM
from prompting import encode_row


class PromptTests(unittest.TestCase):
    def setUp(self):
        self.tok = Mock()
        self.tok.eos_token_id = 99
        self.tok.encode.side_effect = lambda s, **kw: list(s.encode())
        self.prefix = f'<|im_start|>system\n{SYSTEM}<|im_end|>\n<|im_start|>user\n'
        self.suffix = '<|im_end|>\n<|im_start|>assistant\n<think>\n\n</think>\n\n'
        self.tok.apply_chat_template.side_effect = lambda messages,**kw: (
            self.prefix + messages[1]['content'].strip() + self.suffix)
        self.row = dict(source='test',user='Tone: warm\nDrafts: 1\nMy intent: Say yes.\nConversation:\nThem: 영화?  \nThem: 내일? \xa0',answer='그래!')

    def test_historical_rows_match_the_mac_prompt_without_mutation(self):
        original = self.row.copy()
        ids, boundary = encode_row(self.tok,self.row)
        normalized = self.row['user'].replace('?  \n','?\n').rstrip()
        self.assertEqual(bytes(ids[:boundary]).decode(), self.prefix + normalized + self.suffix)
        self.assertEqual(bytes(ids[boundary:-1]).decode(), self.row['answer'])
        self.assertEqual(ids[-1],99)
        self.assertEqual(self.row,original)

    def test_real_template_changes_fail_closed(self):
        self.suffix = 'different model template'
        with self.assertRaisesRegex(ValueError,'template mismatch.*test') as failure:
            encode_row(self.tok,self.row)
        self.assertNotIn('영화',str(failure.exception))
