"""
Layout optimizer: find the best way to share the 26 letters between N keys.

Objective (what a person feels): when you type a word, how often is the decoder's
first suggestion the word you meant?  With oracle word frequencies that is

    top1 = sum over key-patterns of  max_freq(pattern) / sum of all word freqs

(higher is better; 1.0 would mean no word ever collides with another).  A small
penalty keeps the load on the keys balanced so one key does not carry half the
alphabet's traffic.  Search is simulated annealing over single-letter moves/swaps.

    python optimizer/optimize_layout.py --keys 12 --cols 4 --out layouts/12-key-opt.ini
    python optimizer/optimize_layout.py --evaluate layouts/12-key.ini layouts/8-key.ini

Needs numpy.  Reads data/lexicon.txt (built by build_lexicon.py).
"""
from __future__ import annotations

import argparse
import math
import random
from pathlib import Path

import numpy as np

ROOT = Path(__file__).resolve().parent.parent
LETTERS = "abcdefghijklmnopqrstuvwxyz"
MAXLEN = 14


def load_words(path: Path, top: int):
    words, freqs = [], []
    for line in path.read_text(encoding="utf-8").splitlines():
        if line.startswith("#"):
            continue
        _, w, f = line.split()
        if w.isalpha() and len(w) <= MAXLEN:
            words.append(w)
            freqs.append(float(f))
        if len(words) >= top:
            break
    mat = np.zeros((len(words), MAXLEN), dtype=np.int64)
    for i, w in enumerate(words):
        for j, ch in enumerate(w):
            mat[i, j] = ord(ch) - 96            # 1..26, 0 = padding
    return mat, np.array(freqs)


class Scorer:
    def __init__(self, mat, freqs, n_keys, balance):
        self.mat, self.freqs, self.n = mat, freqs, n_keys
        self.total = freqs.sum()
        self.balance = balance
        # letter weight: how often each letter is typed (for the balance term)
        w = np.zeros(27)
        for j in range(mat.shape[1]):
            np.add.at(w, mat[:, j], freqs)
        w[0] = 0
        self.letter_w = w / w.sum()
        self.pow = (n_keys + 1) ** np.arange(mat.shape[1], dtype=np.int64)

    def top1(self, assign):                      # assign[letter 1..26] -> key 0..n-1
        keymap = np.zeros(27, dtype=np.int64)
        keymap[1:] = np.asarray(assign) + 1
        codes = keymap[self.mat] @ self.pow
        order = np.argsort(codes, kind="stable")
        c, f = codes[order], self.freqs[order]
        start = np.r_[True, c[1:] != c[:-1]]
        idx = np.flatnonzero(start)
        best = np.maximum.reduceat(f, idx)
        return best.sum() / self.total

    def imbalance(self, assign):
        load = np.zeros(self.n)
        for l in range(26):
            load[assign[l]] += self.letter_w[l + 1]
        ideal = 1.0 / self.n
        return float(np.abs(load - ideal).sum() / 2)

    def score(self, assign):
        return self.top1(assign) - self.balance * self.imbalance(assign)


def anneal(sc: Scorer, iters: int, seed: int, init=None):
    rng = random.Random(seed)
    n = sc.n
    if init is None:
        assign = [i % n for i in range(26)]
        rng.shuffle(assign)
    else:
        assign = list(init)
    cur = sc.score(assign)
    best, best_assign = cur, assign[:]
    t0, t1 = 0.01, 0.0002
    for it in range(iters):
        t = t0 * (t1 / t0) ** (it / iters)
        cand = assign[:]
        if rng.random() < 0.5:
            l = rng.randrange(26)
            k = rng.randrange(n)
            if cand[l] == k or sum(1 for a in cand if a == cand[l]) == 1:
                continue
            cand[l] = k
        else:
            a, b = rng.sample(range(26), 2)
            if cand[a] == cand[b]:
                continue
            cand[a], cand[b] = cand[b], cand[a]
        s = sc.score(cand)
        if s >= cur or rng.random() < math.exp((s - cur) / t):
            assign, cur = cand, s
            if cur > best:
                best, best_assign = cur, assign[:]
    return best_assign


def emit_ini(assign, n, cols, name):
    groups = [[] for _ in range(n)]
    for l, k in enumerate(assign):
        groups[k].append(LETTERS[l])
    # most frequent letters first inside a key, keys ordered by their first letter's rank
    rank = {c: i for i, c in enumerate("etaoinshrdlcumwfgypbvkjxqz")}
    for g in groups:
        g.sort(key=rank.get)
    groups.sort(key=lambda g: rank[g[0]])
    lines = ["[meta]", f"name={name}", f"keys={n}", f"cols={cols}", "", "[keys]"]
    for i, g in enumerate(groups, 1):
        lines.append(f"{i}={','.join(c.upper() for c in g)}")
    return "\n".join(lines) + "\n"


def read_layout(path: Path):
    import configparser
    cp = configparser.ConfigParser()
    cp.optionxform = str
    cp.read(path, encoding="utf-8")
    assign = [0] * 26
    keys = sorted(cp["keys"], key=int)
    for k, name in enumerate(keys):
        for ch in cp["keys"][name].split(","):
            ch = ch.strip().lower()
            if ch:
                assign[ord(ch) - 97] = k
    return assign, len(keys)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--keys", type=int, default=12)
    ap.add_argument("--cols", type=int, default=0)
    ap.add_argument("--iters", type=int, default=4000)
    ap.add_argument("--restarts", type=int, default=4)
    ap.add_argument("--top", type=int, default=20000, help="use the N most frequent words")
    ap.add_argument("--balance", type=float, default=0.15, help="weight of the key-load balance penalty")
    ap.add_argument("--seed", type=int, default=1)
    ap.add_argument("--out", default="")
    ap.add_argument("--init", default="", help="start from an existing layout .ini")
    ap.add_argument("--evaluate", nargs="*", help="just score these layout files")
    args = ap.parse_args()

    mat, freqs = load_words(ROOT / "data" / "lexicon.txt", args.top)

    if args.evaluate:
        for p in args.evaluate:
            a, n = read_layout(Path(p))
            sc = Scorer(mat, freqs, n, args.balance)
            print(f"{Path(p).name:22s} keys={n:2d}  top-1 {100*sc.top1(a):5.1f}%  imbalance {sc.imbalance(a):.3f}")
        return

    sc = Scorer(mat, freqs, args.keys, args.balance)
    init = read_layout(Path(args.init))[0] if args.init else None
    best_assign, best = None, -1
    for r in range(args.restarts):
        a = anneal(sc, args.iters, args.seed + r, init)
        s = sc.score(a)
        print(f"restart {r}: top-1 {100*sc.top1(a):.1f}%  imbalance {sc.imbalance(a):.3f}")
        if s > best:
            best, best_assign = s, a
    cols = args.cols or (4 if args.keys > 5 else args.keys)
    ini = emit_ini(best_assign, args.keys, cols, f"optimized {args.keys}-key")
    out = Path(args.out) if args.out else ROOT / "layouts" / f"optimized-{args.keys}-key.ini"
    out.write_text(ini, encoding="utf-8")
    print(f"wrote {out}\n{ini}")


if __name__ == "__main__":
    main()
