# 第 16 课 · K8s 实战：在 prod 命名空间部署一个 nginx 站点

> 本文是《从零学云原生》系列第 16 篇。
> 环境：RHEL 10 + k3s v1.36.5 + Traefik 3.7.13 

这次作业的目标不是"跑起来"，而是每一条需求都能对应到具体的 yaml 字段。下面记录整个过程、关键概念和踩过的坑。

## 完成状态

```text
$ curl -i -H "Host: shop.ghm.local" http://127.0.0.1/
HTTP/1.1 200 OK
Content-Type: text/html
...

$ kubectl get pods -n prod
NAME                    READY   STATUS    RESTARTS   AGE
shop-66786ff46-g87xj    1/1     Running   0          3m
shop-66786ff46-mlp7j    1/1     Running   0          3m
```

9 条需求全部落地，字段对照见下方[需求表](#需求)。

## 目录

- [完成状态](#完成状态)
- [环境](#环境)
- [前置条件](#前置条件)
- [需求](#需求)
- [仓库结构](#仓库结构)
- [整条链路](#整条链路)
- [部署](#部署)
- [核心概念](#核心概念)
- [踩坑记录](#踩坑记录)
- [验证方式](#验证方式)
- [Windows 端访问](#windows-端访问)
- [清理](#清理)

## 环境

| 项 | 值 |
|---|---|
| 操作系统 | openEuler 22.03 |
| 集群 | k3s 单节点，节点名 `k3s-node1` |
| 网络 | VMware NAT，节点 IP `192.168.191.129` |
| Ingress Controller | traefik（k3s 自带） |

## 前置条件

别人 clone 下来要能跑起来，需要先确认两件事：

```bash
# 1. 集群里有 traefik（k3s 自带）
kubectl get ingressclass

# 2. 节点能拉镜像
docker pull docker.m.daocloud.io/library/nginx:alpine
```

镜像说明：yaml 里用的是 DaoCloud 加速地址 `docker.m.daocloud.io/library/nginx:alpine`，因为国内直连 Docker Hub 经常超时。

- 能直连 Docker Hub → 换成 `nginx:alpine`
- 有自己的镜像仓库 → 换成对应地址
- 完全离线 → 先 `docker save` / `docker load` 导入节点

`alpine` 这个 tag 选它是为了体积小（约 40MB，完整版 180MB），启动快，做静态页面绰绰有余。严格来说 `alpine` 是滚动 tag，要固定版本可以写 `nginx:1.27-alpine`。

## 需求

| # | 需求 | 落点 |
|---|---|---|
| 1 | 命名空间 `prod`，所有对象放进去 | `metadata.namespace: prod` |
| 2 | 2 副本，指定镜像 | `spec.replicas: 2`；`containers[0].image` |
| 3 | 首页由 ConfigMap 提供，页面含 `OPS-2311` | `ConfigMap.data.index.html` |
| 4 | 容器内 nginx 监听 80，不改 nginx.conf | 镜像内 `/etc/nginx/conf.d/default.conf` 的 `listen 80;`；容器 `ports[0].containerPort: 80` |
| 5 | Service 集群内端口 8080，类型 ClusterIP | `spec.type: ClusterIP`；`spec.ports[0].port: 8080`；`targetPort: 80` |
| 6 | Ingress 域名 `shop.ghm.local`，后端指向 8080 | `rules[0].host`；`rules[0].http.paths[0].backend.service.port.number: 8080` |
| 7 | 就绪探针 GET / 返回 200 | `containers[0].readinessProbe.httpGet` |
| 8 | requests 50m/64Mi，limits 200m/128Mi | `containers[0].resources` |
| 9 | 不用 latest 标签 | `image: ...:alpine`（具体 tag） |

## 仓库结构

```text
.
├── 00-namespace.yaml     # prod 命名空间
├── 01-configmap.yaml     # 首页内容
├── 02-deployment.yaml    # 2 副本 nginx + 探针 + 资源限制
├── 03-service.yaml       # ClusterIP 8080
├── 04-ingress.yaml       # 域名访问
├── deploy.sh             # 按顺序执行的命令清单
└── README.md
```

## 整条链路

一行请求进来，经过这些环节：

```text
浏览器 http://shop.ghm.local/
      ↓ DNS 或 hosts 解析
   节点 192.168.191.129:80
      ↓ iptables DNAT 劫持
   traefik Pod（Ingress Controller）
      ↓ 按 Host 头匹配 Ingress 规则
   Service shop-svc:8080
      ↓ kube-proxy 按 targetPort 改写
   Pod（nginx）:80
      ↓ 读 root 目录下的 index.html
   ConfigMap 里那段 HTML 原样返回
      ↓
   浏览器解析渲染
```

四件事各自的归属：

| 环节 | 干什么 | 靠什么区分 |
|---|---|---|
| Ingress / traefik | 认域名，选后端 | 请求头里的 `Host` |
| Service | 认端口，选 Pod | `selector` 与 Pod 标签 |
| nginx | 找文件，返回内容 | 配置里的 `root` + `index` |
| 浏览器 | 解析 HTML/CSS/JS，渲染 | — |

## 部署

```bash
# 1. 命名空间（可重复执行）
kubectl create namespace prod --dry-run=client -o yaml | kubectl apply -f -
kubectl get ns

# 2. 首页内容
kubectl apply -f 01-configmap.yaml
kubectl get cm -n prod

# 3. 工作负载
kubectl apply -f 02-deployment.yaml
kubectl get pods -n prod -w          # 等到 2 个都 1/1

# 4. 服务
kubectl apply -f 03-service.yaml
kubectl get endpoints shop-svc -n prod    # 必须两个 :80

# 5. 域名入口
kubectl apply -f 04-ingress.yaml
kubectl get ingress -n prod

# 6. 验证
curl -i -H "Host: shop.ghm.local" http://127.0.0.1/
```

也可以直接跑脚本：

```bash
bash deploy.sh
```

顺手一个更规范的验证方式，不用伪装 Host 头：

```bash
curl --resolve shop.ghm.local:80:127.0.0.1 http://shop.ghm.local/
```

`--resolve` 让 curl 自己把域名解析到指定 IP，地址栏写的就是真实域名，看着更像真实访问。

## 核心概念

### 1. 三层端口，别混

```text
浏览器 :80  →  Service :8080  →  Pod :80
             ↑ 真实开的门      ↑ nginx 实际监听
```

| 字段 | 属于谁 | 本次的值 | 说明 |
|---|---|---|---|
| Ingress 入口 | Controller | 80 | 节点上监听，由 traefik 提供 |
| Service `port` | Service | 8080 | 集群内访问 `shop-svc:8080` |
| Service `targetPort` | 容器 | 80 | 必须等于容器实际端口 |
| 容器 `containerPort` | 容器 | 80 | 只是声明，不改实际监听 |

`containerPort` 是纯声明，nginx 监听哪个端口由镜像里 `listen 80;` 决定。把 `containerPort` 改成 8080，nginx 还是听 80。

Ingress 里的 `number: 8080` 和 Service 的 `port: 8080` 不是两个端口，是**同一个端口的两次提及**：一次定义，一次引用。改一个必须改另一个，否则 502。

### 2. kind 和 apiVersion 必须配对

`kind` 不只是打标签，它**决定了这个对象允许有哪些字段**。

```yaml
apiVersion: apps/v1
kind: Deployment          # 能用 spec.replicas / spec.template
```

```yaml
apiVersion: v1
kind: ConfigMap           # 只有 metadata + data，没有 spec
```

两者拼起来才定位到 API 里的唯一资源路径：

| apiVersion | kind | API 路径 |
|---|---|---|
| `v1` | ConfigMap | `/api/v1/configmaps` |
| `apps/v1` | Deployment | `/apis/apps/v1/deployments` |
| `networking.k8s.io/v1` | Ingress | `/apis/networking.k8s.io/v1/ingresses` |

配错就报 `no matches for kind "xxx" in version "yyy"`。

### 3. 就绪探针：Running 不等于可用

```yaml
readinessProbe:
  httpGet:
    path: /
    port: 80
  initialDelaySeconds: 5
  periodSeconds: 5
  timeoutSeconds: 3
  failureThreshold: 3
```

kubelet 会真的发 `GET /`，**状态码 2xx/3xx 才算成功**。失败时不重启容器，只是从 Service 里摘掉，不再转流量。

和 livenessProbe 的区别：

| 探针 | 检查 | 失败后果 |
|---|---|---|
| readinessProbe | 能不能接客 | 摘流量，状态 `0/1` |
| livenessProbe | 还活着吗 | 杀掉重启 |

所以 `0/1 Running` 看着"在跑"，实际完全不提供服务。

时间上要算清楚：`initialDelaySeconds: 5` + `periodSeconds × failureThreshold = 5 × 3`，最慢要 **20 秒**才能判定就绪。刚创建时显示 `0/1` 是正常的。

### 4. requests 和 limits

```yaml
resources:
  requests:
    cpu: 50m
    memory: 64Mi
  limits:
    cpu: 200m
    memory: 128Mi
```

| | requests | limits |
|---|---|---|
| 作用 | 调度依据，节点按这个预留 | 运行上限 |
| 超出后果 | — | CPU 被限流（throttle）；内存被 OOMKilled |

单位区分：`m` 是 CPU 的千分之一核（`1000m = 1 核`），`Mi` 是内存的 1024 进制兆。`m` 只给 CPU，`Mi` 只给内存，大小写都敏感。

顺带一个 QoS 概念：`requests < limits` 属于 **Burstable**，节点资源紧张时按等级决定先杀谁（Guaranteed > Burstable > BestEffort）。本次就是 Burstable。

### 5. 两种"路径"

```yaml
path: /                      # Ingress 里 → URL 路径
mountPath: /usr/share/nginx/html   # 容器里 → 文件系统路径
```

`path: /` 是"域名后面那一段"，跟服务器上文件放在哪个目录毫无关系。Ingress 找 Service 靠的是 `backend.service.name`，不是路径。

`pathType: Prefix` 表示前缀匹配，`/` 配 `Prefix` 就是接住这个域名的所有请求。它按**路径段**比对，不是纯字符串前缀——`/api` 匹配 `/api/users`，但不匹配 `/apix`。

## 踩坑记录

按实际发生的顺序，这些错误都真实出现过。编号按层分类：`S` 语法、`M` 语义、`O` 操作、`A` 架构。

### S — yaml 语法层

**S1. `Kind` 首字母大写**
字段名大小写敏感，必须小写 `kind`。

**S2. `apiVersion: apps/v1` 配 ConfigMap**
ConfigMap 属于核心组，必须 `v1`。报 `no matches for kind "ConfigMap" in version "apps/v1"`。

**S3. `app:shop` 冒号后没空格**
解析成一个字符串 `app:shop`，不是键值对。导致 selector 和 template labels 不匹配，apply 报 `selector does not match template labels`。

**S4. 中文全角冒号 `labels：`**
YAML 不认，肉眼几乎看不出来，报 `mapping values are not allowed in this context`。

**S5. `targetport` 小写 p**
被当成未知字段忽略，targetPort 默认等于 port（8080），打到 Pod 8080 上没人听。`Endpoints` 会显示 `:8080` 而不是 `:80`，这是最快的发现方式。

**S6. 列表项里的同级字段没对齐**

```yaml
ports:
  - port: 8080
    targetPort: 80      # 必须和上面的 port 对齐
```

多缩 2 格，YAML 就以为 `targetPort` 是 `port` 的子字段，报 `did not find expected key`。

**S7. vim 粘贴导致缩进阶梯化**
vim 默认 `autoindent`，粘贴时每行继承上一行缩进，越贴越深。

```bash
ggdG              # 清空整个文件（gg 回首行，dG 删到末行）
:set paste        # 关掉自动缩进
（粘贴）
:set nopaste
:wq
```

`set paste` 能救掉大部分缩进错误。

### M — 语义层

**M1. 把"2 副本"写成"2 个容器"**

```yaml
containers:
  - name: a
    image: nginx
  - name: b
    image: nginx
```

这是 **1 个 Pod 里 2 个容器**，不是 2 副本。两个 nginx 抢 80 端口，直接 `CrashLoopBackOff`。

副本要靠 `spec.replicas: 2`，容器只写一个。

**M2. `metadata.name: prod`**

把对象的名字和命名空间搞混了。写成这样 Deployment 会叫 `prod`，而 `namespace` 没写，直接跑到 `default`。

```yaml
metadata:
  name: shop        # 我叫什么
  namespace: prod   # 我住哪
```

**M3. 改了 yaml 但没 apply**

判断方法：看 Pod 名中间那串哈希。

```text
shop-5995b858fd-xxx   → 改之前
shop-66786ff46-xxx    → 改之后（哈希变了）
```

哈希是 ReplicaSet 按 pod 模板算出来的，**模板不变哈希就不变**。名字还是旧哈希，说明改动压根没进集群。

这条比反复 `kubectl get` 有用得多，一眼就能判断"我的修改到底生效没有"。

### O — 操作层

**O1. `kubectl get pods` 不加 `-n` 看错了地方**

默认只看 `default` 命名空间。作业对象在 `prod`，不加 `-n prod` 看到的全是以前实验留下的旧对象。

拿 default 里的 Pod 名去 `-n prod` 里 describe，报 `not found`。

**O2. `kubectl exec` 的两类错误**

第一类：漏了命令，报

```text
error: you must specify at least one command for the container
```

第二类：命令太长在终端折行，被截断执行，看起来像"卡死"，实际是命令没发全。

正确写法用简写，避免手打长 Pod 名：

```bash
kubectl exec -n prod deploy/shop -- cat /usr/share/nginx/html/index.html
```

`deploy/shop` 会让 kubectl 自己挑一个 Pod。另外 `cat` 这种一次性命令不要加 `-it`，`-it` 是给 `bash`/`sh` 用的。

终端真卡住时，最快的办法是开一个新标签页，不用硬救。

**O3. 在宿主机上 cat 容器里的文件**

```bash
cat /etc/nginx/conf.d/default.conf                      # 找不到
kubectl exec -n prod deploy/shop -- cat /etc/nginx/conf.d/default.conf   # 能查到
```

容器有自己独立的 `/etc`、`/usr`，和宿主机是两套文件系统。判断规则：**文件属于容器就加 exec，属于宿主机就直接敲。**

**O4. `curl http://localhost` 挂住，换 `127.0.0.1` 正常**

现象：命令执行后无输出，终端无响应，要 Ctrl+C 才能退出；同一时刻 `curl http://127.0.0.1/` 正常返回。

`ss -lntp | grep ':80'` 显示 IPv4 和 IPv6 都在监听，所以不能简单归因为"IPv6 没服务"，具体原因当时没查清。

**结论：测试统一用 `127.0.0.1` 或 `--resolve`，绕开这个问题。**

### A — 架构层

**A1. 宿主机上有 nginx 占着 80，但 Ingress 还能工作**

k3s 不是靠绑 socket 抢端口，而是用 **iptables DNAT 在 nat 表把流量改道**，请求在到达 socket 之前就奔向 traefik Pod 了。宿主机那个 nginx 一个字节都收不到。

验证：

```bash
iptables -t nat -S | grep 'dport 80'
```

看到 DNAT 指向 `10.42.x.x:80`（traefik Pod IP）就实锤了。

**A2. 用 IP 访问 404 不是配错了**

Ingress 要 Host 和 path 都匹配。`http://192.168.191.129/` 的 Host 是 IP，和 `shop.ghm.local` 对不上 → traefik 返回自己的 404。

**这个 404 反而是 Ingress 生效的证据**：说明 traefik 接到了请求，只是没匹配到规则。

所以最好的验证组合是两条一起跑：

```bash
curl http://127.0.0.1/                                # 404，证明 traefik 在接
curl -H "Host: shop.ghm.local" http://127.0.0.1/       # 200，证明规则在生效
```

比只贴一张成功截图更有说服力。

**A3. `:8080` 在浏览器里打不开**

8080 是 ClusterIP 的端口，只在集群内部可见。节点本身没监听 8080，外部输入它等于敲一扇不存在的门。

**A4. 502 和 503 指向的原因完全不同**

| 状态码 | 含义 | 排查方向 |
|---|---|---|
| 502 | 连不上后端 | `backend` 里的 Service 名字或端口写错、Pod 不在 |
| 503 | 连得上但没有可用后端 | Pod 全部未就绪，看 `kubectl get pods` 的 READY 列 |

两个都对不上时先查 `kubectl get endpoints shop-svc -n prod`：没有 IP 就是 503 那位，有 IP 但连不上就是 502 那位。

## 验证方式

### 正向验证：配的东西都生效了

| 检查项 | 命令 | 期望 |
|---|---|---|
| 命名空间 | `kubectl get ns` | prod 存在 |
| 对象都在 prod | `kubectl get deploy,svc,cm,ingress -n prod` | 四个都在 |
| 副本数 | `kubectl get pods -n prod` | 2 个，`1/1 Running` |
| 首页内容 | `kubectl exec -n prod deploy/shop -- cat /usr/share/nginx/html/index.html` | 含 OPS-2311 |
| 端口转换 | `kubectl get endpoints shop-svc -n prod` | 两个 `:80` |
| 探针 | `kubectl describe pod -n prod -l app=shop \| grep Readiness` | `http-get http://:80/` |
| 资源 | `kubectl describe pod -n prod -l app=shop \| grep -A6 -E 'Limits\|Requests'` | 50m/64Mi、200m/128Mi |
| 域名访问 | `curl -i -H "Host: shop.ghm.local" http://127.0.0.1/` | `HTTP/1.1 200 OK` |

### 反向验证：证明不是碰巧

| 检查项 | 命令 | 期望 |
|---|---|---|
| 作业对象没漏进 default | `kubectl get deploy,svc,cm,ingress -n default \| grep shop` | 无输出 |
| traefik 确实在接请求 | `curl http://127.0.0.1/` | `404 page not found` |
| Host 不匹配会被拦 | `curl -H "Host: localhost" http://127.0.0.1/` | `404 page not found` |

反向验证这三条比正向更能说明 Ingress 在工作：404 出自 traefik，说明它收到了请求并拒绝了不匹配的 Host。如果换成别的 Web 服务器占着 80，这三条的表现会完全不同。

## Windows 端访问

`shop.ghm.local` 公网上不存在，得手动加映射。

管理员 PowerShell：

```powershell
Add-Content -Path "C:\Windows\System32\drivers\etc\hosts" -Value "192.168.191.129 shop.ghm.local" -Encoding ASCII
ipconfig /flushdns
```

然后浏览器访问 `http://shop.ghm.local/`，**不带端口**。

如果打不开，检查 Chrome 的「使用安全 DNS」有没有开着，开了会绕过 hosts。

## 清理

按依赖顺序反着删：

```bash
kubectl delete -f 04-ingress.yaml
kubectl delete -f 03-service.yaml
kubectl delete -f 02-deployment.yaml
kubectl delete -f 01-configmap.yaml
kubectl delete namespace prod
```

或者一把删掉整个命名空间，里面的对象会跟着走：

```bash
kubectl delete namespace prod
```

## 这次最大的收获

不是会写 5 个 yaml，而是知道了**出问题该按什么顺序查**。

这次的链路是固定的，所以排错也有固定顺序：

```text
Pod 起来了没        → kubectl get pods -n prod
就绪了没            → READY 是不是 1/1
Service 选到了没    → kubectl get endpoints
Ingress 匹配了没    → 带 Host 头 curl
traefik 活着没      → kubectl get pods -n kube-system
```

从下往上查，看到哪一层断了就在哪一层停。以前遇到报错就乱翻 yaml，现在能定位到具体环节。

还有一件事体会很深：**报错信息其实一直在告诉你答案**，只是需要看得懂。

- `no matches for kind` → kind 或 apiVersion 错
- `selector does not match template labels` → 标签不一致
- `did not find expected key` → 缩进层级错
- `configmap not found` → 命名空间或名字错
- `must specify at least one command` → exec 少了 `--`

这五类基本覆盖了这次所有报错。认得出来，就不用一条条猜。

## 后续

- 补 livenessProbe，把存活和就绪分开
- 换成 NFS 持久化，验证 Pod 重建后内容不丢
- 尝试 `nginx-ingress` 替换 traefik，对比两者的 ingressClass 配置
- 补一个 HPA，观察资源限制和自动扩容的关系
