#!/usr/bin/env bash
# 띄울 환경과 기능을 고른다. '사용 안 함'은 모의 서버(demo)가 예시로 대신해 화면이 비지 않는다.
#   ./features.sh                             하나씩 물어본다
#   ./features.sh env=stage llm=n logs=y      묻지 않고 바꾼다 (env: stage = stage 만, both = stage + prod)
set -euo pipefail
OVERLAYS="$(dirname "$(readlink -f "$0")")/../../deploy/overlays"
STAGE="$OVERLAYS/stage/kustomization.yaml" PROD="$OVERLAYS/prod/kustomization.yaml"
[ -f "$STAGE" ] && [ -f "$PROD" ] || { echo "배포 파일을 찾지 못했습니다: $OVERLAYS" >&2; exit 1; }
for arg in "$@"; do [[ "$arg" =~ ^(env=(stage|both)|(llm|logs)=(y|n))$ ]] || { sed -n '2,4p' "$0"; exit 2; }; done

choose() {   # 이름 설명 허용값 지금값 → 고른 값
    local arg want=
    for arg in "${ARGS[@]}"; do [ "${arg%%=*}" != "$1" ] || want=${arg#*=}; done
    [ -n "$want" ] || [ ${#ARGS[@]} -gt 0 ] || read -rp "$2 ($3, 지금 $4) " want
    want=${want:-$4}
    [[ "/$3/" == *"/$want/"* ]] || { echo "$3 가운데 하나로 답해 주세요" >&2; exit 2; }
    echo "$want"
}
is_on() { grep -q "^  - ../../features/$2$" "$1" && echo y || echo n; }
set_line() { sed -i -E "s|^  (# )?- \.\./\.\./features/$2\$|  $([ "$3" = y ] || echo '# ')- ../../features/$2|" "$1"; }

ARGS=("$@")
env=$(choose env "띄울 환경: stage 만(stage) 또는 stage + prod(both)" stage/both "$([ "$(is_on "$STAGE" single-node-full)" = y ] && echo stage || echo both)")
[ "$env" = stage ] && FILE=$STAGE last=single-node-full || FILE=$PROD last=single-node
llm=$(choose llm "LLM 분석 (NVIDIA GPU 8GB, 모델 4.7GB 다운로드) 사용" y/n "$(is_on "$FILE" llm-host)")
logs=$(choose logs "로그 수집 (메모리 0.4GB) 사용" y/n "$(is_on "$FILE" logging)")

sed -i -E "s|^  - \.\./\.\./features/single-node(-full)?\$|  - ../../features/$last|" "$STAGE"
if [ "$env" = both ]; then set_line "$STAGE" llm-host n; set_line "$STAGE" logging n; fi   # 고른 기능은 prod 에서만
set_line "$FILE" llm-host "$llm"; set_line "$FILE" logging "$logs"
echo "환경: $([ "$env" = stage ] && echo 'stage 만' || echo 'stage + prod') · LLM: $llm · 로그 수집: $logs (n 은 예시로 표시)"
echo "설치 전이면 커밋한 뒤 ./install.sh 로, 설치한 뒤면 main 에 올리고 ./install.sh apps 를 다시 실행하면 적용됩니다."
