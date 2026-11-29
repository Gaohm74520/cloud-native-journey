#!/usr/bin/env bash
# 按顺序部署，重复执行安全（幂等）

set -e

# 切到脚本所在目录，避免在别的目录执行时找不到 yaml
cd "$(dirname "$0")"

# 1. 命名空间：可重复执行
kubectl create namespace prod --dry-run=client -o yaml | kubectl apply -f -

# 2. 首页内容
kubectl apply -f 01-configmap.yaml

# 3. 工作负载（等新 Pod 变成 1/1）
kubectl apply -f 02-deployment.yaml
kubectl get pods -n prod

# 4. 服务（endpoints 必须有 :80）
kubectl apply -f 03-service.yaml
kubectl get endpoints shop-svc -n prod

# 5. 域名入口
kubectl apply -f 04-ingress.yaml

# 6. 验证：应为 HTTP/1.1 200 OK
echo "--- 验证 ---"
curl -i -H "Host: shop.ghm.local" http://127.0.0.1/ | head -5
