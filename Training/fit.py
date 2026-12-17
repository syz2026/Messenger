"""Response-only distillation with token-weighted held-out NLL and resumable LoRA."""
from dataclasses import asdict
import json
from pathlib import Path

import torch

from convergence import groups, Plateau


def forward(model, batch, pad, device):
    width = max(len(ids) for ids,_ in batch)
    x = torch.full((len(batch),width),pad,dtype=torch.long)
    mask = torch.zeros_like(x)
    labels = torch.full_like(x,-100)
    count = 0
    for i,(ids,k) in enumerate(batch):
        x[i,:len(ids)] = torch.tensor(ids)
        mask[i,:len(ids)] = 1
        labels[i,k:len(ids)] = x[i,k:len(ids)]
        count += len(ids)-k
    x,mask,y = x.to(device),mask.to(device),labels[:,1:].to(device)
    with torch.autocast(device.type,dtype=torch.bfloat16,enabled=device.type=='cuda'):
        net = model.get_base_model()
        h = net.model(input_ids=x,attention_mask=mask,use_cache=False).last_hidden_state
        # Project only scored answer positions into the full vocabulary.
        choose = y != -100
        logits = net.lm_head(h[:,:-1][choose])
        loss = torch.nn.functional.cross_entropy(logits.float(),y[choose],reduction='sum')
    return loss, count


@torch.no_grad()
def validate(model, batches, pad, device):
    model.eval()
    total, tokens = 0., 0
    for batch in batches:
        loss,n = forward(model,batch,pad,device)
        total += loss.item()
        tokens += n
    return total/tokens


def fit(model, train, valid, pad, *, seed, identity, folder=Path('checkpoints'),
        max_epochs=20, interval=500, patience=5, delta=.002, lr=6e-5):
    if not train or not valid:
        raise ValueError('Both training and validation data are required')
    folder.mkdir(exist_ok=True)
    checkpoint = folder/'last.pt'
    params = {name:p for name,p in model.named_parameters() if p.requires_grad}
    device = next(iter(params.values())).device
    opt = torch.optim.AdamW(params.values(),lr=lr,weight_decay=.01,fused=device.type=='cuda')
    policy = Plateau(patience=patience,delta=delta)
    validation = groups(valid,seed)
    step, start_epoch, skip = 0,0,0
    history, best = [], None
    key = [identity,seed,interval,patience,delta,lr,len(train),len(valid)]

    def snapshot():
        return {k:p.detach().cpu().clone() for k,p in params.items()}

    @torch.no_grad()
    def restore(tensors):
        if tensors.keys() != params.keys():
            raise ValueError('Adapter parameters changed')
        for name, param in params.items():
            param.copy_(tensors[name])

    if checkpoint.is_file():
        saved = torch.load(checkpoint,map_location='cpu',weights_only=True)
        if saved['key'] != key:
            raise ValueError('Checkpoint inputs or training policy changed')
        restore(saved['current'])
        opt.load_state_dict(saved['optimizer'])
        torch.set_rng_state(saved['cpu_rng'])
        if device.type=='cuda':
            torch.cuda.set_rng_state(saved['gpu_rng'])
        step,start_epoch,skip = saved['position']
        policy = Plateau(**saved['policy'])
        history,best = saved['history'],saved['best']
        del saved
        print('Resumed at optimizer step',step,flush=True)

    def evaluate(epoch, offset):
        nonlocal best
        loss = validate(model,validation,pad,device)
        if policy.observe(loss,step):
            best = snapshot()
        history.append(dict(step=step,epoch=epoch,offset=offset,nll=loss))
        record = dict(key=key,current=snapshot(),best=best,optimizer=opt.state_dict(),
                      history=history,policy=asdict(policy),position=[step,epoch,offset],
                      cpu_rng=torch.get_rng_state(),
                      gpu_rng=torch.cuda.get_rng_state() if device.type=='cuda' else None)
        tmp = checkpoint.with_suffix('.partial')
        torch.save(record,tmp)
        tmp.replace(checkpoint)
        progress = dict(history=history,policy=asdict(policy))
        tmp = folder/'progress.partial'
        tmp.write_text(json.dumps(progress,indent=2))
        tmp.replace(folder/'progress.json')
        print(f'Step {step} validation NLL {loss:.6f} best {policy.best_loss:.6f} stale {policy.stale}/{patience}',flush=True)
        model.train()

    # The initial adapter is eligible to win if continued training only degrades it.
    if best is None:
        evaluate(0,0)
    warm = min(100,max(1,len(train)//128))
    for epoch in range(start_epoch,max_epochs):
        if policy.converged:
            break
        batches = groups(train,seed+epoch)
        model.train()
        for i,batch in enumerate(batches):
            if epoch==start_epoch and i<skip:
                continue
            opt.zero_grad(set_to_none=True)
            opt.param_groups[0]['lr'] = lr * min(1.,(step+1)/warm) * .5**(policy.stale//2)
            loss,n = forward(model,batch,pad,device)
            if not torch.isfinite(loss):
                raise ArithmeticError('Non-finite training loss')
            (loss/n).backward()
            torch.nn.utils.clip_grad_norm_(params.values(),1.,error_if_nonfinite=True)
            opt.step()
            del loss
            step += 1
            if step%100==0:
                print('Optimizer step',step,flush=True)
            if i+1==len(batches):
                evaluate(epoch+1,0)
            elif (i+1)%interval==0 and len(batches)-(i+1) >= interval//2:
                evaluate(epoch,i+1)
            if policy.converged:
                break
    restore(best)
    model.eval()
    last = history[-1]
    return dict(best_step=policy.best_step,best_validation_nll=policy.best_loss,
                validation=history,steps=step,epochs=last['epoch'],epoch_offset=last['offset'],
                patience=patience,min_delta=delta,max_epochs=max_epochs,
                stop_reason='plateau' if policy.converged else 'epoch_limit')
