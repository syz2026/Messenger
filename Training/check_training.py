"""Offline integration test using a tiny random model. No hub access or GPU required."""
import os
import tempfile
from pathlib import Path
import torch
from peft import LoraConfig, get_peft_model, PeftModel
from transformers import Qwen3_5ForCausalLM, Qwen3_5TextConfig
from fit import fit


def base():
    torch.manual_seed(123)
    config = Qwen3_5TextConfig(
        vocab_size=64, hidden_size=32, intermediate_size=48, num_hidden_layers=2,
        num_attention_heads=2, num_key_value_heads=2, head_dim=16, max_position_embeddings=128,
        linear_num_key_heads=2, linear_num_value_heads=2, linear_key_head_dim=16,
        linear_value_head_dim=16, layer_types=['linear_attention','full_attention'],
        tie_word_embeddings=True, use_cache=False, pad_token_id=0)
    return Qwen3_5ForCausalLM(config)


def student():
    return PeftModel.from_pretrained(base(), 'initial-adapter', is_trainable=True)


def check():
    torch.set_num_threads(1)
    initial = get_peft_model(base(), LoraConfig(r=4,lora_alpha=8,target_modules=['q_proj','v_proj','in_proj_qkv'],
                                              lora_dropout=0.05,task_type='CAUSAL_LM'))
    initial.save_pretrained('initial-adapter')
    train = [([1,2,3,i%20+4,6,7,8],4) for i in range(33)]
    val = [([9,10,11,12,6,7,8],4),([12,13,6,7,8],2)]
    def run(limit, path):
        m = student()
        torch.manual_seed(888)
        summary = fit(m,train,val,0,seed=18,identity='unit',folder=Path(path),
                      max_epochs=limit,interval=2,patience=3,delta=10.)
        return summary, [x.detach().clone() for x in m.parameters() if x.requires_grad]

    full, expected = run(5,'full')
    partial, _ = run(1,'resumed')
    resumed, actual = run(5,'resumed')
    assert partial['stop_reason']=='epoch_limit'
    assert full['stop_reason']=='plateau'
    assert full['best_validation_nll']==min(p['nll'] for p in full['validation'])
    assert full == resumed
    assert all(torch.equal(a,b) for a,b in zip(expected,actual))
    try:
        fit(student(), train, val, 0, seed=18, identity='different', folder=Path('full'))
    except ValueError:
        pass
    else:
        raise AssertionError('Accepted a checkpoint from incompatible training inputs')
    print('CPU training, validation, early stopping, adapter restore and deterministic resume passed.')


if __name__ == '__main__':
    original = Path.cwd()
    with tempfile.TemporaryDirectory() as folder:
        try:
            os.chdir(folder)
            check()
        finally:
            os.chdir(original)
