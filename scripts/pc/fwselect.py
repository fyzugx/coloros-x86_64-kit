#!/usr/bin/env python3
"""ファームウェアの木から、型に合うものだけを写す (81_build_pc_images.sh が /odm/firmware を作るのに使う)。

元の木は linux-firmware を copy-firmware.sh で展開したもの (zstd で圧縮した .zst のファイルと、WHENCE の Link: から
作られたシンボリックリンク)。シンボリックリンクはリンクのまま写し、リンク先も必ず一緒に写す (切れたリンクを作らない。
例: iwlwifi-cc-a0-77.ucode.zst -> intel/iwlwifi/iwlwifi-cc-a0-77.ucode.zst)。

  fwselect.py <元の木> <写し先> <型>...
    型は元の木からの相対パス。fnmatch の * ? [] が使え (* は / もまたぐ)、ディレクトリに合えばその中身すべて。
    例: 'intel/iwlwifi'  'iwlwifi-*'  'mediatek/mt7*'  'htc_*'
    @<ファイル> : 1 行に 1 つのファイル名 (ドライバーの modinfo の firmware。2026-11-28)。木に .zst 付きで
                  あってもよい。木に無いもの (ドライバーは名乗るが linux-firmware に無い) は数だけを表示する
    !<型>       : 除く (上の型・ファイル名で選んだものから。ただしリンク先として要るものは残す)
"""
import fnmatch
import os
import shutil
import sys


def main():
    if len(sys.argv) < 4:
        print(__doc__)
        return 2
    src = os.path.realpath(sys.argv[1])
    dst = sys.argv[2]
    pats, excl, names, listed = [], [], set(), 0
    for a in sys.argv[3:]:
        if a.startswith("@"):
            with open(a[1:], encoding="utf-8") as f:
                for line in f:
                    line = line.strip()
                    if line:
                        names.add(line)
            listed += 1
        elif a.startswith("!"):
            excl.append(a[1:])
        else:
            pats.append(a)

    def match(rel, p):
        return fnmatch.fnmatchcase(rel, p) or rel.startswith(p.rstrip("/") + "/")

    entries = {}  # 相対パス -> 'f' (ファイル) / 'l' (リンク)
    for root, dirs, files in os.walk(src):
        for name in dirs + files:
            full = os.path.join(root, name)
            rel = os.path.relpath(full, src)
            if os.path.islink(full):
                entries[rel] = "l"
            elif os.path.isfile(full):
                entries[rel] = "f"

    # ファイル名の一覧: そのまま・.zst 付き・* などを含むものは型として
    found_names = set()
    name_pats = [n for n in names if any(c in n for c in "*?[")]
    chosen = set()
    for n in names:
        if n in name_pats:
            continue
        for cand in (n, n + ".zst"):
            if cand in entries:
                chosen.add(cand)
                found_names.add(n)
    pats_all = pats + name_pats
    for rel in entries:
        for p in pats_all:
            if match(rel, p):
                chosen.add(rel)
                break
    unused = [p for p in pats if not any(match(r, p) for r in entries)]
    excluded = {r for r in chosen if any(match(r, p) for p in excl)}
    chosen -= excluded

    # リンク先を足していく (リンクの先がまたリンクでも、ディレクトリでも)
    todo = [r for r in chosen if entries[r] == "l"]
    while todo:
        rel = todo.pop()
        target = os.path.normpath(os.path.join(os.path.dirname(rel), os.readlink(os.path.join(src, rel))))
        if target.startswith(".."):
            sys.exit(f"{rel}: link points outside the tree ({target})")
        if target in entries:
            new = {target}
        else:  # ディレクトリへのリンク
            new = {r for r in entries if r.startswith(target + "/")}
            if not new:
                sys.exit(f"{rel}: broken link ({target})")
        for t in new - chosen:
            chosen.add(t)
            if entries[t] == "l":
                todo.append(t)

    size = 0
    for rel in sorted(chosen):
        s, d = os.path.join(src, rel), os.path.join(dst, rel)
        if entries[rel] == "f" and os.path.isdir(d):
            continue
        os.makedirs(os.path.dirname(d), exist_ok=True)
        if os.path.lexists(d):
            os.remove(d)
        if entries[rel] == "l":
            os.symlink(os.readlink(s), d)
        else:
            shutil.copy2(s, d)
            size += os.path.getsize(s)
    nfile = sum(1 for r in chosen if entries[r] == "f")
    msg = f"  fwselect: {nfile} files + {len(chosen) - nfile} links, {size / 1048576:.0f} MiB"
    if listed:
        literal = len(names) - len(name_pats)
        msg += f" (driver-declared names: {len(found_names)}/{literal} in linux-firmware)"
    if excluded:
        msg += f" (excluded {len(excluded)})"
    if unused:
        msg += f" (no match: {' '.join(unused)})"
    print(msg)
    return 0


if __name__ == "__main__":
    sys.exit(main())
