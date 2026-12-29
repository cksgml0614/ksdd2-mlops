#!/usr/bin/env bash
# LLM(Qwen2.5 7B)을 k3s 밖에서 켜고 끈다. api 가 이 서버의 8090 포트로 묻는다.   ./llm.sh on | off
set -euo pipefail
DIR="$HOME/llm-models"; FILE=Qwen2.5-7B-Instruct-Q4_K_M.gguf
IMAGE=ghcr.io/ggml-org/llama.cpp@sha256:f332d5c5c4e4372fdd5c9fa44e8de2f8fc26a238e0ac6129c4d1080a8cfeccc4   # 팀 클러스터와 같은 이미지

case "${1:-}" in
    on)
        [ -e /etc/cdi/nvidia.yaml ] || { echo "GPU 준비가 안 됐습니다 (README 의 'LLM' 참고)" >&2; exit 1; }
        mkdir -p "$DIR"
        if [ ! -s "$DIR/$FILE" ]; then   # 약 4.7GB. 끊기면 다시 실행할 때 이어받는다
            curl -fL -C - -o "$DIR/$FILE.part" "https://huggingface.co/bartowski/Qwen2.5-7B-Instruct-GGUF/resolve/main/$FILE"
            mv "$DIR/$FILE.part" "$DIR/$FILE"
        fi
        podman run -d --replace --name llm --device nvidia.com/gpu=all -p 8090:8090 -v "$DIR:/models:ro" "$IMAGE" \
            -m "/models/$FILE" --host 0.0.0.0 --port 8090 -ngl 99 -c 4096 --alias qwen ;;
    off) podman stop llm ;;
    *) sed -n '2p' "$0"; exit 2 ;;
esac
