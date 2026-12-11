import fnmatch
import subprocess
from pathlib import Path

LFS_POINTER_PREFIX = b"version https://git-lfs.github.com/spec/v1\n"


def _excluded(name: str, patterns: str) -> bool:
  # lfs.pyのexcludedと同じ解釈(取得しない指定のファイルは確認から外す)
  for pattern in filter(None, patterns.split(",")):
    pattern = pattern.strip().lstrip("/").rstrip("/")
    paths = [name, *(str(p) for p in Path(name).parents)]
    if "/" not in pattern:
      paths.extend(Path(name).parts)
    if pattern and any(fnmatch.fnmatchcase(p, pattern) for p in paths):
      return True
  return False


def lfs_pointer_files(path: str) -> list[str]:
  """LFSの取得後も、中身ではなく参照情報のまま残っているファイルを返す"""
  out = subprocess.check_output(["git", "ls-files", "-z", ":(attr:filter=lfs)"], cwd=path)
  exclude = subprocess.run(["git", "config", "--get", "lfs.fetchexclude"], cwd=path, capture_output=True, text=True).stdout.strip()
  pointers = []
  for name in filter(None, out.decode(errors="surrogateescape").split("\0")):
    if exclude and _excluded(name, exclude):
      continue
    try:
      with open(f"{path}/{name}", "rb") as f:
        if f.read(len(LFS_POINTER_PREFIX)) == LFS_POINTER_PREFIX:
          pointers.append(name)
    except (FileNotFoundError, IsADirectoryError):
      pass
  return pointers
