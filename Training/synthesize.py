"""Build synthetic messaging conversations, draft and review with one local teacher.

Each completed shard is atomic. A restart regenerates only unfinished shards.
No transcripts, network endpoints or real identities are inputs.
"""
import concurrent.futures
import hashlib
import http.client
import json
import os
from pathlib import Path
import random
import re
import time

from corpus import TONES, MODS, clean
from prompting import normalize_user
from teacher import request, distill
from review import screen

TOPICS = """moving boxes|group project|lab meeting|bus delay|dinner reservation|unexpected visitor|adoption day|first day at work|concert tickets|budget planning|lunch break|library books|airport pickup|group trip|overnight guests|new apartment|broken appliance|rental handoff|night shift|tutoring|scholarship|class notes|missed call|friendship|long distance|first date|neighborhood party|baby shower|family visit|missed birthday|lost wallet|late delivery|volunteering|thesis feedback|class registration|music lesson|wedding plans|sick pet|condolences|thank-you note|furniture assembly|trivia night|baking|interview|scheduling across time zones|carpool|train trip|rehearsal|marathon|study group|lost keys|reunion|movie night|holiday travel|chores|draft review|promotion|late rent|roommate boundaries|missed deadline|wrong number|sport practice|forgotten errand|client meeting|house sitting|job rejection|office hours|commute|weekend hike|school pickup|grocery run|new roommate|package pickup|career advice|helping a parent|homecoming|live music|rescheduling|photo permission|package mix-up|dietary restrictions|graduation|arriving home safely|team presentation|last-minute invitation|parking|childcare|missing attachment|team handoff|dance class|road trip|joke between friends|support after a rough day|new house|sharing a ride|someone needs space|long overdue catch-up|lost phone|mistaken identity|professional introduction|exam results|congratulations|job offer|recovering from illness|waiting for news|farewell party|school event|joining a club|returning borrowed things|lost luggage""".split('|')
CONSTRAINTS = [
    'uncertain plans', 'a clear boundary', 'a changed location', 'a polite request',
    'a favor with no prior commitment', 'a warm check-in', 'an apology',
    'clarify a small misunderstanding', 'the sender wants a specific detail',
    'a request with a deadline', 'a small surprise', 'an emotional update',
    'respect a preference', 'an indirect question', 'unexpected good news',
    'a change of plans', 'a question about whether something is already done',
    'correct a date or time', 'share an update that only needs acknowledgement',
    'two alternatives', 'a request that can be declined', 'a decision is still pending',
]
SYSTEM = """Invent one realistic fictional mobile chat. Both people speak the requested language.
Write brief natural messages with concrete, varied details. You is the person who will reply.
End the chat with Them. Do not draft the reply. If requested, finish with Intent, a private
instruction from You for the *next* reply. Keep it consistent with the conversation. No real
names, personal contact details, credentials, links, placeholders or markup. Use the literal
English speaker labels. Each line should contain at most 18 words. No commentary."""
RETRY = (OSError, http.client.HTTPException, ValueError)


def plan(index):
    rng = random.Random(14291 + index)
    topic = rng.choice(TOPICS)
    language = rng.choices(['English', 'Spanish', 'Mandarin Chinese', 'French', 'German', 'Japanese', 'Korean'],
                           [62, 12, 11, 5, 4, 3, 3])[0]
    tone = rng.choice(TONES)
    if topic in ('condolences', 'sick pet', 'job rejection', 'someone needs space', 'recovering from illness'):
        tone = rng.choice(['warm', 'concise', 'casual'])
    return dict(index=index, topic=topic, language=language, tone=tone,
                count=rng.choices([1,2,3,4], [12,30,43,15])[0],
                constraint=rng.choice(CONSTRAINTS), modifier=rng.choice(MODS[:6]),
                speakers=rng.choice([['Them'], ['You','Them'], ['Them','Them'],
                                     ['Them','You','Them'], ['You','Them','You','Them']]),
                intent=rng.random() < 0.52,
                direction=rng.choice(['ask for more information', 'suggest an alternative',
                                      'decline kindly', 'express empathy', 'confirm one fact',
                                      'provide a concrete answer', 'set a boundary', 'accept with a condition',
                                      'thank them', 'share an update', 'invite them to follow up']),
                voice=rng.choice(['casual', 'respectful', 'very short', 'friendly',
                                  'understated', 'informal with some typos', 'polished']))


def labels(p):
    return p['speakers'] + (['Intent'] if p['intent'] else [])


def prompt_row(p, content):
    lines = normalize_user(content).splitlines()
    if len(lines) != len(labels(p)):
        return None
    for line, role in zip(lines, labels(p)):
        if not line.startswith(role + ': ') or not line[len(role)+2:].strip():
            return None
        if re.search(r'[<>\x00]|###|https?://|@|\d{6}|(?:You|Them|Intent):', line[len(role)+2:]):
            return None
        if len(line.encode()) > (240 if role == 'Intent' else 320):
            return None
    fields = [f"Tone: {p['tone']}", f"Drafts: {p['count']}"]
    if p['modifier']:
        fields.append(p['modifier'])
    if p['intent']:
        fields.append('My intent: ' + lines.pop().split(': ',1)[1])
    chat = '\n'.join(lines)
    user = '\n'.join(fields + ['Conversation:', chat])
    if len(user.encode()) > 1000:
        return None
    return dict(user=user, chat=chat, count=p['count'], id=hashlib.sha256(user.encode()).hexdigest()[:20])


def generate(index):
    p = plan(index)
    brief = f"{p['language']}, {p['voice']}. Topic: {p['topic']}. Situation: {p['constraint']}."
    if p['intent']:
        brief += f" Include one fitting Intent, for example to {p['direction']}."
    brief += ' Lines in order: ' + ', '.join(labels(p)) + '.'
    rules = 'root ::= ' + r' "\n" '.join(f'"{name}: " msg' for name in labels(p))
    rules += '\n' + r'msg ::= [^\r\n<># \t] [^\r\n<>#]*'
    body = dict(model='replylocal-teacher', temperature=0.96, top_p=0.95, top_k=40,
                messages=[dict(role='system', content=SYSTEM),dict(role='user',content=brief)],
                seed=index+137, max_tokens=58*len(labels(p))+16, grammar=rules,
                chat_template_kwargs={'enable_thinking':False, 'reasoning_effort':'off'})
    answer = request('/v1/chat/completions', body)['choices'][0]
    if answer['finish_reason'] != 'stop':
        return None
    return prompt_row(p, answer['message'].get('content') or '')


def process(index):
    for attempt in range(3):
        try:
            row = generate(index)
            draft = distill(row) if row else None
            accepted = screen(draft) if draft else None
            if accepted:
                n = len(accepted['answer'].split('\n###\n'))
                if clean(accepted['answer'], n) == accepted['answer']:
                    return dict(accepted, scenario=index)
            return None
        except RETRY:
            if attempt == 2:
                # One malformed response should not lose a long run. The shard
                # and whole-run acceptance floors still catch a failing server.
                print('Skipping failed synthetic case', index, flush=True)
                return None
            time.sleep(2**attempt)


def deduplicate(rows):
    seen = set()
    for row in rows:
        key = ' '.join(row['user'].casefold().split())
        if key not in seen:
            seen.add(key)
            yield row


def write_rows(path, rows):
    tmp = path.with_suffix('.partial')
    with tmp.open('w') as f:
        for row in rows:
            f.write(json.dumps(row, ensure_ascii=False)+'\n')
    tmp.replace(path)


def run(total):
    if not 1 <= total <= 100000:
        raise ValueError('Invalid scenario count')
    for _ in range(240):
        try:
            if request('/health').get('status') == 'ok':
                break
        except RETRY:
            pass
        time.sleep(1)
    else:
        raise RuntimeError('Teacher is unavailable')
    folder = Path('shards')
    folder.mkdir(exist_ok=True)
    shards = []
    print('Teacher ready, requested scenarios',total,flush=True)
    with concurrent.futures.ThreadPoolExecutor(max_workers=12) as pool:
        for start in range(0,total,128):
            end = min(total, start+128)
            path = folder / f'{start:06}-{end:06}.jsonl'
            shards.append(path)
            if path.exists():
                continue
            rows = [r for r in pool.map(process, range(start,end)) if r]
            if len(rows) < (end-start)*0.15:
                raise RuntimeError(f'Unexpected rejection rate for shard {start}')
            write_rows(path, rows)
            print('Completed',end,'of',total,'accepted in shard',len(rows),flush=True)
    paths = ([Path('seed.jsonl')] if Path('seed.jsonl').is_file() else []) + shards
    rows = list(deduplicate(json.loads(line) for path in paths for line in path.read_text().splitlines()))
    if sum('scenario' in r for r in rows) < total*.25:
        raise RuntimeError('Too few reviewed scenarios')
    write_rows(Path('screened.jsonl'), rows)
    Path('review.done').write_text(str(len(rows)))
    Path('teacher.done').write_text(str(total))
    print('Final reviewed rows',len(rows),flush=True)


if __name__ == '__main__':
    run(int(os.environ.get('SCENARIOS', '32768')))
