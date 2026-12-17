"""Deterministic split, token budgets and validation stopping policy."""
from dataclasses import dataclass
from hashlib import sha256
import math
import random
import unicodedata


def group_key(row):
    # Keep the same incoming message together across tone, context and intent changes.
    line = row['user'].rsplit('\n',1)[-1].partition(': ')[-1]
    text = unicodedata.normalize('NFKC', line).casefold()
    return ''.join(c for c in text if c.isalnum()) or text.strip()


def split(rows):
    prior = {group_key(r) for r in rows if 'scenario' not in r}
    train, valid = [], []
    for row in rows:
        key = group_key(row)
        bucket = int(sha256(key.encode()).hexdigest()[:8],16) % 10
        (valid if bucket == 0 and key not in prior else train).append(row)
    return train, valid


def groups(data, seed):
    rng = random.Random(seed)
    ordered = list(data)
    rng.shuffle(ordered)
    ordered.sort(key=lambda item: len(item[0]) // 24)
    batches, current, targets = [], [], 0
    for ids, prefix in ordered:
        n = len(ids) - prefix
        if not (0 < prefix < len(ids) <= 1024):
            raise ValueError('Empty or oversized training sequence')
        if current and (len(current) >= 16 or targets+n > 1024 or (len(current)+1)*(len(ids)+23) > 4800):
            batches.append(current)
            current, targets = [], 0
        current.append((ids, prefix))
        targets += n
    if current:
        batches.append(current)
    rng.shuffle(batches)
    return batches


@dataclass
class Plateau:
    patience: int = 5
    delta: float = 0.002
    best_loss: float = math.inf
    best_step: int = 0
    reference: float = math.inf
    stale: int = 0

    def observe(self, loss, step):
        if not math.isfinite(loss):
            raise ArithmeticError('Non-finite validation loss')
        improved = loss < self.best_loss
        if improved:
            self.best_loss, self.best_step = loss, step
        if loss < self.reference - self.delta:
            self.reference, self.stale = loss, 0
        else:
            self.stale += 1
        return improved

    @property
    def converged(self):
        return self.stale >= self.patience
