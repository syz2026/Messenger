"""Shared preflight and training tokenizer for archived and newly generated replies."""
import argparse
import json
from pathlib import Path
import re

from anchors import supplements, intent_examples
from convergence import split, groups, group_key
from corpus import SYSTEM, clean

PROMPT_VERSION = 'chatml-whitespace-v1'


def normalize_user(text):
    # QwenPrompt.field collapses whitespace within each message. Keep the ChatML
    # layout and speaker boundaries intact, including after moving the intent.
    return '\n'.join(' '.join(line.split()) for line in text.split('\n')).strip()


def encode_row(tok, row):
    user = normalize_user(row['user'])
    source = row.get('source', 'unknown')
    match = re.search(r'(?m)^Drafts: ([1234])$', user)
    if not match or clean(row['answer'], int(match[1])) != row['answer']:
        raise ValueError(f'Invalid target for source {source}')
    messages = [{'role':'system','content':SYSTEM}, {'role':'user','content':user}]
    prompt = tok.apply_chat_template(messages, tokenize=False, add_generation_prompt=True,
                                     enable_thinking=False)
    expected = (f'<|im_start|>system\n{SYSTEM}<|im_end|>\n<|im_start|>user\n{user}'
                '<|im_end|>\n<|im_start|>assistant\n<think>\n\n</think>\n\n')
    if prompt != expected:
        raise ValueError(f'Qwen template mismatch for source {source}')
    prefix = tok.encode(prompt, add_special_tokens=False)
    target = tok.encode(row['answer'], add_special_tokens=False) + [tok.eos_token_id]
    return prefix + target, len(prefix)


def prepare(tok, folder=Path('.'), *, anchors_only=False):
    if tok.convert_tokens_to_ids('<|im_end|>') != tok.eos_token_id:
        raise ValueError('Unexpected Qwen end-of-turn token')
    anchors = list(supplements()) + list(intent_examples())
    if anchors_only:
        train, valid = anchors, []
    else:
        rows = [json.loads(line) for line in (folder/'screened.jsonl').read_bytes().splitlines()]
        if len(rows) != int((folder/'review.done').read_text()) or len(rows) < 350:
            raise ValueError('Incomplete reviewed training data')
        changed = sum(normalize_user(r['user']) != r['user'] for r in rows)
        print(f'Reviewed {len(rows)} rows, normalized whitespace in {changed}', flush=True)
        train, valid = split(rows+anchors)
        if len(valid) < 50:
            raise ValueError('Not enough unseen validation conversations')
        if set(map(group_key, train)).intersection(map(group_key, valid)):
            raise ValueError('Training and validation overlap')
    data = [encode_row(tok, r) for r in train]
    held_out = [encode_row(tok, r) for r in valid]
    # Check both splits before training allocates a model or begins validation.
    for part in (data, held_out):
        groups(part, seed=4457)
    print(f'Tokenized {len(data)} training and {len(held_out)} validation examples', flush=True)
    return data, held_out, anchors


if __name__ == '__main__':
    from transformers import AutoTokenizer
    parser = argparse.ArgumentParser()
    parser.add_argument('--model', type=Path, default=Path('models/student'))
    parser.add_argument('--run', type=Path, default=Path('.'))
    args = parser.parse_args()
    prepare(AutoTokenizer.from_pretrained(args.model, local_files_only=True), args.run)
