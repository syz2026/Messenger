from hashlib import sha256
import json
from pathlib import Path
import tempfile
import unittest

from corpus import SYSTEM
from verify_export import verify_release


class ArtifactTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.folder = Path(tmp.name)
        self.meta = dict(student='Qwen/Qwen3.5-0.8B', teacher='Qwen/Qwen4-35B-A3B',
                         system=SYSTEM, epochs=2, lora_rank=16,
                         examples=10, teacher_examples=8, anchors=2)
        (self.folder/'LICENSE').write_text('test')
        (self.folder/'ReplyLocal-Qwen.gguf').write_bytes(b'GGUF' + bytes(32))
        self.write()

    def write(self):
        (self.folder/'trained.json').write_text(json.dumps(self.meta))
        names = ['LICENSE','ReplyLocal-Qwen.gguf','trained.json']
        checks = [sha256((self.folder/f).read_bytes()).hexdigest()+'  '+f for f in names]
        (self.folder/'SHA256SUMS').write_text('\n'.join(checks)+'\n')

    def test_missing_or_tampered_artifacts(self):
        verify_release(self.folder)
        (self.folder/'ReplyLocal-Qwen.gguf').write_bytes(b'GGUF')
        with self.assertRaises(ValueError):
            verify_release(self.folder)
        (self.folder/'SHA256SUMS').write_text('')
        with self.assertRaises(ValueError):
            verify_release(self.folder)

    def test_wrong_prompt(self):
        self.meta['system'] = 'unrelated'
        self.write()
        with self.assertRaises(ValueError):
            verify_release(self.folder)

    def test_selects_lowest_validation_loss(self):
        self.meta.update(stop_reason='plateau',validation_examples=12,best_step=7,
                         best_validation_nll=1.2,validation=[dict(step=0,nll=2.),dict(step=7,nll=1.2)])
        self.write()
        verify_release(self.folder)
        self.meta.update(best_step=0)
        self.write()
        with self.assertRaises(ValueError):
            verify_release(self.folder)
