# Lab 2 P2 — Application Ingress Avancée (Kubernetes)

**Réalisé par : Syrine Guesmi**

Déploiement d'un **echo-server** sur Minikube, exposé par un **Service ClusterIP** puis publié par un **Ingress NGINX** sur `echo.lab.local`, avec un script de diagnostic automatisé.

📄 **Compte rendu complet avec captures d'écran : [docs/COMPTE-RENDU.md](docs/COMPTE-RENDU.md)** (version PDF : [docs/COMPTE-RENDU.pdf](docs/COMPTE-RENDU.pdf))

![Architecture](docs/architecture.png)

## Contenu

| Fichier | Rôle |
|---|---|
| [`tp-ingress/01-namespace.yaml`](tp-ingress/01-namespace.yaml) | Namespace `tp-ingress` (isolation + Pod Security `restricted`) |
| [`tp-ingress/02-deployment.yaml`](tp-ingress/02-deployment.yaml) | echo-server ×2, startup/readiness/liveness probes, ressources, securityContext |
| [`tp-ingress/03-service.yaml`](tp-ingress/03-service.yaml) | Service ClusterIP `echo-svc` (80 → 8080) |
| [`tp-ingress/04-ingress.yaml`](tp-ingress/04-ingress.yaml) | Ingress `echo.lab.local` → `echo-svc` (classe `nginx`) |
| [`tp-ingress/05-check.sh`](tp-ingress/05-check.sh) | Diagnostic coloré : namespace, pods, endpoints, Ingress, adresse, DNS, HTTP |
| [`tp-ingress/kustomization.yaml`](tp-ingress/kustomization.yaml) | `kubectl apply -k tp-ingress/` |

## Démarrage rapide

```bash
minikube start
minikube addons enable ingress
kubectl apply -k tp-ingress/
minikube tunnel                     # dans un autre terminal, à laisser ouvert
# macOS / driver docker : 127.0.0.1 — Linux : $(minikube ip)
echo "127.0.0.1 echo.lab.local" | sudo tee -a /etc/hosts
./tp-ingress/05-check.sh
curl http://echo.lab.local/
```

Nettoyage : `kubectl delete -k tp-ingress/`

## Points clés

* Image `mendhak/http-https-echo:39` (multi-arch, non-root) à la place de `k8s.gcr.io/echoserver:1.10`, qui n'existe qu'en amd64.
* Pas d'annotation `rewrite-target` : elle réécrirait toutes les URL en `/`.
* Le script utilise le résolveur système plutôt que `nslookup`, qui ignore `/etc/hosts`.
* La démonstration de la readinessProbe montre qu'un pod NotReady est exclu du trafic, sans aucun 503.
