"""Rough domain-term score for a real recording without a reference transcript.

Counts correctly recognized course terms vs. known mis-hearings of them.
usage: python3 domain_score.py <transcript.txt> [...]
"""
import re
import sys

GOOD = {
    "graph": r"\bgraphs?\b", "Neo4j": r"\bneo ?4 ?j\b", "Cypher": r"\bcypher\b", "Python": r"\bpython\b",
    "credentials": r"\bcredentials?\b", "client ID": r"\bclient id\b", "secret": r"\bsecrets?\b",
    "projection": r"\bprojections?\b", "PageRank": r"\bpage ?rank\b", "Louvain": r"\blouvain\b",
    "centrality": r"\bcentrality\b", "data science": r"\bdata science\b", "query": r"\bquer(y|ies)\b",
    "session": r"\bsessions?\b", "instance ID": r"\binstance id\b", "text file": r"\btext file\b",
    "edges": r"\bedges?\b", "in memory": r"\bin[- ]memory\b",
}
BAD = {
    "craft/crap/graft→graph": r"\b(craft|crafted|crap|graft|brush)\b", "4J/for J→Neo4j": r"\b(4j|for j|your j)\b",
    "cipher→Cypher": r"\bcipher\b", "iPhone/bike on→Python": r"\b(iphone|bike on|by on)\b",
    "potentials→credentials": r"\bpotentials\b", "tax file→text file": r"\btax file\b",
    "climate ID→client ID": r"\bclimate id\b", "circuit→secret": r"\bcircuit\b",
    "readies/twinies/critiers→queries": r"\b(readies|twinies|critiers|queen)\b", "low end→Louvain": r"\blow end\b",
    "central notes→centrality": r"\bcentral notes\b", "data size/sites→data science": r"\bdata (size|sites)\b",
    "seion/ATI": r"\b(seion|ati)\b", "Insta's ID": r"\binsta'?s id\b",
}


def count(text, table):
    return {k: len(re.findall(p, text, re.I)) for k, p in table.items()}


for path in sys.argv[1:]:
    t = open(path, encoding="utf-8").read()
    g, b = count(t, GOOD), count(t, BAD)
    gs, bs = sum(g.values()), sum(b.values())
    print(f"\n== {path.split('/')[-1]}   正确术语 {gs} 次 · 已知误识别 {bs} 次 · 正确占比 {gs / max(1, gs + bs) * 100:.0f}%")
    print("  正确:", ", ".join(f"{k}×{v}" for k, v in g.items() if v))
    print("  错误:", ", ".join(f"{k}×{v}" for k, v in b.items() if v) or "无")
