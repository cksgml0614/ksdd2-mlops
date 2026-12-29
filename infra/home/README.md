# 집 서버 한 대로 CI/CD 와 stage(· prod) 돌리기

팀에서 쓰던 배포 흐름은 그대로 두고, 서버와 복제본 수만 줄인 구성입니다. 서버 한 대가 꺼지면 전부 멈춥니다.

```
PR → Tekton 테스트 → main 머지 → 이미지 빌드 → stage 태그 자동 커밋 → Argo CD 가 stage 배포
   → prod 태그를 올리는 PR → Argo CD 가 prod 배포
```

| 환경 | 위치 | 주소 |
|---|---|---|
| dev | `infra/local/up.sh` (Podman) | http://localhost:8080 |
| stage | k3s `stage` | http://stage.localhost:8000 |
| prod (고르면) | k3s `prod` | http://prod.localhost:8000 |
| Gitea | k3s `repo` | http://git.localhost:8000 |
| Argo CD | k3s `argocd` | http://argocd.localhost:8000 |

주소는 서버(또는 그 Windows) 안의 브라우저에서만 열립니다.

## 팀 구성과 다른 점

| 팀 | 집 |
|---|---|
| kubeadm 8대, HAProxy, Cilium | k3s 1대 |
| SeaweedFS | 서버 디스크 (k3s local-path) |
| Gitea · zot 별도 서버 | k3s 안. Gitea DB 는 SQLite |
| Sealed Secrets, cert-manager(HTTPS) | 없음. 비밀값은 `install.sh` 가 만들어 `~/.zerodefect-home` 에 저장 |
| 로그 수집 | 고르면 켬. 안 고르면 예시로 표시 |
| 장애 주입 | 예시로만 표시 (한 대에서는 실제로 넣을 수 없음) |
| 네트워크 정책 | 없음 |
| stage · prod 모두 모니터링 · 재학습 | 한 곳에만. `stage 만`이면 stage, 둘 다 띄우면 prod |
| 학습은 GPU 이미지 | CPU. 필요할 때만 켬 |
| LLM 14B, 클러스터 안 | 고르면 7B, 클러스터 밖(Podman). 안 고르면 예시로 표시 |

## 사양

| | stage 만 | stage + prod |
|---|---|---|
| CPU | 4스레드 이상 | 6스레드 이상 |
| WSL 에 줄 메모리 | 8GB 이상 | 12GB 이상 |
| 디스크 여유 | 60GB | 100GB |
| 파드 메모리 예약 | 3.5GB | 6.2GB |

예약은 배포 파일에서 계산했고, WSL 메모리와 디스크는 추정입니다. 이미지가 x86-64 용이라 M 시리즈 Mac 에서는 돌지 않습니다.

## 준비

- Ubuntu 24.04 (WSL2 가능), 디스크 100GB 이상
- `sudo apt install -y git openssl curl podman`
- WSL 은 Windows 의 `%UserProfile%\.wslconfig` 를 고치고 PowerShell 에서 `wsl --shutdown`

```ini
[wsl2]
memory=12GB
vmIdleTimeout=-1
```

WSL 은 창을 모두 닫으면 멈출 수 있으니 Ubuntu 창 하나는 열어 둡니다.

## 설치

내려받은 뒤 띄울 환경과 기능을 고르고 커밋합니다 (아래 '환경과 기능 고르기'). 처음 값(stage 만, LLM · 로그 끔)을 그대로 쓰면 커밋할 것이 없으니 넘어갑니다.

```bash
git clone -b phase2-local https://github.com/cksgml0614/ksdd2-mlops.git
cd ksdd2-mlops/infra/home
./features.sh
git commit -am "집 서버에서 쓸 기능 선택"
```

`모델_데이터_assets.tar`(약 500MB)는 저장소에 없으므로 따로 받아 둡니다. 7번에서 씁니다.

이 폴더에서 차례로 실행합니다. 실패하면 고친 뒤 같은 단계를 다시 실행하면 됩니다.

```bash
./install.sh k3s      # 1. 쿠버네티스 한 대와 브라우저 입구(8000)
./install.sh repo     # 2. Gitea · 이미지 저장소, 배포 키, webhook
git push ssh://git@git.zerodefect.internal:2222/zerodefect/ksdd2-mlops.git HEAD:main   # 3. 코드 올리기
./install.sh addons   # 4. Argo CD, CloudNativePG, Tekton
./install.sh apps     # 5. 비밀값을 만들고 Argo CD 를 저장소에 연결 (관리자 계정을 물어봄)
./install.sh build    # 6. 첫 이미지 빌드. 끝나면 stage 태그가 자동으로 올라감
./install.sh data <모델_데이터_assets.tar>   # 7. 빌드가 끝난 뒤 데이터 · 모델 넣기
```

6번이 끝나기 전에는 파드가 `ImagePullBackOff` 로 보이는 것이 정상입니다. 아직 이미지가 없기 때문입니다.

확인:

```bash
kubectl -n ksdd2-ci get pipelinerun     # Succeeded = True
kubectl -n argocd get applications      # Synced / Healthy
kubectl -n stage get pods
```

처음 한 번 할 일:

- **prod 올리기** (prod 를 띄울 때만)**:** `deploy/overlays/stage/kustomization.yaml` 의 `newTag` 를 `deploy/overlays/prod/kustomization.yaml` 에 옮기는 PR 을 만들어 머지합니다.
- **라인 켜기:** 화면에서 `line-0` 을 등록하고 `kubectl -n stage scale sts/line --replicas=1` (prod 면 `-n prod`)
- **경보 끄기:** 2대 이상일 때만 정상으로 보는 경보 3개를 알림 관리에서 끕니다. `RabbitMQQuorumAtRisk`, `AlertmanagerClusterDegraded`, `DBReplicaMissing`

비밀번호: Gitea 는 `zd` / `~/.zerodefect-home/gitea-admin`, Argo CD 는 `admin` / 아래 명령.

```bash
kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d; echo
```

## dev 준비

팀 Gitea 가 꺼지면 `up.sh` 가 데이터를 내려받지 못하므로, 먼저 저장소 폴더에 풀어 둡니다.

```bash
tar -xf <모델_데이터_assets.tar> -C ../..
../local/up.sh --build
```

## 환경과 기능 고르기

PC 사양에 맞는 것만 켭니다. `사용 안 함`으로 두면 모의 서버(`demo`, 메모리 48MB)가 대신 답해 화면이 비지 않습니다.

```bash
./features.sh                             # 하나씩 물어봄
./features.sh env=stage llm=n logs=y      # 한 번에 지정. env 는 stage(stage 만) 또는 both(stage + prod)
```

| 기능 | 필요한 것 | 켜는 법 | 사용 안 함일 때 |
|---|---|---|---|
| LLM 분석 | NVIDIA GPU 8GB | `./features.sh llm=y` 후 `./llm.sh on` | 실제 상태 값으로 만든 짧은 문장 |
| 로그 조회 | 메모리 0.4GB | `./features.sh logs=y` | 예시 로그 (정상 줄만) |
| 재학습 | 메모리 1GB 이상 | `./retrain.sh on` | 2분쯤 진행되는 모습만. 모델은 생기지 않음 |
| 장애 주입 | 서버 여러 대 | 한 대에서는 못 켬 | 기록만 진행. 확인 글자는 `demo` |

- `features.sh` 는 `deploy/overlays/{stage,prod}/kustomization.yaml` 만 고칩니다. 설치한 뒤에 바꿀 때는 아래 순서로 합니다. 빌드가 이미지 태그를 집 Gitea 에 커밋해 두므로 먼저 받아야 올라갑니다.

  ```bash
  git pull --ff-only ssh://git@git.zerodefect.internal:2222/zerodefect/ksdd2-mlops.git main
  ./features.sh
  git commit -am "집 서버에서 쓸 기능 변경"
  git push ssh://git@git.zerodefect.internal:2222/zerodefect/ksdd2-mlops.git HEAD:main
  ./install.sh apps
  ```
- 둘 다 띄우다가 `stage 만`으로 바꾸면 prod 는 저절로 지워지지 않습니다. `kubectl -n argocd delete application ksdd2-prod` 다음에 `kubectl delete ns prod` 를 실행합니다. **prod 의 DB 와 사진도 함께 지워집니다.**
- 예시에는 `[예시]` 가 붙습니다. `deploy/features/demo/demo.yaml` 의 `DEMO_MARK` 를 `""` 로 바꾸면 붙지 않습니다.
- 검사 · 이력 · 모니터링 지표는 언제나 실제 값입니다. 가짜 정상 값이 실제 장애를 가리지 않게 하기 위해서입니다.

LLM 을 처음 켜기 전에 GPU 를 Podman 에 연결합니다. WSL 은 Windows 에만 NVIDIA 드라이버를 설치합니다.

1. [NVIDIA Container Toolkit 설치 문서](https://docs.nvidia.com/datacenter/cloud-native/container-toolkit/latest/install-guide.html)의 apt 방법으로 `nvidia-container-toolkit` 설치
2. `sudo nvidia-ctk cdi generate --output=/etc/cdi/nvidia.yaml`
3. `podman run --rm --device nvidia.com/gpu=all docker.io/library/ubuntu:24.04 nvidia-smi` 로 GPU 가 보이는지 확인

## 주의

- 밖으로 열지 않습니다. HTTPS 와 네트워크 정책을 뺀 구성입니다.
- 백업이 없습니다. 지우면 안 되는 데이터가 생기면 `/var/lib/rancher/k3s/storage` 를 따로 복사합니다.
- 이미지가 계속 쌓입니다. `df -h` 로 가끔 확인합니다.
- 모두 지우기: `sudo systemctl disable --now zd-web; /usr/local/bin/k3s-uninstall.sh` (Gitea 의 코드와 DB 도 지워짐)
