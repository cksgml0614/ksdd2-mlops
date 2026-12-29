#!/usr/bin/env bash
# 학습 서버와 새 모델 시험 서버를 켜고 끈다 (prod, 없으면 stage). 꺼 두면 모의 서버(demo)가 학습 화면을 대신한다.   ./retrain.sh on | off
set -euo pipefail
export KUBECONFIG=${KUBECONFIG:-/etc/rancher/k3s/k3s.yaml}
case "${1:-}" in on) n=1 to=trainer ;; off) n=0 to=demo ;; *) sed -n '2p' "$0"; exit 2 ;; esac
ns=prod; kubectl get ns prod >/dev/null 2>&1 || ns=stage
kubectl -n $ns scale deploy/trainer deploy/model-server-canary --replicas=$n
kubectl -n $ns patch service trainer --type=merge -p "{\"spec\": {\"selector\": {\"app\": \"$to\"}}}"
