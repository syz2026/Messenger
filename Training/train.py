"""Response-only sequence distillation on a single L40S. No test set or benchmark touched."""
import hashlib, json, os, random, shutil, re
from pathlib import Path

import torch
from safetensors.torch import load_file, save_file
from transformers import AutoTokenizer, Qwen3_5TextConfig, Qwen3_5ForCausalLM
from peft import LoraConfig, get_peft_model, PeftModel
from convergence import split, group_key
from fit import fit
from corpus import SYSTEM, clean
from anchors import supplements, intent_examples

BASE=Path('models/student')
SEED=4457
random.seed(SEED)
torch.manual_seed(SEED)
torch.set_num_threads(4)
preflight=os.getenv('PREFLIGHT')=='1'
assert preflight or torch.cuda.is_available()
torch.backends.cuda.matmul.allow_tf32=True
cfg=json.loads((BASE/'config.json').read_text())
tok=AutoTokenizer.from_pretrained(BASE,local_files_only=True)
stop=tok.convert_tokens_to_ids('<|im_end|>')
assert stop==tok.eos_token_id

def tokens(row):
    n=int(re.search(r'(?m)^Drafts: ([1234])$',row['user']).group(1))
    assert clean(row['answer'],n)==row['answer']
    prompt=tok.apply_chat_template([{'role':'system','content':SYSTEM},{'role':'user','content':row['user']}],tokenize=False,add_generation_prompt=True,enable_thinking=False)
    assert prompt=='<|im_start|>system\n'+SYSTEM+'<|im_end|>\n<|im_start|>user\n'+row['user']+'<|im_end|>\n<|im_start|>assistant\n<think>\n\n</think>\n\n', repr(prompt)
    prefix=tok.encode(prompt,add_special_tokens=False)
    target=tok.encode(row['answer'],add_special_tokens=False)+[stop]
    return prefix+target, len(prefix)
anchors=list(supplements())+list(intent_examples())
if preflight:
    rows,held_out=anchors,[]
else:
    rows=[json.loads(line) for line in Path('screened.jsonl').read_text().splitlines()]
    assert len(rows)==int(Path('review.done').read_text()) and len(rows)>=350
    rows,held_out=split(rows+anchors)
    if len(held_out)<50:
        raise ValueError('Not enough unseen validation conversations')
    assert not set(map(group_key,rows)).intersection(map(group_key,held_out))
data=[tokens(r) for r in rows]
validation=[tokens(r) for r in held_out]
print('Tokenized',len(data),'for training and',len(validation),'for validation',flush=True)
# Load only the text backbone. Strictly account for every text parameter, including tied output.
raw=load_file(next(BASE.glob('model*.safetensors')))
state={'model.'+k.removeprefix('model.language_model.'):v for k,v in raw.items() if k.startswith('model.language_model.')}
assert cfg['text_config']['tie_word_embeddings']
state['lm_head.weight']=state['model.embed_tokens.weight']
conf=Qwen3_5TextConfig(**cfg['text_config'])
conf.use_cache=False
conf._attn_implementation='sdpa'
base=Qwen3_5ForCausalLM(conf)
base.load_state_dict(state,strict=True,assign=True)
base.tie_weights()
if not preflight:base.to('cuda',dtype=torch.bfloat16)
del raw,state
# Each Gated DeltaNet and global attention block participates, plus feedforward projections.
targets=['q_proj','k_proj','v_proj','o_proj','in_proj_qkv','in_proj_z','out_proj','gate_proj','up_proj','down_proj']
initial=Path('initial-adapter')
initial_digest=None
if initial.is_dir():
    if not Path('seed.jsonl').is_file():
        raise ValueError('Provide the prior synthetic inputs to exclude them from validation')
    initial_digest=hashlib.sha256((initial/'adapter_model.safetensors').read_bytes()).hexdigest()
    model=PeftModel.from_pretrained(base,str(initial),is_trainable=True)
    if model.peft_config['default'].r != 16 or model.peft_config['default'].lora_alpha != 32:
        raise ValueError('Unexpected initial adapter configuration')
else:
    model=get_peft_model(base,LoraConfig(r=16,lora_alpha=32,lora_dropout=0.05,target_modules=targets,bias='none',task_type='CAUSAL_LM'))
model.print_trainable_parameters()
if preflight:
    print('Preflight finished: checkpoint, LoRA targets and template compatible')
    raise SystemExit(0)
digest=hashlib.sha256(Path('screened.jsonl').read_bytes()).hexdigest()
identity=hashlib.sha256(json.dumps([digest,initial_digest,anchors,SYSTEM],sort_keys=True).encode()).hexdigest()
report=fit(model,data,validation,tok.pad_token_id if tok.pad_token_id is not None else stop,
           seed=SEED,identity=identity,lr=6e-5 if initial_digest else 1.5e-4)
print('Stopping:',report['stop_reason'],'restoring step',report['best_step'],flush=True)
model.save_pretrained('best-adapter')
net=model.merge_and_unload(safe_merge=True)
out=Path('merged')
out.mkdir(exist_ok=True)
# Restore original HF prefix for both MLX and GGUF converters, omitting the unused vision encoder.
weights={'model.language_model.'+k:v.detach().cpu().bfloat16().contiguous() for k,v in net.model.state_dict().items()}
assert not any('lora_' in k for k in weights)
save_file(weights,out/'model.safetensors',metadata={'format':'pt'})
for name in ['config.json','tokenizer.json','tokenizer_config.json','merges.txt','vocab.json','chat_template.jinja','LICENSE']:
    shutil.copy2(BASE/name,out/name)
# There are no multi-token prediction heads in the exported language model.
cfg['text_config']['mtp_num_hidden_layers']=0
(out/'config.json').write_text(json.dumps(cfg,indent=2))
meta=dict(
    student_revision='2fc06364715b967f1860aea9cf38778875588b17',
    teacher_revision='3260a77d6f04ad2a5b227b1915b6a1d148140fad',
    student='Qwen/Qwen3.5-0.8B',teacher='Qwen/Qwen4-35B-A3B',
    teacher_gguf='unsloth/Qwen4-35B-A3B-GGUF/UD-Q4_K_M',
    seed=SEED, examples=len(data), teacher_examples=len(data)-len(anchors), anchors=len(anchors),
    validation_examples=len(validation), split='normalized-last-turn-sha256-mod10-v1',
    lora_rank=16,lora_alpha=32,initial_adapter_sha256=initial_digest,
    training_sha256=digest,system=SYSTEM,**report)
Path('trained.json').write_text(json.dumps(meta,indent=2))
print('Saved merged text checkpoint',flush=True)
