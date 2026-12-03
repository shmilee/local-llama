#!/usr/bin/env bash
# 下载 vLLM 预编译 wheel 到 download/（幂等，可重复执行）
#
# 与 llamacpp-src.sh 同一套路，只是下载物从源码换成官方预编译 wheel：
#   wheels.vllm.ai 由 BuildKite 在每次 push 到 main 时自动构建（per-commit
#   路径存 S3，不随 /nightly 滚动删除）。直连 S3 在国内不稳定，建议经代理
#   运行本脚本（curl 认 http_proxy/https_proxy/ALL_PROXY）；wheel 就位后
#   pixi 从 download/ 本地解析安装（见 pixi.toml vllm-cuda find-links），
#   不再需要联网同步。
#
# 用法（无需 pixi 环境——环境安装本身依赖本产物）：
#   bash scripts/vllm-download-wheel.sh
#
# 所需环境变量（缺省值即当前 pin，可由 pixi activation 覆盖）：
#   VLLM_WHEEL_COMMIT   commit 全 SHA
#   VLLM_WHEEL_VERSION  wheel 版本号（PEP 440，含 +g<short sha> 本地标签）
#   VLLM_WHEEL_SHA256   校验和（防代理/传输损坏）
#   VLLM_WHEEL_BASE     下载基址（默认 https://wheels.vllm.ai，可指内网镜像）
set -euo pipefail

COMMIT="${VLLM_WHEEL_COMMIT:-cd1ee5c4b060ac709782beb2a1522f8499cc03fa}"
VERSION="${VLLM_WHEEL_VERSION:-0.35.0rc1.dev85+gcd1ee5c4b}"
SHA256="${VLLM_WHEEL_SHA256:-1159cd54767be56e4bd024972942de9b5ba6025a6c484c7ba06c9f5b0636ff34}"
BASE="${VLLM_WHEEL_BASE:-https://wheels.vllm.ai}"

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DL_DIR="$ROOT/download"

# x86_64 / abi3 wheel（cp38-abi3 兼容环境内 python 3.12）
FILE="vllm-${VERSION}-cp38-abi3-manylinux_2_28_x86_64.whl"
# URL 中本地版本号的 + 须转义为 %2B
URL="$BASE/$COMMIT/${FILE/+/%2B}"

mkdir -p "$DL_DIR"

verify() {
    [ "$(sha256sum "$DL_DIR/$FILE" | cut -d' ' -f1)" = "$SHA256" ]
}

if [ -f "$DL_DIR/$FILE" ] && verify; then
    echo "wheel 已就绪（校验通过）: download/$FILE"
    exit 0
fi

[ -f "$DL_DIR/$FILE" ] && echo "已存在但校验不符，重新下载..."
echo "下载: $URL"
# -C -：断点续传（S3 链路不稳时从断点继续）；--retry：瞬时错误重试
curl -fL --retry 5 --retry-all-errors -C - -o "$DL_DIR/$FILE" "$URL"

if verify; then
    echo "wheel 就绪: download/$FILE ($(du -h "$DL_DIR/$FILE" | cut -f1))"
    echo "下一步: pixi install -e vllm-cuda   # 从 download/ 本地解析安装"
else
    echo "FATAL: sha256 校验失败（期望 $SHA256）" >&2
    rm -f "$DL_DIR/$FILE"
    exit 1
fi
