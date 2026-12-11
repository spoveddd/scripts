"""Minimal filesystem double for transaction tests; never used by copy_site."""
import fnmatch
import os
from pathlib import Path
import shutil
import sys

src, dst = map(Path, sys.argv[-2:])
dst.mkdir(parents=True, exist_ok=True)
if '--delete' in sys.argv:
    for p in dst.iterdir():
        if p.is_dir() and not p.is_symlink(): shutil.rmtree(p)
        else: p.unlink()
if os.environ.get('INJECT_FAILURE') == 'commit' and '--delete' in sys.argv and src.name.startswith('.copy_site-stage.'):
    (dst / 'partial-copy').write_text('partial failure')
    sys.exit(23)
excludes = [s.split('=', 1)[1] for s in sys.argv[1:] if s.startswith('--exclude=')]
def ignore(directory, names):
    rel = '/' + Path(directory).relative_to(src).as_posix().strip('./')
    return [name for name in names if any(fnmatch.fnmatch((rel.rstrip('/') + '/' + name), e) for e in excludes)]
shutil.copytree(src, dst, dirs_exist_ok=True, symlinks=True, ignore=ignore)
