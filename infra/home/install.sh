#!/usr/bin/env bash
# 집 서버 한 대에 CI/CD 와 stage(· prod)를 설치한다. 띄울 환경은 features.sh 로 먼저 고른다 (Ubuntu 24.04, WSL2 포함). 일반 사용자로 단계마다 실행한다.
#   ./install.sh k3s | repo | addons | apps | build | data <모델_데이터_assets.tar>
# 여러 번 실행해도 이미 있는 것은 그대로 둔다. 키와 비밀번호는 ~/.zerodefect-home 에만 저장한다 (커밋 금지).
set -euo pipefail
cd "$(dirname "$0")"

STATE="$HOME/.zerodefect-home"
GIT_IP=10.43.0.50
REG=registry.zerodefect.internal:5000
REPO=zerodefect/ksdd2-mlops
REPO_SSH="ssh://git@git.zerodefect.internal:2222/$REPO.git"
API="http://$GIT_IP:3300/api/v1"
TEKTON=https://github.com/tektoncd
export KUBECONFIG=/etc/rancher/k3s/k3s.yaml
umask 077; mkdir -p "$STATE"
ENVS="stage prod"   # stage 만 고르면 stage 가 single-node-full 을 쓴다 (features.sh)
! grep -qs '^  - ../../features/single-node-full$' ../../deploy/overlays/stage/kustomization.yaml || ENVS=stage

say() { printf '\n▶ %s\n' "$*"; }
die() { printf '✗ %s\n' "$*" >&2; exit 1; }
secret() { [ -s "$STATE/$1" ] || openssl rand -hex 16 > "$STATE/$1"; cat "$STATE/$1"; }
wait_for() { local n=0; until "$@" >/dev/null 2>&1; do n=$((n + 1)); [ $n -lt 90 ] || die "시간 초과: $*"; sleep 4; done; }

# Gitea API. 이미 있으면(409 · 422) 넘어간다
gitea() {
    local code
    code=$(curl -s -o "$STATE/reply" -w '%{http_code}' -H "@$STATE/header" -H 'Content-Type: application/json' -X POST -d @- "$API/$1")
    case "$code" in 20*|409|422) ;; *) die "Gitea $1 실패 ($code): $(head -c 200 "$STATE/reply")" ;; esac
}

step_k3s() {
    [ "$(ps -p 1 -o comm=)" = systemd ] || die "systemd 가 꺼져 있습니다. /etc/wsl.conf 에 [boot] systemd=true 를 넣고 PowerShell 에서 wsl --shutdown"
    say "이미지 저장소 주소 등록 (사내 이름 그대로, http)"
    sudo mkdir -p /etc/rancher/k3s
    printf 'mirrors:\n  "%s":\n    endpoint: ["http://10.43.0.51:5000"]\n' "$REG" | sudo tee /etc/rancher/k3s/registries.yaml >/dev/null
    say "k3s 설치"
    curl -sfL https://get.k3s.io | sudo INSTALL_K3S_CHANNEL=v1.33 sh -s - server --disable servicelb --write-kubeconfig-mode 644
    wait_for kubectl -n kube-system get deploy traefik
    kubectl -n kube-system rollout status deploy/traefik --timeout=300s
    kubectl label node --all zerodefect/storage=true --overwrite
    say "브라우저 입구: 127.0.0.1:8000 → Traefik"
    command -v socat >/dev/null || { sudo apt-get update -q; sudo apt-get install -yq socat; }
    sudo tee /etc/systemd/system/zd-web.service >/dev/null <<'UNIT'
[Unit]
Description=ZeroDefect web entry (127.0.0.1:8000 to Traefik)
After=k3s.service

[Service]
ExecStart=/bin/sh -c 'ip=$$(/usr/local/bin/k3s kubectl -n kube-system get svc traefik -o jsonpath={.spec.clusterIP}) && [ -n "$$ip" ] && exec socat TCP-LISTEN:8000,bind=127.0.0.1,fork,reuseaddr TCP:$$ip:80'
Restart=always
RestartSec=5

[Install]
WantedBy=multi-user.target
UNIT
    sudo systemctl daemon-reload; sudo systemctl enable --now zd-web
}

step_repo() {
    say "Gitea · zot"
    kubectl apply -f repo.yaml
    kubectl -n repo rollout status deploy/zot --timeout=300s
    kubectl -n repo rollout status deploy/gitea --timeout=300s
    if [ ! -s "$STATE/header" ]; then
        say "Gitea 관리자 zd 와 토큰"
        kubectl -n repo exec deploy/gitea -- gitea admin user list | grep -qw zd \
            || kubectl -n repo exec deploy/gitea -- gitea admin user create --admin --username zd \
            --password "$(secret gitea-admin)" --email zd@example.com --must-change-password=false
        kubectl -n repo exec deploy/gitea -- gitea admin user generate-access-token --username zd \
            --token-name "home-$(date +%s)" --scopes all --raw | tr -d '\r\n' > "$STATE/gitea-token"
        [ -s "$STATE/gitea-token" ] || die "토큰을 만들지 못했습니다"
        printf 'Authorization: token %s\n' "$(cat "$STATE/gitea-token")" > "$STATE/header"
    fi
    say "저장소 · 배포 키 · webhook"
    gitea orgs <<<'{"username": "zerodefect"}'
    gitea orgs/zerodefect/repos <<<'{"name": "ksdd2-mlops", "private": true, "default_branch": "main"}'
    local k ro
    for k in git-read git-write; do
        [ -s "$STATE/$k" ] || ssh-keygen -q -t ed25519 -N '' -C "$k" -f "$STATE/$k"
        ro=true; [ $k = git-write ] && ro=false
        gitea "repos/$REPO/keys" <<<"{\"title\": \"$k\", \"key\": \"$(cat "$STATE/$k.pub")\", \"read_only\": $ro}"
    done
    if ! curl -s -H "@$STATE/header" "$API/repos/$REPO/hooks" | grep -q el-ksdd2; then
        gitea "repos/$REPO/hooks" <<<"{\"type\": \"gitea\", \"active\": true, \"events\": [\"push\", \"pull_request\", \"pull_request_sync\"],
            \"config\": {\"url\": \"http://el-ksdd2.ksdd2-ci.svc:8080/\", \"content_type\": \"json\", \"secret\": \"$(secret webhook)\"}}"
    fi
    say "이 서버의 git 이 집 Gitea 를 찾도록 ~/.ssh/config 에 추가"
    mkdir -p "$HOME/.ssh"
    grep -qs 'Host git.zerodefect.internal' "$HOME/.ssh/config" || cat >> "$HOME/.ssh/config" <<CONF

Host git.zerodefect.internal
    HostName $GIT_IP
    HostKeyAlias git.zerodefect.internal
    IdentityFile $STATE/git-write
    IdentitiesOnly yes
    StrictHostKeyChecking accept-new
CONF
    cat <<MSG

다음: 커밋한 코드를 집 Gitea 의 main 으로 올립니다.
  git push $REPO_SSH HEAD:main
MSG
}

host_key() { ssh-keyscan -t ed25519 -p 2222 $GIT_IP 2>/dev/null | awk '{print "[git.zerodefect.internal]:2222 " $2 " " $3}'; }

step_addons() {
    local key; key=$(host_key); [ -n "$key" ] || die "Gitea SSH 키를 읽지 못했습니다"
    say "Argo CD · CloudNativePG"
    sed "s|__GIT_HOST_KEY__|$key|" addons.yaml | kubectl apply -f -
    say "Tekton"
    kubectl apply -f $TEKTON/pipeline/releases/download/v1.15.6/release.yaml
    wait_for kubectl -n tekton-pipelines get deploy tekton-pipelines-webhook
    kubectl -n tekton-pipelines rollout status deploy/tekton-pipelines-webhook --timeout=300s
    kubectl apply -f $TEKTON/triggers/releases/download/v0.37.5/release.yaml
    kubectl apply -f $TEKTON/triggers/releases/download/v0.37.5/interceptors.yaml
    wait_for kubectl -n argocd get deploy argocd-server
    kubectl -n argocd rollout status deploy/argocd-server --timeout=300s
    wait_for kubectl -n cnpg-system get deploy cnpg-cloudnative-pg
    kubectl -n cnpg-system rollout status deploy/cnpg-cloudnative-pg --timeout=300s
}

make_secrets() {   # 네임스페이스 하나의 비밀값. 이미 있으면 DB 비밀번호가 어긋나지 않게 그대로 둔다
    local ns=$1 db gr rb
    kubectl -n "$ns" get secret ksdd2-secret >/dev/null 2>&1 && return
    db=$(secret "$ns-db"); gr=$(secret "$ns-grafana"); rb=$(secret "$ns-rabbitmq")
    kubectl -n "$ns" apply -f - <<Y
apiVersion: v1
kind: Secret
metadata: {name: ksdd2-secret}
stringData:
  db-user: mlflow
  db-password: "$db"
  grafana-reader-password: "$gr"
  training-token: "$(secret "$ns-training")"
  admin-email: "$ADMIN_EMAIL"
  admin-password: "$ADMIN_PASSWORD"
  line-email: "$ADMIN_EMAIL"
  line-password: "$ADMIN_PASSWORD"
---
apiVersion: v1
kind: Secret
metadata: {name: zd-pg-app}
type: kubernetes.io/basic-auth
stringData: {username: mlflow, password: "$db"}
---
apiVersion: v1
kind: Secret
metadata: {name: zd-pg-grafana}
type: kubernetes.io/basic-auth
stringData: {username: grafana_reader, password: "$gr"}
---
apiVersion: v1
kind: Secret
metadata: {name: rabbitmq}
stringData: {username: zerodefect, password: "$rb", url: "amqp://zerodefect:$rb@rabbitmq:5672/%2F"}
Y
}

step_apps() {
    local ns key need=
    say "환경: $ENVS"
    for ns in $ENVS ksdd2-ci; do kubectl create ns $ns --dry-run=client -o yaml | kubectl apply -f -; done
    for ns in $ENVS; do kubectl -n $ns get secret ksdd2-secret >/dev/null 2>&1 || need=1; done
    if [ -n "$need" ]; then
        read -rp "화면 관리자 이메일: " ADMIN_EMAIL
        read -rsp "화면 관리자 비밀번호 (따옴표 · 역슬래시 제외): " ADMIN_PASSWORD; echo
        [[ -n $ADMIN_EMAIL && -n $ADMIN_PASSWORD && $ADMIN_EMAIL$ADMIN_PASSWORD != *[\"\\]* ]] || die "비어 있거나 쓸 수 없는 문자가 있습니다"
        for ns in $ENVS; do make_secrets $ns; done
    fi
    say "CI 키 · Argo CD 연결"
    key=$(host_key); [ -n "$key" ] || die "Gitea SSH 키를 읽지 못했습니다"
    printf '%s\n' "$key" > "$STATE/known_hosts"
    for ns in git-read git-write; do
        kubectl -n ksdd2-ci create secret generic $ns --from-file=ssh-privatekey="$STATE/$ns" \
            --from-file=known_hosts="$STATE/known_hosts" --dry-run=client -o yaml | kubectl apply -f -
    done
    secret webhook >/dev/null; tr -d '\n' < "$STATE/webhook" > "$STATE/webhook.raw"
    kubectl -n ksdd2-ci create secret generic gitea-webhook --from-file=token="$STATE/webhook.raw" --dry-run=client -o yaml | kubectl apply -f -
    kubectl -n ksdd2-ci create secret generic gitea-status --from-file=token="$STATE/gitea-token" --dry-run=client -o yaml | kubectl apply -f -
    kubectl -n argocd create secret generic repo-ksdd2-mlops --from-literal=type=git --from-literal=url="$REPO_SSH" \
        --from-file=sshPrivateKey="$STATE/git-read" --dry-run=client -o yaml \
        | kubectl label --local -f - argocd.argoproj.io/secret-type=repository -o yaml | kubectl apply -f -
    kubectl apply -f - <<Y
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata: {name: ksdd2-root, namespace: argocd}
spec:
  project: default
  source:
    repoURL: "$REPO_SSH"
    targetRevision: main
    path: deploy/argocd
    directory: {exclude: "$([ "$ENVS" = stage ] && echo ksdd2-prod.yaml)"}
  destination: {server: https://kubernetes.default.svc, namespace: argocd}
  syncPolicy: {automated: {prune: false, selfHeal: true}}
Y
}

step_build() {   # 처음 한 번만. 그 뒤로는 main 에 머지하면 자동으로 돈다
    wait_for kubectl -n ksdd2-ci get pipeline ksdd2-build
    kubectl -n ksdd2-ci create -f - <<'Y'
apiVersion: tekton.dev/v1
kind: PipelineRun
metadata: {generateName: ksdd2-build-}
spec:
  pipelineRef: {name: ksdd2-build}
  params: [{name: revision, value: main}]
  workspaces:
    - name: source
      volumeClaimTemplate:
        spec: {accessModes: [ReadWriteOnce], resources: {requests: {storage: 1Gi}}}
    - {name: git-read, secret: {secretName: git-read}}
    - {name: git-write, secret: {secretName: git-write}}
Y
    echo "진행 확인: kubectl -n ksdd2-ci get pipelinerun,pods"
}

step_data() {   # 데이터셋 · 모델 · 가중치를 띄운 환경의 볼륨에 푼다 (infra/local/up.sh 와 같은 내용)
    local tar=${1:-} image ref ns
    [ -f "$tar" ] || die "사용법: ./install.sh data <모델_데이터_assets.tar>"
    image=$(kubectl -n stage get deploy api -o jsonpath='{.spec.template.spec.containers[0].image}')
    sudo mkdir -p /opt/zerodefect
    sudo tar -xf "$tar" -C /opt/zerodefect --no-same-owner --exclude='.assets/.git'
    sudo chmod -R a+rX /opt/zerodefect/.assets
    (cd /opt/zerodefect/.assets && sha256sum -c SHA256SUMS) || die "파일이 깨졌습니다"
    for ns in $ENVS; do
        kubectl -n $ns delete job load-assets --ignore-not-found
        kubectl -n $ns create configmap load-assets --from-file=../../deploy/base/line-simulator/split_dataset.py \
            --dry-run=client -o yaml | kubectl -n $ns apply -f -
        kubectl -n $ns apply -f - <<Y
apiVersion: batch/v1
kind: Job
metadata: {name: load-assets}
spec:
  backoffLimit: 2
  ttlSecondsAfterFinished: 3600
  template:
    spec:
      restartPolicy: Never
      containers:
        - name: load
          image: $image
          command:
            - sh
            - -euc
            - |
              rm -rf /a/dataset /a/line-datasets /a/models /a/cache /a/.ref
              mkdir -p /a/dataset /a/models /a/cache
              tar -xzf /src/dataset/ksdd2-dataset.tar.gz -C /a/dataset
              python /split/split_dataset.py /a/dataset /a/line-datasets \$(seq -f line-%g 0 9)   # 라인마다 보낼 사진
              cp /a/dataset/coco.json /a/line-datasets/
              tar -xzf /src/weights/pretrained-weights.tar.gz -C /a/cache
              cp /src/models/*/*.tar.gz /a/models/
              cp /app/local/assets.json /a/assets.json
              python -c 'import json; print(json.load(open("/a/assets.json"))["ref"], end="")' > /a/.ref
          volumeMounts:
            - {name: a, mountPath: /a}
            - {name: src, mountPath: /src, readOnly: true}
            - {name: split, mountPath: /split}
      volumes:
        - {name: a, persistentVolumeClaim: {claimName: ksdd2-assets-shared}}
        - {name: src, hostPath: {path: /opt/zerodefect/.assets, type: Directory}}
        - {name: split, configMap: {name: load-assets}}
Y
        kubectl -n $ns wait --for=condition=complete job/load-assets --timeout=900s
        say "$ns: 모델 등록 (서버가 다시 뜰 때 등록한다. 두 서버가 동시에 등록하지 않게 하나씩)"
        kubectl -n $ns rollout restart deploy/model-server
        kubectl -n $ns rollout status deploy/model-server --timeout=600s
        kubectl -n $ns rollout restart deploy/api
        kubectl -n $ns rollout status deploy/api --timeout=600s
    done
}

case "${1:-}" in
    k3s|repo|addons|apps|build) "step_$1" ;;
    data) step_data "${2:-}" ;;
    *) sed -n '2,4p' "$0" | sed 's/^# \{0,1\}//'; exit 2 ;;
esac
