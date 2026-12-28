# 불량제로 (ZeroDefect) — 공장 안에서 도는 표면 결함 검사 MLOps 플랫폼

생산라인 카메라 사진에서 불량을 찾고, 모델을 다시 학습해 바꾸고, 장애 상황을 AI가 쉬운 말로 설명하는 서비스입니다.
**인터넷이 없는 고객 공장에 설치한다**고 가정하고 쿠버네티스 위에 직접 구축했습니다. 개발과 시연은 NHN Cloud의 VM을 공장 서버 대신 빌려서 했습니다.

> **이 저장소는 팀 저장소 [1230seongjun/ksdd2-mlops](https://github.com/1230seongjun/ksdd2-mlops)를 포크한 것입니다.** 5명이 함께 만든 결과물이고, 제([@cksgml0614](https://github.com/cksgml0614))가 맡은 부분은 [내가 한 일](#내가-한-일)에 따로 적었습니다.
>
> NHN Cloud AI 팩토리 MLOps 과정 팀 프로젝트의 2차 결과물입니다(2026.11.26 ~ 12.26). 1차 내용은 [docs/phase1-README.md](docs/phase1-README.md)에 있습니다. 이 문서는 2026-12-28 기준입니다.

## 한눈에 보기

| 항목 | 내용 |
|---|---|
| 검사 | 라인 5개가 사진을 계속 전송 → 큐 → 모델 서버가 불량 판정 → 결함 위치와 색 분류 |
| 클러스터 | Kubernetes 1.33 (kubeadm + Ansible), control 3 · worker 4 · GPU 1(Tesla T4), CRI-O, Cilium |
| 배포 | Tekton(테스트 · 빌드) → stage 자동 배포 → 사람이 승인한 PR로 prod 배포 (Argo CD) |
| 모델 교체 | 재학습 → 품질 검사 → 검증 사진 비교 → 카나리 시험 → 사람이 승인. 서버 재시작 없이 교체 |
| 분석 AI | 사내 GPU에서 Qwen2.5-14B 실행(llama.cpp). 외부 AI로 데이터를 보내지 않음 |
| 확인한 부하 | 라인 5개, 1분에 150장. 8배로 몰린 시험에서도 실패 0건 |

## 내가 한 일

플랫폼 초기 설계와 클러스터 이전, 분석 AI, 모델 교체와 품질 기준, 배포 환경을 맡았습니다. 커밋 기록에서 `cksgml0614`와 `gitea3`가 제 계정입니다. `gitea3`는 팀에서 쓰던 사내 Gitea 계정이라 GitHub 프로필과 연결되지 않습니다.

**1. 플랫폼의 바탕 (11.26 ~ 12.15, 개인 단계에서 시작)**

- 한 파드에 모여 있던 서비스를 역할별 파드로 나누고, Ansible로 쿠버네티스 클러스터를 구축했습니다. 같은 코드로 NHN Cloud의 새 VM 6대에 다시 설치했고, 이 구성이 팀 플랫폼의 출발점이 됐습니다.
- Tekton 빌드 파이프라인과 Task 6개 중 4개(`git-clone`, `base-image`, `build-image`, `deploy-stage`)를 작성하고([`b47c2da`](https://github.com/cksgml0614/ksdd2-mlops/commit/b47c2da)) Argo CD와 연결했습니다. 배포 환경을 stage와 prod로 나누고([`ce8f1f3`](https://github.com/cksgml0614/ksdd2-mlops/commit/ce8f1f3)), main에 합치면 stage에 자동으로 반영되게 했습니다([`4786bf7`](https://github.com/cksgml0614/ksdd2-mlops/commit/4786bf7)).
- DB를 CloudNativePG로([`185b563`](https://github.com/cksgml0614/ksdd2-mlops/commit/185b563)), 공유 파일을 SeaweedFS로 옮기고 주 DB 삭제와 저장 노드 전원 차단을 시험했습니다.

**2. 분석 AI (12.18 ~ 12.24)**

- GPU 1장을 재학습과 나눠 쓰도록 14B 모델을 배포하고([`6dc2770`](https://github.com/cksgml0614/ksdd2-mlops/commit/6dc2770)), 질문을 받는 서버를 검사 API와 분리했습니다([`09b75e2`](https://github.com/cksgml0614/ksdd2-mlops/commit/09b75e2)).
- 질문에 맞는 노드, 파드, 라인을 실제 목록에서 찾아 근거 번호와 함께 답하게 했습니다([`cf3f9e4`](https://github.com/cksgml0614/ksdd2-mlops/commit/cf3f9e4)).
- 원인과 영향을 규칙으로 묶는 에러 진단과 런북을 만들고([`2ef5f5f`](https://github.com/cksgml0614/ksdd2-mlops/commit/2ef5f5f)), 답변의 근거 위치를 표시하는 구성도 화면을 만들었습니다([`40dc409`](https://github.com/cksgml0614/ksdd2-mlops/commit/40dc409)).

**3. 모델 교체와 품질 기준**

- MLflow 별칭으로 서버를 다시 켜지 않고 모델을 바꾸게 하고([`8bddad9`](https://github.com/cksgml0614/ksdd2-mlops/commit/8bddad9)), 기준에 못 미친 모델은 등록되지 않게 했습니다([`f57e2e3`](https://github.com/cksgml0614/ksdd2-mlops/commit/f57e2e3)).
- 새 모델을 정답이 있는 검증 사진으로 비교하도록 바꿨습니다([`3cb69ab`](https://github.com/cksgml0614/ksdd2-mlops/commit/3cb69ab)).

**4. 그 밖의 작업**

- 라인 요약 조회를 10.8초에서 0.8~0.9초로 줄였습니다([`d85f830`](https://github.com/cksgml0614/ksdd2-mlops/commit/d85f830)).
- 장애 주입에 특정 라인 불량 증가와 워커 kubelet 중지를 추가했습니다([`ae5b689`](https://github.com/cksgml0614/ksdd2-mlops/commit/ae5b689)).

RabbitMQ 비동기 검사, 통합 관제 화면, 로그 수집 등 여기에 적지 않은 부분은 팀원들이 만들었습니다.

## 전체 구성

```mermaid
flowchart LR
  user[작업자 · 관리자] --> lb[NHN LB · HAProxy] --> traefik[Traefik] --> web[web ×2]
  web --> api
  line[라인 시뮬레이터 ×5] --> api["api ×2~3 (HPA)"]

  subgraph 검사
    api -- 접수 기록 --> pg[("PostgreSQL ×2<br/>CloudNativePG")]
    api -- 사진 --> sw[("SeaweedFS<br/>공유 저장소")]
    pg --> pub[publisher ×2] --> mq[RabbitMQ ×3] --> con[consumer ×5]
    con --> ms["model-server ×2~4 (HPA)"]
    con --> cn[canary ×1]
    con -- 결과 --> pg
  end

  subgraph 모델
    tr["trainer (GPU)"] --> ml[MLflow ×2]
    ml -- 별칭 확인 --> ms
  end

  subgraph 분석 AI
    lapi[llm-api ×2] --> llm["llama.cpp (GPU)"]
  end
  web --> lapi
  lapi -. 조회 .-> obs[Prometheus · Loki · DB · 쿠버네티스 API]
```

## 사진 한 장이 검사되는 과정

1. 라인이 API로 사진을 보내면, API는 사진을 공유 저장소에, 할 일을 DB에 적고 바로 응답합니다.
2. publisher가 DB의 할 일을 읽어 작업 번호를 RabbitMQ에 넣습니다. 큐에 사진은 넣지 않습니다.
3. consumer가 번호를 꺼내 모델 서버에 판정을 맡깁니다.
4. 이상 탐지 모델(PatchCore)이 불량을 찾고, 불량이면 분류 모델(U-Net)이 위치와 색을 구분합니다.
5. 결과를 DB에 저장합니다. 불량인데 위치나 색을 정하지 못한 사진은 작업자가 재검토합니다.

**중간에 죽어도 잃지 않게 했습니다.** 할 일을 DB에 먼저 적어 두기 때문에(outbox) 큐가 통째로 사라져도 다시 보냅니다. consumer가 죽으면 기한이 지난 작업을 다른 consumer가 이어받고, 늦게 온 결과는 버려 한 번만 저장합니다.

## 주요 기능

### 모델 재학습과 교체

```mermaid
flowchart LR
  A[재학습<br/>일정 · 버튼] --> B[품질 검사] --> C[검증 사진으로<br/>운영 모델과 비교] --> D[카나리<br/>10분 시험] --> E[사람이 승인] --> F[별칭 교체]
```

- 학습 데이터에는 **작업자가 확정한 사진만** 더합니다. 모델이 혼자 판정한 사진을 넣으면 자기 실수를 다시 배우기 때문입니다.
- 정답이 있는 검증 사진에서 놓친 불량이 늘거나 오탐이 2%p 넘게 늘면 시험을 시작하지 않습니다.
- MLflow의 별칭(`champion`)만 옮기고 모델 서버가 30초마다 확인합니다. 라인을 멈추지 않고 바꾸거나 되돌립니다.
- 시연을 위해 막힌 후보도 강제로 시험하는 버튼을 켜 두었습니다(`RETRAIN_FORCE`).

### 분석 AI

"지금 뭐가 문제야?"라고 물으면 현재 상태를 근거 번호와 함께 설명하고, 구성도에서 해당 위치에 상자를 그립니다.

- **판단은 코드가, 설명은 LLM이 합니다.** 조회할 데이터를 고르고 정상 · 위험을 판정하는 것은 서버 코드이고, LLM은 그 결과를 풀어 씁니다. LLM에는 서버를 조작할 권한이 없습니다.
- 조치 방법은 관리자가 적어 둔 런북에서 가져옵니다. 맞는 항목이 없으면 없다고 답하도록 지시했습니다.
- LLM의 설명은 틀릴 수 있어서, 근거 번호로 실제 값을 확인할 수 있게 했습니다.

### 관제와 장애 주입

- Prometheus 지표와 경보 규칙 30개, Loki 로그(72시간 보관)를 한 화면에서 봅니다.
- 화면에서 실제 장애를 일으켜 복구를 확인합니다: 파드 삭제(모델 서버 · consumer · RabbitMQ · 주 DB · Prometheus), 처리량 급증, 특정 라인 불량 증가, 워커 1대의 kubelet 중지.

## 배포 (CI/CD)

```mermaid
flowchart LR
  pr[PR] --> t1[Tekton 테스트] --> gitea[결과를 PR에 표시]
  main[main 머지] --> t2[테스트] --> build[이미지 빌드<br/>zot에 저장] --> tag[stage 이미지 태그 커밋] --> stage[Argo CD가<br/>stage에 배포]
  stage --> promote[prod 태그를 올리는 PR<br/>사람이 승인] --> prod[Argo CD가<br/>prod에 배포]
```

- Tekton의 공개 Task를 가져다 쓰지 않고 6개를 팀에서 작성했습니다: `git-clone`, `test`, `base-image`, `build-image`, `deploy-stage`, `gitea-status`.
- 테스트는 pytest와 stage · prod 배포 설정 검사입니다. 하나라도 실패하면 빌드하지 않습니다.
- 이미지 태그는 커밋 해시라서 어떤 코드가 돌고 있는지 알 수 있습니다. PR을 되돌리면 이전 버전으로 돌아갑니다.
- `deploy/`만 바뀐 커밋은 빌드하지 않아, 태그 커밋이 다시 빌드를 부르지 않습니다.

## 기술을 고른 이유

| 선택 | 비교한 것 | 이유 |
|---|---|---|
| kubeadm + Ansible | NKS, k3s | NKS는 NHN Cloud 안에서만 쓸 수 있음. 네트워크 · 런타임 · 저장소를 직접 골라 k3s의 기본 부품이 필요 없음 |
| Cilium | Calico | Calico를 쓰다가 12-15에 바꿈. 통신 기록과 차단 정책을 한 도구로 처리 |
| HAProxy | MetalLB | MetalLB를 시험했지만 필요한 클라우드 네트워크 설정을 바꿀 수 없었음 |
| SeaweedFS | NFS, Rook-Ceph, MinIO | NFS는 서버 1대에 의존하고, Rook-Ceph는 메모리를 많이 쓰며, MinIO는 공개 저장소의 관리가 끝남 |
| PostgreSQL + CloudNativePG | Patroni | 이전 단계에서 쓰던 PostgreSQL을 유지. 복제와 자동 전환을 설정 파일 하나로 처리 |
| RabbitMQ | Kafka, Redis | 처리 확인 전까지 작업을 지우지 않음. 지난 기록을 다시 읽을 일이 없음 |
| Tekton + Argo CD | Jenkins | Jenkins용 VM이 클러스터 관리자 권한을 들고 있어야 했음. 지금은 빌드할 때만 파드를 띄움 |
| 직접 만든 카나리 | Argo Rollouts | Rollouts는 파드 설정이 바뀔 때 시작해, 모델 별칭만 바꾸는 방식과 맞지 않음 |
| 직접 만든 재학습 실행기 | Airflow | 써 보고 바꿈. 학습부터 승인까지 한 화면에서 보려고 |
| llama.cpp | vLLM | GPU 1장을 재학습과 나눠 써야 함. vLLM은 기본 설정에서 GPU 메모리를 거의 다 잡음 |

## 시험한 것

| 시험 | 결과 | 환경 |
|---|---|---|
| 라인 5개 | 모델 서버 2 → 4대로 자동 증가, 대기 116장 → 8장 | stage, 12-18 |
| 전송 속도 8배(2분) | 최대 1분에 1,148장 접수, 모두 처리, 실패 0건. 가장 오래 기다린 사진은 4분 39초 | stage, 12-23 |
| 워커 1대 kubelet 중지 | 화면의 복구 버튼으로 복구. 그대로 두어도 약 4분 뒤 자동 복구 | stage, 12-23 |
| 제어 노드 1대 정지 | 웹 접속 유지. 쿠버네티스 API 요청은 약 25초 동안 일부 실패 | 12-21 |
| 주 DB 삭제 | 복제본이 이어받아 기록 계속. 전환 2~3분 | 이전 클러스터, 12-13 |
| DB 전환 시간 개선 | 쓰기 중단 3~4초 | 시험 클러스터 (stage에서는 다시 재지 않음) |
| 저장 노드 전원 차단 | 새 파일은 계속 저장 | 이전 클러스터, 12-13 |

**모델 성능 (1차 최종 모델, 테스트 데이터):** 불량 140장 중 136장을 찾았고(재현율 0.971), 정상 448장 중 38장을 불량으로 잘못 봤습니다(정밀도 0.782). 색 분류 정확도는 0.899입니다. 목표 재현율 0.98에는 조금 못 미쳤습니다.

## 한계와 다음 단계

| 한계 | 다음 단계 |
|---|---|
| SeaweedFS 파일 복제가 꺼져 있어, 멈춘 저장 서버의 기존 파일은 그 서버가 돌아와야 읽힘 | 복제 2벌 설정 |
| DB 백업이 없음. 복제본은 실수로 지운 데이터를 되살리지 못함 | 백업과 시점 복구 |
| HAProxy, 저장소 서버(Gitea · zot), LLM, 학습 서버, Loki, Alloy가 1대씩 | HAProxy부터 2대로 |
| 정상으로 잘못 판정한 불량을 자동으로 찾지 못함 | 기준 바로 아래 점수의 사진을 재검토로 보내기 |
| 재학습 모델 비교가 공정하지 않았음. 운영 모델이 검증 사진 일부를 이미 학습함 | 어느 모델도 보지 않은 사진으로 다시 비교 |
| 인터넷이 없는 환경에서의 설치는 해 보지 않음 | 설치 파일을 미리 가져가는 과정 만들기 |
| 이미지 취약점 검사가 없고, 빌드 파드가 높은 권한으로 돔 | 취약점 검사 추가, 권한 축소 |
| stage와 prod가 한 클러스터, GPU도 1장 | 서버가 늘면 클러스터 분리 |

## 저장소 구성

| 경로 | 내용 |
|---|---|
| [`serving/`](serving/) | API · 비동기 검사 · 분석 AI(`api/`), 웹 화면(`web/`), 테스트(`tests/`) |
| [`model/`](model/) | 이상 탐지(`anomaly/`), 결함 분류(`classifier/`), 학습 서버와 품질 검사 |
| [`deploy/`](deploy/) | Kustomize 설정. `base/` 공통, `features/` 기능별 묶음, `overlays/` stage · prod, `argocd/` |
| [`ci/`](ci/) | Tekton 파이프라인, 사내 패키지 저장소용 스크립트 |
| [`containers/`](containers/) | 이미지 정의 |
| [`infra/`](infra/) | 로컬 실행, DB 스키마, 모니터링 설정 |
| [`ops/`](ops/) | 시연용 워커 장애 주입과 복구 |
| [`docs/`](docs/) | 로컬 실행 설계, 1차 문서 |

클러스터를 만드는 Ansible 코드는 별도 저장소(`platform`)에 있고, 여기에는 들어 있지 않습니다.

## 로컬에서 실행

```bash
infra/local/up.sh --build   # 빌드하고 실행 → http://127.0.0.1:8080
infra/local/down.sh         # 종료 (데이터 유지)
```

Podman 4.9 이상, git-lfs, 메모리 4GB, 디스크 15GB가 필요합니다. 데이터셋과 모델은 외부 저장소에서 받으므로 그 주소가 열려 있어야 합니다. 자세한 방법은 [infra/local/README.md](infra/local/README.md)와 [ci/README.md](ci/README.md)에 있습니다. LLM과 GPU 학습은 로컬 구성에 포함되지 않습니다.

## 데이터

[KolektorSDD2](https://www.vicos.si/resources/kolektorsdd2/) (CC BY-NC-SA 4.0). 비상업 목적으로만 사용했으며, 실제 고객 공장의 사진은 아닙니다.
