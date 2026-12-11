#!/usr/bin/env bash
# 実機と同じAGNOSのOSイメージをコンテナにして、実機と同じ手順でビルドし、各プロセスが起動できるかを確かめる。
# PCのビルドでは通るが実機では落ちる問題(コンパイラや警告の設定の違い、Pythonパッケージの違い)を見つけるためのもの。
# ハードウェアに触れる処理と、アップデートの適用は確かめられない。
#
# 使い方: scripts/agnos_build.sh
#   ENGINE=podman でpodmanを使う(既定はdocker)。x86のPCではqemu-user-staticが要る。
set -euo pipefail

cd "$(dirname "$0")/.."
ROOT=$PWD
ENGINE=${ENGINE:-docker}
CACHE_DIR=${AGNOS_CACHE_DIR:-$HOME/.cache/agnos}

AGNOS_VERSION=$(sed -n 's/^ *export AGNOS_VERSION="\(.*\)"/\1/p' launch_env.sh)
read -r SYSTEM_URL SYSTEM_HASH < <(python3 -c '
import json, sys
system = next(p for p in json.load(open(sys.argv[1])) if p["name"] == "system")
print(system["url"], system["hash_raw"])
' openpilot/common/hardware/comma/agnos.json)
IMAGE=agnos-build:$AGNOS_VERSION-${SYSTEM_HASH:0:12}
ROOTFS=$CACHE_DIR/rootfs-$SYSTEM_HASH.tar.zst

# OSイメージのsystemパーティションを、所有者と権限を保ったままtarにする
make_rootfs() {
  local work sudo=()
  work=$(mktemp -d "$CACHE_DIR/work.XXXXXX")

  echo "AGNOS $AGNOS_VERSION のOSイメージを取得: $SYSTEM_URL"
  curl -fsSL --retry 3 "$SYSTEM_URL" | xz -dc > "$work/system.img"
  simg2img "$work/system.img" "$work/system.raw"
  rm "$work/system.img"

  # CIではパスワードなしのsudoでマウントし、手元ではroot権限なしで読めるfuse2fsを使う
  mkdir "$work/mnt"
  if sudo -n true 2> /dev/null; then
    sudo=(sudo)
    sudo mount -o ro,loop "$work/system.raw" "$work/mnt"
  else
    fuse2fs -o ro,fakeroot "$work/system.raw" "$work/mnt"
  fi
  "${sudo[@]}" tar --numeric-owner --xattrs -C "$work/mnt" -cf - . | zstd -T0 -q -o "$ROOTFS.tmp"
  if [ ${#sudo[@]} -gt 0 ]; then sudo umount "$work/mnt"; else fusermount -u "$work/mnt"; fi
  rm -rf "$work"
  mv "$ROOTFS.tmp" "$ROOTFS"
}

if ! "$ENGINE" image inspect "$IMAGE" > /dev/null 2>&1; then
  mkdir -p "$CACHE_DIR"
  [ -f "$ROOTFS" ] || make_rootfs
  if [ "$ENGINE" = podman ]; then
    zstd -dc "$ROOTFS" | podman import --arch arm64 - "$IMAGE"
  else
    zstd -dc "$ROOTFS" | docker import --platform linux/arm64 - "$IMAGE"
  fi
fi

user_opts=(--user "$(id -u):$(id -g)")
if [ "$ENGINE" = podman ]; then
  # SELinuxの環境でも、リポジトリのラベルを書き換えずに書き込めるようにする
  user_opts+=(--userns=keep-id --security-opt label=disable)
fi

# 実機の起動スクリプト(launch_chffrplus.sh)と同じく、/data/openpilotに置き、
# ログインシェルでPython環境を有効にしてからビルドする
# ビルドのキャッシュ(/data/scons_cache)は、実行するユーザーが書き込めるホスト側のディレクトリを使う
SCONS_CACHE_DIR=${AGNOS_SCONS_CACHE_DIR:-$HOME/.cache/agnos-scons}
mkdir -p "$SCONS_CACHE_DIR"
"$ENGINE" run --rm --platform linux/arm64 "${user_opts[@]}" \
  --tmpfs /tmp:rw,exec,mode=1777 --tmpfs /data:rw,exec,mode=1777 \
  -v "$SCONS_CACHE_DIR":/data/scons_cache \
  -v "$ROOT":/data/openpilot -w /data/openpilot \
  -e HOME=/tmp -e CI=1 -e PYTHONPATH=/data/openpilot \
  "$IMAGE" bash -lc '
set -euo pipefail
ln -sfn msgq_repo/msgq msgq
ln -sfn opendbc_repo/opendbc opendbc
ln -sfn rednose_repo/rednose rednose
ln -sfn teleoprtc_repo/teleoprtc teleoprtc
ln -sfn tinygrad_repo/tinygrad tinygrad

# モデルのコンパイルは実機のGPUで動かすので、コンテナでは失敗する。
# 失敗しても最後までビルドし、失敗がモデルだけなら合格とする。
rc=0
scons -k -j"$(nproc)" 2>&1 | tee /tmp/scons.log || rc=$?
if [ $rc -ne 0 ]; then
  failed=$(sed -n "s/^scons: \*\*\* \[\([^]]*\)\].*/\1/p" /tmp/scons.log)
  others=$(echo "$failed" | grep -v "^openpilot/selfdrive/modeld/models/.*_tinygrad\.pkl$" || true)
  if [ -z "$failed" ] || [ -n "$others" ]; then
    echo "ビルドに失敗した: ${others:-scons自体が失敗}"
    exit 1
  fi
  echo "GPUが要るモデルのコンパイルだけ失敗したので続行する"
fi

# 機種はデバイスツリーから読むので、コンテナでは機種ごとに差し替えて確かめる
for device_type in tizi mici; do
echo "== $device_type"
python3 - "$device_type" <<"EOF"
import importlib
import os
import sys
import traceback

from openpilot.common.hardware.comma import hardware
hardware.get_device_type = lambda: sys.argv[1]

from openpilot.common.basedir import BASEDIR
from openpilot.system.manager.process import NativeProcess
from openpilot.system.manager.process_config import procs

importlib.import_module("openpilot.system.manager.manager")

failed = []
for p in procs:
  if not p.enabled:
    continue
  if isinstance(p, NativeProcess):
    path = os.path.join(BASEDIR, p.cwd, p.cmdline[0])
    if not os.access(path, os.X_OK):
      print(f"{p.name}: 実行ファイルがない: {path}")
      failed.append(p.name)
  else:
    try:
      importlib.import_module(p.module)
    except Exception:
      print(f"{p.name}: importに失敗")
      traceback.print_exc()
      failed.append(p.name)

if failed:
  print("起動できないプロセス: " + ", ".join(failed))
  sys.exit(1)
print(f"{len(procs)}個のプロセスを確認した")
EOF
done
'
