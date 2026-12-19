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

    def test_teacher_handoff_recounts_drafts_and_respects_intent(self):
        def response(text):
            return {'choices':[{'finish_reason':'stop','message':{'content':text}}]}
        p = dict(plan(10), speakers=['Them'], intent=True, count=3)
        with patch.object(synthesize,'plan',return_value=p), \
             patch('synthesize.request',return_value=response('Them: Tuesday?\nIntent: Suggest Thursday.')), \
             patch('teacher.request',return_value=response('I’m free Thursday.\n###\nHow about Thursday?\n###\nCould we do Thursday instead?')), \
             patch('review.request',return_value=response('11')) as review:
            accepted = synthesize.process(10)
        self.assertIsNotNone(accepted)
        self.assertIn('Drafts: 2\n',accepted['user'])
        self.assertEqual(accepted['answer'],'How about Thursday?\n###\nCould we do Thursday instead?')
        self.assertEqual(review.call_args.args[1]['grammar'],'root ::= [01] [01]')

    def test_unrelated_direction_cannot_authorize_claims(self):
        user = 'Tone: casual\nDrafts: 2\nMy intent: Ask about Thursday.\nConversation:\nThem: Tuesday?'
        self.assertFalse(candidate(user,'Thursday works for me.'))
        self.assertFalse(candidate(user,'I already paid.'))
        self.assertTrue(candidate(user,'Could we try Thursday?'))
        self.assertTrue(candidate(user.replace('Ask about Thursday.', 'I paid yesterday.'),'I already paid.'))

    def test_moving_intent_does_not_expose_trailing_whitespace(self):
        p = dict(plan(11), speakers=['Them','Them'], intent=True)
        clean = 'Them: 영화 볼래?\nThem: 내일 알려줘.\nIntent: Suggest Sunday.'
        expected = prompt_row(p,clean)
        for space in (' ', '\t', '\xa0', '   '):
            text = clean.replace('?\n','?  \n').replace('.\n','.'+space+'\n')
            self.assertEqual(prompt_row(p,text),expected)
