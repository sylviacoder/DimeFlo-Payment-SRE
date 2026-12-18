# k8s

Kubernetes manifests for payments-api: namespace, deployment, service, HPA, PodDisruptionBudget, config map, migration job and an example secret (Kustomize). There's no ingress yet.

Chaos endpoints are never exposed: the Service only publishes the public port, not the admin/chaos port (9090). Reach it with `kubectl -n payments port-forward deploy/payments-api 9090`.
