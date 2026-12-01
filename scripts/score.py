"""Score an ASR transcript against the reference lecture: word error rate + AI-term hit rate.

usage: python3 score.py <reference.txt> <glossary.tsv> <hyp.txt> [<hyp2.txt> ...]
"""
import difflib
import re
import sys


def words(text: str) -> list[str]:
    text = text.lower().replace("-", " ")
    text = re.sub(r"[^a-z0-9' ]+", " ", text)
    return text.split()


def squash(text: str) -> str:
    return re.sub(r"[^a-z0-9]", "", text.lower())


def wer(ref: list[str], hyp: list[str]) -> float:
    d = list(range(len(hyp) + 1))
    for i in range(1, len(ref) + 1):
        prev, d[0] = d[0], i
        for j in range(1, len(hyp) + 1):
            cur = min(d[j] + 1, d[j - 1] + 1, prev + (ref[i - 1] != hyp[j - 1]))
            prev, d[j] = d[j], cur
    return d[len(hyp)] / max(1, len(ref))


def load_terms(path: str) -> list[str]:
    terms = []
    for line in open(path, encoding="utf-8"):
        line = line.strip()
        if line and not line.startswith("#") and "\t" in line:
            terms.append(line.split("\t")[0])
    return sorted(terms, key=len, reverse=True)


def term_counts(text: str, terms: list[str]) -> dict[str, int]:
    """Count terms on word boundaries, ignoring case/spaces/hyphens; longest terms claim text first."""
    toks = words(text)
    used = [False] * len(toks)
    counts = {}
    for t in terms:
        target = squash(t)
        n = 0
        for i in range(len(toks)):
            acc = ""
            for j in range(i, min(len(toks), i + 4)):
                acc += toks[j]
                if acc == target or acc == target + "s":
                    if not any(used[i : j + 1]):
                        for k in range(i, j + 1):
                            used[k] = True
                        n += 1
                    break
                if len(acc) >= len(target) + 1:
                    break
        if n:
            counts[t] = n
    return counts


def main():
    ref_text = open(sys.argv[1], encoding="utf-8").read()
    terms = load_terms(sys.argv[2])
    ref_w = words(ref_text)
    ref_terms = term_counts(ref_text, terms)
    total = sum(ref_terms.values())
    for path in sys.argv[3:]:
        hyp_text = open(path, encoding="utf-8").read()
        hyp_w = words(hyp_text)
        hyp_terms = term_counts(hyp_text, terms)
        hit = sum(min(c, hyp_terms.get(t, 0)) for t, c in ref_terms.items())
        missed = [t for t, c in ref_terms.items() if hyp_terms.get(t, 0) < c]
        print(f"\n== {path}")
        print(f"WER {wer(ref_w, hyp_w) * 100:.1f}%   术语命中 {hit}/{total} ({hit / total * 100:.0f}%)")
        print("漏掉/识别错的术语:", ", ".join(missed) or "无")
        subs = []
        sm = difflib.SequenceMatcher(a=ref_w, b=hyp_w, autojunk=False)
        for op, i1, i2, j1, j2 in sm.get_opcodes():
            if op != "equal":
                subs.append(f"{' '.join(ref_w[i1:i2]) or '∅'} → {' '.join(hyp_w[j1:j2]) or '∅'}")
        print("全部差异:", " | ".join(subs))


if __name__ == "__main__":
    main()
