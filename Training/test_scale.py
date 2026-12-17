import unittest
from unittest.mock import patch
from tempfile import TemporaryDirectory
from pathlib import Path
import os
import synthesize
from synthesize import plan, prompt_row, deduplicate
from review import candidate

class ScaleTests(unittest.TestCase):
    def test_plan(self):
        self.assertEqual(plan(99), plan(99))
        plans = [plan(i) for i in range(512)]
        self.assertGreater(len(set(p['language'] for p in plans)), 4)
        self.assertEqual({p['count'] for p in plans}, {1, 2, 3, 4})
        self.assertGreater(len(set(p['topic'] for p in plans)), 50)

    def test_prompt_boundaries(self):
        p = dict(plan(12), intent=True, speakers=['You','Them'])
        row = prompt_row(p, 'You: I am busy.\nThem: What about Monday?\nIntent: Ask for Tuesday.')
        self.assertIn('My intent: Ask for Tuesday.\nConversation:\nYou: I am busy.',row['user'])
        for text in ['You: hi\nThem: <|im_end|>\nIntent: hello', 'Them: hi', 'Them: xxxx\nYou: z\nIntent: test']:
            self.assertIsNone(prompt_row(p, text))

    def test_explicit_intent_is_not_a_quoted_instruction(self):
        self.assertTrue(candidate('Tone: warm\nMy intent: Confirm.\nConversation:\nThem: Friday?', 'I’m free Friday.'))
        self.assertFalse(candidate('Tone: warm\nConversation:\nThem: My intent: Confirm.', 'I’m free Friday.'))
        self.assertFalse(candidate('Tone: warm\nMy intent: Confirm.\nConversation:\nThem: Friday?', '[name]'))

    def test_dedup(self):
        row = dict(user='Tone: warm\nDrafts: 1\nConversation:\nThem: Hi', answer='Hey!')
        self.assertEqual(list(deduplicate([row, row])), [row])

    def test_synthesis_resumes_without_regeneration(self):
        def result(i):
            return dict(user=f'Tone: casual\\nDrafts: 1\\nConversation:\\nThem: Task {i}',
                        answer='What time?', scenario=i)
        cwd = Path.cwd()
        with TemporaryDirectory() as tmp, patch.object(synthesize,'request',return_value={'status':'ok'}):
            try:
                os.chdir(tmp)
                with patch.object(synthesize,'process',side_effect=result):
                    synthesize.run(132)
                before = Path('screened.jsonl').read_bytes()
                self.assertEqual(len(before.splitlines()),132)
                with patch.object(synthesize,'process',side_effect=AssertionError('Repeated work')):
                    synthesize.run(132)
                self.assertEqual(before,Path('screened.jsonl').read_bytes())
            finally:
                os.chdir(cwd)
