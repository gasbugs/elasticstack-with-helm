# elasticstack-with-helm

Kubernetes 클러스터에 Elastic Stack (Elasticsearch + Kibana + Fluent Bit) 을 Helm 으로 자동 배포하는 스크립트 모음입니다.

- Elasticsearch 2 replica + Kibana 1 replica 를 `logging` 네임스페이스에 배포
- Kibana 는 항상 **NodePort 32561** 로 노출
- Elasticsearch / Kibana 가 이미 helm release 로 설치되어 있으면 **install 단계 skip**
- Elasticsearch StatefulSet 의 모든 pod 가 `1/1 Ready` 가 될 때까지 **최대 5분 대기** (이후 Kibana 진행)
- Fluent Bit DaemonSet 으로 컨테이너 / 노드 syslog / Kubernetes events 수집

> Elasticsearch 가 완전히 Ready 되지 않은 상태에서 Kibana 를 배포하면 부트스트랩 토큰 발급 단계에서 장애가 발생하기 때문에, deploy.sh 는 `kubectl rollout status` + `kubectl wait --for=condition=ready` 두 단계로 Ready 를 확인합니다.

---

## 사전 요구사항

- Kubernetes 클러스터 (테스트 환경: GKE `v1.35`, 노드 2개)
- 로컬에 설치된 도구
  - `kubectl`
  - `helm` v3 이상
  - (선택) `gcloud` — GKE 클러스터 접근용

GKE 클러스터에 접근하는 예시:

```bash
gcloud container clusters get-credentials <CLUSTER_NAME> \
  --zone <ZONE> \
  --project <PROJECT_ID>
```

---

## 디렉터리 구조

```
elasticstack-with-helm/
├── README.md
├── elasticsearch-values.yaml   # ES Helm chart override (replicas/resources)
├── kibana-values.yaml          # Kibana Helm chart override (resources)
├── deploy.sh                   # Elasticsearch + Kibana 자동 배포 스크립트
├── fluentbit.sh                # Fluent Bit (logs + events) 배포 스크립트
└── cleanup.sh                  # 전체 리소스 정리 스크립트
```

---

## 설치 가이드

### 1. 리포지토리 클론

```bash
git clone https://github.com/<USER>/elasticstack-with-helm.git
cd elasticstack-with-helm
chmod +x deploy.sh fluentbit.sh cleanup.sh
```

### 2. Elastic Stack 배포

```bash
bash deploy.sh
```

스크립트가 수행하는 작업:

1. `elastic` helm repo 추가 및 업데이트
2. `logging` 네임스페이스 생성 (이미 있으면 skip)
3. `elasticsearch-values.yaml` 로 Elasticsearch 설치 (이미 설치된 경우 skip)
4. StatefulSet rollout + 모든 pod `1/1 Ready` 대기 (timeout 5분)
5. `kibana-values.yaml` 로 Kibana 설치 (이미 설치된 경우 skip)
6. Kibana Deployment rollout + pod `1/1 Ready` 대기 (timeout 5분)
7. `kibana-kibana` Service 를 NodePort `32561` 로 패치

성공 시 출력 예:

```
==========================================
Elastic Stack deployment completed.
==========================================

Pods:
NAME                             READY   STATUS    RESTARTS   AGE
elasticsearch-master-0           1/1     Running   0          4m23s
elasticsearch-master-1           1/1     Running   0          4m23s
kibana-kibana-69b5d8c574-crpfk   1/1     Running   0          65s

Services:
NAME                            TYPE        ...   PORT(S)             AGE
elasticsearch-master            ClusterIP   ...   9200/TCP,9300/TCP   4m23s
elasticsearch-master-headless   ClusterIP   ...   9200/TCP,9300/TCP   4m23s
kibana-kibana                   NodePort    ...   5601:32561/TCP      66s

Elastic credentials:
  User: elastic
  Pass: <자동 생성된 패스워드>

Kibana NodePort: 32561  (http://<node-ip>:32561)
```

### 3. Fluent Bit 로그 수집기 배포

Elasticsearch / Kibana 가 정상 동작 중인 상태에서 실행합니다.

```bash
bash fluentbit.sh
```

수집 대상:

| 소스 | 인덱스 prefix |
|---|---|
| `/var/log/containers/*.log` (일반 컨테이너) | `k8s-app-YYYY.MM.DD` |
| `/var/log/containers/nx*.log` (nginx 컨테이너) | `k8s-nginx-YYYY.MM.DD` |
| 노드 `/var/log/syslog` | `k8s-node-syslog-YYYY.MM.DD` |
| Kubernetes Events | `k8s-events-YYYY.MM.DD` |

확인:

```bash
ES_PASS=$(kubectl get secret -n logging elasticsearch-master-credentials \
  -o jsonpath='{.data.password}' | base64 -d)

kubectl exec -n logging elasticsearch-master-0 -- \
  curl -sk -u "elastic:${ES_PASS}" https://localhost:9200/_cat/indices?v
```

### 4. Kibana 접속

NodePort `32561` 로 접근합니다. GKE 등 외부 통신이 필요한 경우 방화벽 규칙을 추가하세요.

```bash
gcloud compute firewall-rules create allow-32561-rule --allow=tcp:32561
```

로그인:

- URL: `http://<NODE_PUBLIC_IP>:32561`
- User: `elastic`
- Password:
  ```bash
  kubectl get secret -n logging elasticsearch-master-credentials \
    -o jsonpath='{.data.password}' | base64 -d
  ```

Kibana 메뉴 → **Stack Management** → **Index Management** 에서 `k8s-app-*`, `k8s-events-*` 인덱스를 확인할 수 있습니다.

---

## 설정 커스터마이즈

### Elasticsearch (`elasticsearch-values.yaml`)

```yaml
replicas: 2
resources:
  requests:
    cpu: "300m"
    memory: "300Mi"
  limits:
    cpu: "1000m"
    memory: "2Gi"
```

> `limits` 는 줄이지 마세요. Elasticsearch JVM heap 이 메모리 부족으로 OOMKilled 되면 클러스터가 다시 올라오지 않을 수 있습니다.

### Kibana (`kibana-values.yaml`)

```yaml
resources:
  requests:
    cpu: "300m"
    memory: "300Mi"
  limits:
    cpu: "1000m"
    memory: "2Gi"
```

### NodePort 변경

`deploy.sh` 상단의 변수를 수정하세요.

```bash
KIBANA_NODEPORT="32561"
```

---

## 정리

전체 리소스를 삭제하려면:

```bash
bash cleanup.sh
```

수행 내용:

1. `helm uninstall elasticsearch` / `helm uninstall kibana`
2. `logging` 네임스페이스의 잔여 리소스 (Role, RoleBinding, SA, ConfigMap, Job, Deployment, DaemonSet, StatefulSet, PVC, Secret) 일괄 삭제
3. Fluent Bit 의 ClusterRole / ClusterRoleBinding 삭제

> 네임스페이스 자체는 삭제하지 않습니다. 필요 시 `kubectl delete ns logging` 으로 직접 삭제하세요.

---

## 트러블슈팅

- **Kibana 가 계속 CrashLoopBackOff**
  Elasticsearch 가 완전히 Ready 되기 전에 Kibana 가 시작된 경우입니다. `bash cleanup.sh` 후 `bash deploy.sh` 를 다시 실행하세요. 이 스크립트는 ES Ready 를 보장한 뒤 Kibana 를 진행합니다.

- **Fluent Bit pod 가 인증 오류로 재시작**
  Elasticsearch 패스워드가 회전된 경우입니다. `kubectl delete secret fluent-bit-secrets -n logging` 후 `bash fluentbit.sh` 를 다시 실행하면 최신 패스워드로 다시 생성됩니다.

- **deploy.sh timeout 발생 (5분 초과)**
  노드 리소스가 부족하거나 이미지 pull 이 지연되는 경우입니다. `kubectl describe pod -n logging` / `kubectl get events -n logging --sort-by=.lastTimestamp` 로 원인을 확인하세요.
