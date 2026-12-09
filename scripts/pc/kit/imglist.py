#!/usr/bin/env python3
"""マウントしたイメージ (ディレクトリの木) の中身を、1 行 1 ファイルの一覧にする。組み立て直した結果を前と比べるため。

  imglist.py <木> > list.tsv

各行: 種類  パス  mode  uid  gid  大きさ  中身 (SHA-256 / リンク先)  SELinux のラベル  ケーパビリティ (16 進)
mkfs.erofs はファイルシステムの UUID などが毎回変わるので、イメージのファイルそのものではなく中身を比べる。
"""
import hashlib
import os
import stat
import sys


def xattr(p, name):
    try:
        v = os.getxattr(p, name, follow_symlinks=False)
    except OSError:
        return '-'
    return v.rstrip(b'\0').decode('utf-8', 'replace') if name == 'security.selinux' else v.hex()


def sha256(p):
    h = hashlib.sha256()
    with open(p, 'rb') as f:
        for b in iter(lambda: f.read(1 << 20), b''):
            h.update(b)
    return h.hexdigest()


def main(root):
    out = sys.stdout
    for d, dirs, files in os.walk(root):
        dirs.sort()
        for n in sorted(files) + dirs:
            p = os.path.join(d, n)
            st = os.lstat(p)
            m = st.st_mode
            if stat.S_ISREG(m):
                kind, val = 'f', sha256(p)
            elif stat.S_ISLNK(m):
                kind, val = 'l', os.readlink(p)
            elif stat.S_ISDIR(m):
                kind, val = 'd', '-'
            elif stat.S_ISCHR(m) or stat.S_ISBLK(m):
                kind, val = 'c' if stat.S_ISCHR(m) else 'b', f'{os.major(st.st_rdev)}:{os.minor(st.st_rdev)}'
            else:
                kind, val = '?', '-'
            size = st.st_size if kind == 'f' else 0
            rel = os.path.relpath(p, root)
            out.write(f'{kind}\t{rel}\t{stat.S_IMODE(m):o}\t{st.st_uid}\t{st.st_gid}\t{size}\t{val}\t'
                      f'{xattr(p, "security.selinux")}\t{xattr(p, "security.capability")}\n')


if __name__ == '__main__':
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    main(sys.argv[1])
