import os
import subprocess
import tempfile
import unittest
from pathlib import Path
from unittest import mock

from openpilot.system.updated.lfs_check import lfs_pointer_files

POINTER = b"version https://git-lfs.github.com/spec/v1\noid sha256:" + b"0" * 64 + b"\nsize 123\n"


class TestLfsCheck(unittest.TestCase):
  def setUp(self):
    self._tmp = tempfile.TemporaryDirectory()
    self.path = Path(self._tmp.name)
    # CIは環境変数でgitの設定(lfs.fetchexclude)を与えるので、テスト用リポジトリの設定だけを使う
    self._env = mock.patch.dict(os.environ)
    self._env.start()
    for key in [k for k in os.environ if k.startswith("GIT_CONFIG_")]:
      del os.environ[key]

  def tearDown(self):
    self._env.stop()
    self._tmp.cleanup()

  def make_repo(self, files):
    subprocess.check_call(["git", "init", "-q"], cwd=self.path)
    (self.path / ".gitattributes").write_text("*.onnx filter=lfs diff=lfs merge=lfs -text\n")
    for name, data in files.items():
      (self.path / name).parent.mkdir(parents=True, exist_ok=True)
      (self.path / name).write_bytes(data)
    # LFSのフィルタを通さず、書いた内容のまま登録する
    subprocess.check_call(["git", "-c", "filter.lfs.process=", "-c", "filter.lfs.clean=cat", "-c", "filter.lfs.required=false", "add", "-A"], cwd=self.path)

  def test_pointer_left(self):
    self.make_repo({"models/a.onnx": POINTER, "models/b.onnx": b"\x08real model", "c.txt": POINTER})
    assert lfs_pointer_files(str(self.path)) == ["models/a.onnx"]

  def test_all_downloaded(self):
    self.make_repo({"models/a.onnx": b"\x08real model"})
    assert lfs_pointer_files(str(self.path)) == []

  def test_fetchexclude(self):
    self.make_repo({"models/big_a.onnx": POINTER, "models/a.onnx": POINTER})
    subprocess.check_call(["git", "config", "lfs.fetchexclude", "models/big_*"], cwd=self.path)
    assert lfs_pointer_files(str(self.path)) == ["models/a.onnx"]
