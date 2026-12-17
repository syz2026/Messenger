"""Offline checks for a release or its full training archive."""
from pathlib import Path
from hashlib import sha256
import json
import math
import re
import sys
from anchors import supplements, intent_examples
from corpus import SYSTEM, clean, examples
from convergence import split

ROOT = Path(__file__).resolve().parent.parent
FILES = {'ReplyLocal-Qwen.gguf','LICENSE','trained.json'}


def require(ok, message):
    if not ok:
        raise ValueError(message)


def checksum(path):
    h = sha256()
    with path.open('rb') as f:
        for block in iter(lambda:f.read(1<<20),b''):
            h.update(block)
    return h.hexdigest()


def manifest(directory, filename, names):
    remaining = set(names)
    for line in (directory/filename).read_text().splitlines():
        expected,sep,name = line.partition('  ')
        require(sep and name in remaining,'Unexpected or repeated manifest entry')
        path = directory/name
        require(path.is_file() and not path.is_symlink() and directory.resolve() in path.resolve().parents,
                f'Invalid file {name}')
        require(checksum(path)==expected,f'Checksum mismatch for {name}')
        remaining.remove(name)
    require(not remaining, f'Missing checksum for {remaining}')


def verify_release(directory):
    manifest(directory,'SHA256SUMS',FILES)
    with (directory/'ReplyLocal-Qwen.gguf').open('rb') as f:
        require(f.read(4)==b'GGUF','Invalid GGUF header')
    meta = json.loads((directory/'trained.json').read_text())
    require(meta['student']=='Qwen/Qwen3.5-0.8B' and meta['teacher']=='Qwen/Qwen4-35B-A3B',
            'Unexpected teacher or student')
    require(meta['system']==SYSTEM and meta['lora_rank']==16,'Incompatible model metadata')
    require(meta['examples']==meta['teacher_examples']+meta['anchors'],'Inconsistent training counts')
    if 'stop_reason' in meta:
        require(meta['stop_reason'] in ('plateau','epoch_limit'),'Unknown training status')
        history = meta['validation']
        require(meta['validation_examples']>0 and history and all(math.isfinite(r['nll']) for r in history),
                'Missing or invalid validation history')
        best = min(history,key=lambda r:r['nll'])
        require((best['step'],best['nll'])==(meta['best_step'],meta['best_validation_nll']),
                'Best checkpoint metadata disagrees with validation history')
    else:
        require(meta['epochs']==2,'Unrecognized legacy model')
    return meta


def verify_training(root, meta):
    current = 'stop_reason' in meta
    adapter_dir = 'best-adapter' if current else 'adapter-2'
    manifest(root,'SHA256TRAIN',{'screened.jsonl','review.done','teacher.done',
                                adapter_dir+'/adapter_config.json',adapter_dir+'/adapter_model.safetensors'})
    data = (root/'screened.jsonl').read_bytes()
    require(sha256(data).hexdigest()==meta['training_sha256'],'Wrong training archive')
    teacher = [json.loads(line) for line in data.splitlines()]
    require(len(teacher)==int((root/'review.done').read_text()),'Incomplete review')
    allowed = {r['id']:r['user'] for r in examples()}
    anchors = list(supplements())+list(intent_examples())
    require(len(anchors)==meta['anchors'],'Anchor count mismatch')
    def without_count(text):
        return re.sub(r'(?m)^Drafts: [1-4]$', '', text)
    for row in teacher:
        if 'scenario' not in row:
            require(without_count(row['user'])==without_count(allowed[row['source']]),'Unknown seed row')
        else:
            possible = [re.sub(r'(?m)^Drafts: [1-4]$',f'Drafts: {n}',row['user']) for n in range(1,5)]
            require(row['source'] in {sha256(p.encode()).hexdigest()[:20] for p in possible},
                    'Invalid generated prompt ID')
    for row in teacher+anchors:
        count = int(re.search(r'(?m)^Drafts: ([1-4])$',row['user'])[1])
        require(clean(row['answer'],count)==row['answer'],'Malformed target')
    train,valid = split(teacher+anchors)
    require(len(valid)==meta.get('validation_examples',0) and len(train)==meta['examples'],
            'Training and validation splits differ')
    adapter = json.loads((root/adapter_dir/'adapter_config.json').read_text())
    require(adapter['r']==meta['lora_rank'] and adapter['lora_alpha']==meta['lora_alpha'],
            'Adapter settings differ')


def main():
    root = Path(sys.argv[1]) if len(sys.argv)>1 else ROOT/'.runtime/weights'
    full = (root/'release').is_dir()
    meta = verify_release(root/'release' if full else root)
    swift = (ROOT/'Sources/ReplyLocalCore/Generation/QwenPrompt.swift').read_text()
    require('let system = "'+SYSTEM+'"' in swift,'Swift and Python prompts differ')
    if full:
        verify_training(root,meta)
    print('Verified model files, metadata and prompt.',meta.get('stop_reason','fixed epochs'))


if __name__ == '__main__':
    try:
        main()
    except (KeyError,ValueError,OSError) as error:
        raise SystemExit(f'Model verification failed: {error}')
