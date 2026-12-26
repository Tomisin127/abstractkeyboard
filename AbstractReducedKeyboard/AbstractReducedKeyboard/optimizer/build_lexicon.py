"""
Build the language-model files used by the keyboard.

Inputs  (optimizer/source/)
  frequency_dictionary_en_82_765.txt        word count            (general English)
  frequency_bigramdictionary_en_243_342.txt w1 w2 count           (word pairs)
  corpus_words.txt                          word,count            (encyclopedic corpus; used only
                                                                   as a spelling filter + long tail)

Outputs (data/)
  lexicon_rare.txt   same format; rarer words, searched only when lexicon.txt has few matches
  lexicon.txt        "UPPER lower freq" per line, most frequent first.  The upper-case copy is
                     what the keyboard rewrites into key codes at start-up (one fast StrReplace
                     per letter), so the file is layout independent.  '^' stands for an
                     apostrophe in the upper-case column.
  word_bigrams.txt   "prev next:P next:P ..." (P = P(next|prev) x 1e6)
  letter_model.txt   "key count" - letter trigrams with ^^ start and $ end padding, used only to
                     guess words that are not in the dictionary.

Run from anywhere:  python optimizer/build_lexicon.py
"""
from __future__ import annotations

import math
import re
from collections import Counter, defaultdict
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SRC = ROOT / "optimizer" / "source"
OUT = ROOT / "data"

ALPHA = re.compile(r"^[a-z]+$")
# roman numerals (iii, xiv ...) pollute the letter model with "iii"-style runs
ROMAN = re.compile(r"^m{0,3}(cm|cd|d?c{0,3})(xc|xl|l?x{0,3})(ix|iv|v?i{0,3})$")

# Two-letter words that are real English; the web dictionary contains lots of junk pairs.
TWO = set("am an as at be by do go he hi if in is it me my no of oh ok on or so to up us we ah eh ha hm mm uh um yo ya ye ex id pa ma".split())

# word -> relative weight (same scale as the web dictionary: the = 23e9)
CONTRACTIONS = {
    "i'm": 700, "i'll": 250, "i've": 380, "i'd": 220,
    "it's": 900, "that's": 450, "there's": 200, "what's": 220, "he's": 230, "she's": 170,
    "let's": 220, "here's": 90, "who's": 60, "where's": 40, "how's": 30, "when's": 15,
    "you're": 380, "we're": 230, "they're": 230, "you'll": 120, "we'll": 110, "they'll": 60,
    "you've": 160, "we've": 110, "they've": 70, "you'd": 70, "he'd": 40, "she'd": 30, "we'd": 40,
    "don't": 800, "doesn't": 260, "didn't": 340, "can't": 400, "won't": 170, "isn't": 190,
    "wasn't": 180, "aren't": 100, "weren't": 60, "haven't": 140, "hasn't": 60, "hadn't": 50,
    "wouldn't": 130, "couldn't": 130, "shouldn't": 70, "ain't": 40, "mustn't": 4, "needn't": 3,
    "o'clock": 20, "y'all": 25,
}
SCALE = 23_135_851_162 / 40000.0  # CONTRACTIONS weights: 40000 == as frequent as "the"


def load_pairs(path: Path, cols: int):
    for line in path.read_text(encoding="utf-8", errors="replace").splitlines():
        p = line.split()
        if len(p) == cols + 1:
            try:
                yield p[:cols], int(p[cols])
            except ValueError:
                pass


def main() -> None:
    web = {w[0]: c for w, c in load_pairs(SRC / "frequency_dictionary_en_82_765.txt", 1)}
    corpus = {}
    for line in (SRC / "corpus_words.txt").read_text(encoding="utf-8", errors="replace").splitlines():
        if "," in line:
            w, c = line.rsplit(",", 1)
            if ALPHA.match(w):
                corpus[w] = int(float(c))

    lex: dict[str, float] = {}
    # 1. web dictionary, filtered
    rank = 0
    for w, c in sorted(web.items(), key=lambda kv: -kv[1]):
        rank += 1
        if not ALPHA.match(w):
            continue
        if len(w) == 1 and w not in "ai":
            continue
        if len(w) == 2 and w not in TWO:
            continue
        # drop web junk: must be a common word, or also attested in the corpus
        if rank > 30000 and corpus.get(w, 0) < 3:
            continue
        lex[w] = float(c)

    # 2. corpus tail: valid-looking words the web list lacks, heavily discounted
    top_web = max(web.values())
    top_corpus = max(corpus.values())
    for w, c in corpus.items():
        if w in lex or len(w) < 3 or c < 12:
            continue
        lex[w] = max(1.0, c / top_corpus * top_web * 0.02)

    # 2b. rarer corpus words (names, places, technical terms): second file, searched only
    #     when the main lexicon has too few matches for what was typed
    rare: dict[str, float] = {}
    for w, c in corpus.items():
        if w in lex or not (3 <= len(w) <= 14) or c < 3 or ROMAN.match(w):
            continue
        rare[w] = max(1.0, c / top_corpus * top_web * 0.02)

    # 3. contractions
    for w, k in CONTRACTIONS.items():
        lex[w] = k * SCALE

    items = sorted(lex.items(), key=lambda kv: -kv[1])
    total = sum(lex.values())
    # rescale to integers that stay well under 2^53 and keep rare words >= 1
    f = 1_000_000_000 / items[0][1]
    lines = [f"#total {int(total * f)}"]
    for w, c in items:
        fr = max(1, int(c * f))
        lines.append(f"{w.upper().replace(chr(39), '^')} {w} {fr}")
    (OUT / "lexicon.txt").write_text("\n".join(lines) + "\n", encoding="utf-8")
    print(f"lexicon.txt: {len(items)} words")

    rlines = []
    for w, c in sorted(rare.items(), key=lambda kv: -kv[1]):
        rlines.append(f"{w.upper()} {w} {max(1, int(c * f))}")
    (OUT / "lexicon_rare.txt").write_text("\n".join(rlines) + "\n", encoding="utf-8")
    print(f"lexicon_rare.txt: {len(rlines)} words")

    # word bigrams: keep pairs whose words are both in the lexicon
    uni = {w: int(c * f) for w, c in lex.items()}
    bi = []
    prev_tot: dict[str, int] = defaultdict(int)
    for (a, b), c in load_pairs(SRC / "frequency_bigramdictionary_en_243_342.txt", 2):
        if a in uni and b in uni:
            bi.append((a, b, c))
            prev_tot[a] += c
    # one line per previous word:  prev next:P next:P ...   (P = P(next|prev) * 1e6)
    rows: dict[str, list[tuple[str, int]]] = defaultdict(list)
    for a, b, c in bi:
        rows[a].append((b, max(1, int(c / prev_tot[a] * 1_000_000))))
    out = []
    kept = 0
    for a in sorted(rows, key=lambda k: -prev_tot[k]):
        nxt = sorted(rows[a], key=lambda t: -t[1])[:30]
        kept += len(nxt)
        out.append(a + " " + " ".join(f"{b}:{p}" for b, p in nxt))
    (OUT / "word_bigrams.txt").write_text("\n".join(out) + "\n", encoding="utf-8")
    print(f"word_bigrams.txt: {kept} pairs in {len(out)} rows")

    # letter trigram model with word-boundary padding. Trained on frequent words (damped) AND on
    # every rare/corpus word at type level, so names and foreign-looking spellings are covered.
    tri: Counter = Counter()

    def feed(w: str, weight: float) -> None:
        s = "^^" + w + "$"
        for i in range(len(s) - 2):
            tri[s[i : i + 3]] += weight

    for w, c in lex.items():
        if len(w) > 1 and ROMAN.match(w):
            continue
        feed(w, (c * f) ** 0.25)
    for w in list(rare) + [w for w in corpus if w not in lex and w not in rare and len(w) >= 3 and corpus[w] >= 2]:
        if not ROMAN.match(w):
            feed(w, 20.0)
    scale = 1000.0 / max(tri.values())
    rows = [f"{k} {max(1, int(v * scale * 1000))}" for k, v in tri.most_common()]
    (OUT / "letter_model.txt").write_text("\n".join(rows) + "\n", encoding="utf-8")
    print(f"letter_model.txt: {len(rows)} trigrams")


if __name__ == "__main__":
    main()
