"""Exercise the Slurm dependency graph without submitting real jobs."""
import os
from pathlib import Path
import subprocess
import tempfile
import unittest


class SubmissionTests(unittest.TestCase):
    def test_restart_with_reviewed_examples_skips_the_teacher(self):
        script = Path(__file__).resolve().with_name('submit.sh')
        with tempfile.TemporaryDirectory() as tmp:
            d = Path(tmp)
            # The nested submission runs discovery in its scratch directory.
            # Python 3.12+ returns exit code 5 when it discovers zero tests.
            (d/'test_ready.py').write_text(
                'import unittest\nfrom pathlib import Path\n'
                'class Ready(unittest.TestCase):\n'
                '    def test_review(self): self.assertTrue(Path("review.done").is_file())\n')
            for folder in ['engine', 'trainenv/bin', 'ggufenv', 'llama-src', 'logs']:
                (d/folder).mkdir(parents=True)
            for name in ['logs/sha','screened.jsonl','teacher.done','review.done','synth.job']:
                (d/name).write_text('100')
            for name in ['engine/llama-server','trainenv/bin/python','squeue','flock']:
                (d/name).write_text('#!/bin/bash\necho "$ACTIVE"\n')
                (d/name).chmod(0o700)
            (d/'sbatch').write_text('#!/bin/bash\necho "$*" >> calls\necho $((200+$(wc -l < calls)))\n')
            (d/'sbatch').chmod(0o700)
            env = dict(os.environ, PATH=tmp+os.pathsep+os.environ['PATH'], USER='test', ACTIVE='')
            first = subprocess.run(['bash',str(script)],cwd=tmp,env=env,capture_output=True)
            self.assertEqual(first.returncode,0, first.stderr)
            calls = (d/'calls').read_text().splitlines()
            self.assertEqual([s.split()[-1] for s in calls],['preflight.sbatch','train.sbatch','export.sbatch'])
            self.assertIn('afterok:201',calls[1])
            self.assertIn('afterok:202',calls[2])
            env['ACTIVE']='201'
            duplicate=subprocess.run(['bash',str(script)],cwd=tmp,env=env,capture_output=True)
            self.assertNotEqual(duplicate.returncode,0)
            self.assertEqual((d/'calls').read_text().splitlines(),calls)
