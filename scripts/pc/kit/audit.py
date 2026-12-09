#!/usr/bin/env python3
"""キットに入れるものに、配れない物 (ColorOS のファーム・Google のイメージから取り出したもの) が混ざっていないかを調べる。

  audit.py forbid:<dir> ... allow:<dir> ... check:<dir> ... [text:<dir> ...]

  forbid: 配れない物の木 (マウントした ColorOS のイメージ、Google のイメージから取り出した部品など)
  allow : 配れる元の木 (AOSP のイメージなど)。ここにもある一致は「AOSP にもある」として数えない
  check : キットに入れるものの木。forbid のファイルと中身 (SHA-256) が同じファイルを探す
  text  : 文字のファイルの木 (スクリプトや設定)。forbid の文字のファイルと同じ行 (30 文字以上) を探す
  ok    : 確かめて問題ないとした行の一覧のファイル (1 行に 1 つ。前後の空白は無視。# で始まる行は説明)。
          Android の XML のお決まりの書き出しなど、どこにでもある行を数えないため

一致が 1 つでもあれば終了コード 1。64 バイト未満のファイルは比べない (空のファイルや "1" だけのファイルは偶然一致する)。
"""
import hashlib
import os
import stat
import sys
from collections import defaultdict

MIN_SIZE = 64
MIN_LINE = 30
TEXT_MAX = 2 * 1024 * 1024


def walk(root):
    for d, dirs, files in os.walk(root, followlinks=False):
        for n in files:
            p = os.path.join(d, n)
            try:
                st = os.lstat(p)
            except OSError:
                continue
            if stat.S_ISREG(st.st_mode):
                yield p, st.st_size


def sha256(p):
    h = hashlib.sha256()
    with open(p, 'rb') as f:
        for b in iter(lambda: f.read(1 << 20), b''):
            h.update(b)
    return h.hexdigest()


def text_lines(p, size):
    if size > TEXT_MAX:
        return None
    try:
        with open(p, 'rb') as f:
            data = f.read()
    except OSError:
        return None
    if b'\0' in data[:8192]:
        return None
    out = set()
    for raw in data.splitlines():
        s = raw.strip()
        if len(s) >= MIN_LINE:
            out.add(s)
    return out


def main(args):
    roots = defaultdict(list)
    for a in args:
        kind, _, d = a.partition(':')
        if kind not in ('forbid', 'allow', 'check', 'text', 'ok') or not d:
            sys.exit(__doc__)
        roots[kind].append(d)
    ok_lines = set()
    for f in roots['ok']:
        with open(f, 'rb') as fh:
            for raw in fh.read().splitlines():
                s = raw.strip()
                if s and not s.startswith(b'#'):
                    ok_lines.add(s)

    # ---- 中身が同じファイル
    cand = defaultdict(list)            # size -> [path]
    for r in roots['check']:
        for p, sz in walk(r):
            if sz >= MIN_SIZE:
                cand[sz].append(p)
    ncand = sum(len(v) for v in cand.values())
    cand_hash = {}                      # path -> sha256 (必要になったものだけ)

    def hashes_for(size):
        out = defaultdict(list)
        for p in cand[size]:
            if p not in cand_hash:
                cand_hash[p] = sha256(p)
            out[cand_hash[p]].append(p)
        return out

    def index(rs):
        found = defaultdict(list)       # sha256 -> [path]
        for r in rs:
            for p, sz in walk(r):
                if sz in cand:
                    try:
                        found[sha256(p)].append(p)
                    except OSError:
                        pass
        return found

    forbid_idx = index(roots['forbid'])
    allow_idx = index(roots['allow'])
    hits = []
    for sz in cand:
        for h, ps in hashes_for(sz).items():
            if h in forbid_idx and h not in allow_idx:
                hits.append((ps, forbid_idx[h]))
    print(f'== 同じ中身のファイル: 調べた {ncand} 個 (check), 一致 {len(hits)}')
    for ps, fs in sorted(hits):
        for p in ps:
            print(f'  {p}')
        print(f'    = {fs[0]}' + (f' (ほか {len(fs) - 1})' if len(fs) > 1 else ''))

    # ---- 同じ行
    want = defaultdict(set)             # line -> {candidate path}
    for r in roots['text']:
        for p, sz in walk(r):
            ls = text_lines(p, sz)
            for s in ls or ():
                if s not in ok_lines:
                    want[s].add(p)

    def scan(rs):
        seen = defaultdict(set)         # line -> {path}
        for r in rs:
            for p, sz in walk(r):
                ls = text_lines(p, sz)
                if ls:
                    for s in ls & want.keys():
                        seen[s].add(p)
        return seen

    line_hits = defaultdict(list)       # candidate path -> [(line, forbid path)]
    if want:
        fseen = scan(roots['forbid'])
        aseen = scan(roots['allow'])
        for s, fps in fseen.items():
            if s in aseen:
                continue
            for c in want[s]:
                line_hits[c].append((s, sorted(fps)[0]))
    print(f'== 同じ行 ({MIN_LINE} 文字以上、AOSP に無いもの): 調べた行 {len(want)}, 一致したファイル {len(line_hits)}')
    for c in sorted(line_hits):
        hs = line_hits[c]
        print(f'  {c}: {len(hs)} 行')
        for s, f in hs[:8]:
            print(f'    {s.decode("utf-8", "replace")[:140]}')
            print(f'      = {f}')
    return 1 if hits or line_hits else 0


if __name__ == '__main__':
    sys.exit(main(sys.argv[1:]))
