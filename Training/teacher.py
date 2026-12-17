"""Query a pinned, local Qwen4 teacher over a private Unix socket. Resume by content ID."""
import concurrent.futures as cf
import http.client, json, os, pathlib, re, socket, sys, time
from corpus import SYSTEM, examples, clean

class Local(http.client.HTTPConnection):
    def connect(self):
        self.sock=socket.socket(socket.AF_UNIX,socket.SOCK_STREAM)
        self.sock.settimeout(240)
        self.sock.connect(sys.argv[1])

def request(url, body=None):
    c=Local('localhost')
    try:
        c.request('GET' if body is None else 'POST',url, None if body is None else json.dumps(body),{'Content-Type':'application/json'})
        res=c.getresponse()
        data=res.read()
        if res.status!=200: raise ValueError((res.status,data[:250]))
        return json.loads(data)
    finally:c.close()

GUIDE=SYSTEM+"""
You are generating high quality writing examples. Match tone and length to the specific situation.
When present, "My intent" is authoritative direction from You. Every single draft must convey all of it, including alternatives, dates and constraints. Echo the voice of "Style only" without copying its facts.
Each alternative is a standalone reply, usually 4-22 words. Honor explicit facts and boundaries set by You.
Do not accept invitations or promise favors on the user's behalf without clear prior agreement. When the answer is unknown, ask a relevant question or express uncertainty naturally. Be empathetic about loss and serious issues even with a humorous tone. Never repeat a request for personal data or reveal a password. Avoid generic filler, clichés and placeholders. Vary both opening and approach. The Drafts number is exact. With 1 draft, no separator. With 2 drafts the entire answer looks like:
first reply
###
second reply"""

def distill(row):
    for attempt in range(2):
        body=dict(model='replylocal-teacher',messages=[dict(role='system',content=GUIDE),dict(role='user',content=row['user'])],
                  temperature=0.72,top_p=0.82,top_k=20,seed=int(row['id'][:7],16)+attempt,
                  max_tokens=72*row['count']+24,chat_template_kwargs={'enable_thinking':False,'reasoning_effort':'off'})
        c=request('/v1/chat/completions',body)['choices'][0]
        if c.get('finish_reason')!='stop':continue
        value=clean(c['message'].get('content') or '',row['count'])
        if not value:continue
        if set(re.findall(r'\d+',value))-set(re.findall(r'\d+',row['user'].split('\n',2)[2])): continue
        return dict(id=row['id'],user=row['user'],answer=value)
    return None

if __name__=='__main__':
    for _ in range(300):
        try:
            if request('/health').get('status')=='ok':break
        except (OSError,ValueError,http.client.HTTPException):pass
        time.sleep(1)
    else:raise SystemExit('Teacher did not become ready')
    print('Teacher online',flush=True)
    dest=pathlib.Path('train.jsonl')
    done={json.loads(x)['id'] for x in dest.read_text().splitlines()} if dest.exists() else set()
    todo=[r for r in examples() if r['id'] not in done]
    with dest.open('a',encoding='utf8') as out, cf.ThreadPoolExecutor(max_workers=12) as pool:
        futures=[pool.submit(distill,r) for r in todo]
        for i,f in enumerate(cf.as_completed(futures),1):
            try:row=f.result()
            except Exception:
                for other in futures:other.cancel()
                raise
            if row:
                out.write(json.dumps(row,ensure_ascii=False)+'\n');out.flush()
                done.add(row['id'])
            if i%50==0 or i==1:print('Completed',i,'kept',len(done),flush=True)
            if i>40 and len(done)<i*.3:
                for other in futures:other.cancel()
                raise SystemExit('Invalid format, inspect template')
    if len(done)<850:raise SystemExit('Too few clean targets')
    pathlib.Path('teacher.done').write_text(str(len(done)))
