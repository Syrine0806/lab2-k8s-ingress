# Compte rendu — Lab 2 P2 : Application Ingress Avancée

| Informations | |
|---|---|
| **Étudiante** | Syrine Guesmi |
| **TP** | Lab 2 P2 — Application Ingress Avancée (Kubernetes / Minikube / Ingress NGINX) |
| **Date de réalisation** | 2–3 décembre 2026 |
| **Dépôt** | <https://github.com/Syrine0806/lab2-k8s-ingress> |

---

## 1. Objectif

À la fin de ce TP, l'objectif est de savoir :

1. déployer une application web (**echo-server**) ;
2. l'exposer avec un **Service ClusterIP** ;
3. la publier à l'extérieur du cluster avec une ressource **Ingress NGINX** sur le nom d'hôte `echo.lab.local`.

Un echo-server renvoie dans sa réponse tout ce qu'il reçoit (méthode, URL, en-têtes, corps). Il permet donc de vérifier à chaque requête ce que le contrôleur Ingress transmet réellement au pod.

## 2. Environnement de réalisation

| Élément | Version / valeur |
|---|---|
| Poste | macOS (Apple Silicon, **arm64**) |
| Moteur de conteneurs | Docker 28.4 via Colima (VM 4 CPU / 6 Go) |
| Minikube | v1.39.0, driver `docker` |
| Kubernetes | v1.37.0 (runtime containerd 2.3.4) |
| Contrôleur Ingress | addon Minikube `ingress` → ingress-nginx **v1.15.1** |
| Image applicative | `mendhak/http-https-echo:39` (voir § 6.1) |

## 3. Architecture

![Architecture](architecture.png)

Une requête suit le chemin suivant : le client envoie `GET http://echo.lab.local/...`. Le contrôleur NGINX choisit la règle de l'Ingress `echo-ingress` d'après l'en-tête **Host** et le **chemin**, puis transmet la requête au Service `echo-svc` (ClusterIP, port 80). Le Service répartit la charge entre les pods **Ready** (port 8080). Un pod dont la readinessProbe échoue ne reçoit aucun trafic.

## 4. Arborescence du rendu

```
tp-ingress/
├── 01-namespace.yaml     # Isolation du TP (+ Pod Security "restricted")
├── 02-deployment.yaml    # echo-server ×2 + startup/readiness/liveness probes
├── 03-service.yaml       # Service ClusterIP echo-svc (80 → 8080)
├── 04-ingress.yaml       # Règle Ingress echo.lab.local → echo-svc
├── 05-check.sh           # Script de diagnostic coloré (OK / KO)
└── kustomization.yaml    # Bonus : tout appliquer avec `kubectl apply -k .`
```

## 5. Réalisation pas à pas

### Étape 0 et 1 — Démarrer Minikube et activer l'Ingress

```bash
minikube start --driver=docker --cpus=2 --memory=4000
minikube addons enable ingress
```

Le nœud `minikube` est `Ready` (IP interne `192.168.49.2`). L'addon `ingress` est activé et le pod `ingress-nginx-controller` est en `Running`. Ses redémarrages (colonne `RESTARTS`) datent de l'épisode de surcharge de la VM décrit au § 7.

![Minikube et addon ingress](screenshots/00-minikube.png)

### Diagnostic initial (avant déploiement)

Le script de diagnostic est lancé avant toute création de ressource. Il signale en rouge chaque élément manquant et propose la commande qui le corrige. Seul le contrôleur NGINX, installé à l'étape précédente, est déjà au vert.

![05-check.sh avant déploiement](screenshots/01-check-avant.png)

### Étape 2 — Création des ressources

#### `01-namespace.yaml`

```yaml
apiVersion: v1
kind: Namespace
metadata:
  name: tp-ingress
  labels:
    app.kubernetes.io/part-of: tp-ingress
    pod-security.kubernetes.io/enforce: restricted
    pod-security.kubernetes.io/enforce-version: latest
```

Le namespace isole les ressources du TP. Le label Pod Security Admission `restricted` fait refuser par l'API server tout pod non sécurisé : conteneur root, escalade de privilèges, capabilities non supprimées, etc.

#### `02-deployment.yaml` (extrait commenté)

```yaml
spec:
  replicas: 2
  strategy:
    rollingUpdate: { maxUnavailable: 0, maxSurge: 1 }  # jamais moins de 2 pods prêts
  template:
    spec:
      automountServiceAccountToken: false
      securityContext:
        runAsNonRoot: true
        runAsUser: 1000
        seccompProfile: { type: RuntimeDefault }
      containers:
        - name: echo
          image: mendhak/http-https-echo:39
          ports: [{ name: http, containerPort: 8080 }]
          startupProbe:                  # démarrage : jusqu'à 60 s
            httpGet: { path: /healthz, port: http }
            periodSeconds: 2
            timeoutSeconds: 3
            failureThreshold: 30
          readinessProbe:                # ← clé du TP
            httpGet: { path: /healthz, port: http }
            initialDelaySeconds: 3
            periodSeconds: 2
            timeoutSeconds: 3
          livenessProbe:                 # plus tolérante
            httpGet: { path: /healthz, port: http }
            periodSeconds: 10
            timeoutSeconds: 5
            failureThreshold: 6
          resources:
            requests: { cpu: 50m, memory: 64Mi }
            limits:   { memory: 128Mi }
          securityContext:
            allowPrivilegeEscalation: false
            capabilities: { drop: ["ALL"] }
```

Les trois sondes ont des rôles distincts :

* **startupProbe** : protège le démarrage. Tant qu'elle n'a pas réussi, les deux autres sondes sont suspendues.
* **readinessProbe** (clé du TP) : décide si le pod reçoit du trafic. En cas d'échec, le pod est retiré des endpoints du Service, sans être redémarré. C'est ce qui évite les « 503 Service Temporarily Unavailable ».
* **livenessProbe** : redémarre le conteneur s'il est bloqué. Elle est volontairement plus tolérante que la readiness : on isole un pod d'abord et on ne le redémarre qu'en dernier recours.

#### `03-service.yaml`

```yaml
spec:
  type: ClusterIP
  selector: { app: echo-server }
  ports:
    - name: http
      port: 80          # port exposé dans le cluster
      targetPort: http  # port nommé du conteneur (8080)
```

#### `04-ingress.yaml`

```yaml
spec:
  ingressClassName: nginx
  rules:
    - host: echo.lab.local
      http:
        paths:
          - path: /
            pathType: Prefix
            backend: { service: { name: echo-svc, port: { name: http } } }
```

#### Application

```bash
kubectl apply -f 01-namespace.yaml -f 02-deployment.yaml -f 03-service.yaml -f 04-ingress.yaml
kubectl -n tp-ingress rollout status deployment/echo-server
```

Aucun avertissement Pod Security n'apparaît, ce qui confirme que le pod respecte le profil `restricted`. Le rollout se termine quand les deux pods ont passé leur readinessProbe.

![kubectl apply + rollout](screenshots/02-apply.png)

**Vérification des ressources.** Le Deployment est en 2/2, les pods `1/1 Running` avec 0 redémarrage. Le Service a une `CLUSTER-IP`. L'EndpointSlice liste les 2 IP de pods, et l'Ingress affiche `HOSTS = echo.lab.local` et `ADDRESS = 192.168.49.2` :

![Ressources créées](screenshots/03-ressources.png)

Le `describe` de l'Ingress montre que la règle `echo.lab.local /` pointe vers `echo-svc:http`, résolu en `10.244.0.6:8080` et `10.244.0.7:8080` :

![describe ingress](screenshots/04-describe-ingress.png)

Les sondes et les ressources (requests/limits) sont bien appliquées aux pods :

![Sondes et ressources](screenshots/05-probes.png)

### Étapes 3 à 5 — Accès depuis le poste (tunnel, IP, fichier hosts)

#### Particularité macOS + driver Docker

L'IP `192.168.49.2` (`minikube ip`) se trouve dans un réseau Docker interne à la VM. Elle **n'est pas joignable depuis macOS**. Minikube l'indique lui-même à l'activation de l'addon : *« exécutez `minikube tunnel` et vos ressources ingress seront disponibles à 127.0.0.1 »*. Sur Mac, la procédure de l'énoncé devient donc :

```bash
# Terminal séparé, laissé ouvert (demande sudo) :
minikube tunnel
# Entrée hosts vers 127.0.0.1 (et non 192.168.49.2) :
sudo sh -c 'echo "127.0.0.1 echo.lab.local" >> /etc/hosts'
curl http://echo.lab.local/
```

Ces deux commandes demandent le mot de passe administrateur, qui n'était pas disponible dans la session où les captures ont été faites. L'accès a donc été validé avec **la même chaîne de bout en bout**, sans droits root :

* `kubectl -n ingress-nginx port-forward svc/ingress-nginx-controller 8088:80` relie `127.0.0.1:8088` au contrôleur NGINX ;
* `curl --resolve echo.lab.local:8088:127.0.0.1 ...` envoie une vraie requête vers le nom `echo.lab.local`, avec l'en-tête `Host` correspondant. C'est exactement ce que ferait l'entrée `/etc/hosts`.

Le trafic traverse donc bien Ingress NGINX → Service → Pod. Seule la résolution du nom diffère.

L'IP de l'Ingress a aussi été testée directement depuis le nœud Minikube, où `192.168.49.2` est routable :

![Test de l'IP de l'Ingress depuis le nœud](screenshots/12-ip-ingress.png)

### Étape 7 — Tests fonctionnels de l'Ingress

**Requête GET via le nom d'hôte.** L'echo-server renvoie le chemin d'origine (`/api/test`), la query string, le `hostname` `echo.lab.local`, l'en-tête personnalisé `X-Etudiante` et les en-têtes ajoutés par NGINX (`x-forwarded-for`, `x-request-id`). Il indique aussi le nom du pod qui a répondu :

![curl via l'Ingress](screenshots/06-curl-ingress.png)

**Répartition de charge.** Six requêtes successives sont servies alternativement par les 2 réplicas :

![Load-balancing](screenshots/07-loadbalancing.png)

**Routage par nom d'hôte.** Le même point d'entrée répond `200` pour `echo.lab.local` et `404` (backend par défaut de NGINX) pour un hôte qui n'est déclaré dans aucune règle :

![Routage par Host](screenshots/08-host-inconnu.png)

**Requête POST avec corps JSON.** Le corps est transmis intact jusqu'au pod :

![POST via l'Ingress](screenshots/09-post.png)

**Logs des pods.** Chaque requête de test apparaît dans les logs (`GET /api/test`, `POST /formulaire`, `GET /depuis-le-noeud`), ainsi que les appels périodiques de la sonde (`kube-probe/1.37`) :

![Logs des pods](screenshots/13-logs.png)

**Navigateur.** Google Chrome ouvre `http://echo.lab.local/...`, avec le nom résolu vers le port-forward, et affiche la réponse de l'echo-server. On y voit `host: echo.lab.local`, les en-têtes `x-forwarded-*` ajoutés par NGINX et le pod qui a répondu :

![Navigateur](screenshots/15-navigateur.png)

### Démonstration du rôle de la readinessProbe

Pour vérifier concrètement le comportement décrit dans l'énoncé, on déploie volontairement une version dont la readinessProbe interroge un mauvais port (9999) :

* le nouveau pod démarre mais reste **`0/1` (NotReady)** ;
* dans l'EndpointSlice, il apparaît avec **`ready=false`** et ne reçoit donc aucun trafic ;
* grâce à `maxUnavailable: 0`, les 2 anciens pods continuent de servir : **4 requêtes sur 4 en HTTP 200**, aucun 503.

![Démonstration readinessProbe](screenshots/10-readiness-demo.png)

La version défectueuse est ensuite annulée avec `kubectl rollout undo`, puis le manifeste Git est réappliqué pour que le cluster corresponde à nouveau au fichier :

![Rollback](screenshots/11-rollback.png)
![Resynchronisation avec le manifeste](screenshots/11b-resync.png)

### Étape 6 — Diagnostic final avec `05-check.sh`

![05-check.sh après déploiement](screenshots/14-check-apres.png)

Les contrôles 0 à 5 sont **verts** : cluster joignable, namespace, 2/2 pods Ready, Service avec endpoints prêts, règle Ingress et contrôleur présents, adresse `192.168.49.2`.
Les contrôles 6 (DNS) et 7 (HTTP sur `http://echo.lab.local/` port 80) sont **rouges, comme prévu** : l'entrée `/etc/hosts` et `minikube tunnel` n'ont pas pu être mis en place sans droits administrateur (voir « Particularité macOS » aux étapes 3 à 5). Le script le signale et indique l'action corrective. Une fois ces deux commandes exécutées, les contrôles 6 et 7 vérifient la résolution du nom et le code HTTP 200.

## 6. Écarts par rapport à l'énoncé et bonnes pratiques appliquées

### 6.1 Corrections nécessaires

| Énoncé | Problème constaté | Choix retenu |
|---|---|---|
| Image `k8s.gcr.io/echoserver:1.10` | Le registre `k8s.gcr.io` est gelé (remplacé par `registry.k8s.io`). Surtout, l'image n'existe qu'en **amd64** : `docker manifest inspect` ne liste que `"architecture": "amd64"`, elle ne peut donc pas tourner sur un nœud arm64. | `mendhak/http-https-echo:39` : echo-server multi-architecture (amd64/arm64), qui écoute aussi sur **8080**, renvoie méthode/URL/en-têtes/corps et tourne en utilisateur **non-root** (uid 1000). Version figée (pas de `latest`). |
| `nginx.ingress.kubernetes.io/rewrite-target: /` | Inutile avec `path: /`. Sans groupe de capture, elle réécrit **toute** URL en `/` : `/api/test` arriverait en `/` sur le pod, ce qui fausse le test d'un echo-server. | Annotation supprimée. Le chemin d'origine est préservé (`"path": "/api/test"` dans la capture). |
| `nslookup echo.lab.local` dans le script | `nslookup` interroge directement le serveur DNS et **ignore `/etc/hosts`**. Le test échouerait donc même avec une entrée hosts correcte. | Utilisation du résolveur système (`dscacheutil` sous macOS, `getent hosts` sous Linux), qui lit `/etc/hosts` comme curl et le navigateur. |
| `set -e` dans le script | Le script s'arrête au premier échec : on ne voit qu'un problème à la fois, et seul le test DNS final avait une solution de repli. | `set -uo pipefail` : tous les contrôles s'exécutent, chacun affiche **✔ OK (vert) / ✘ KO (rouge)** avec une piste de correction, et le code retour vaut 1 s'il y a au moins un échec (utilisable en CI). |
| Hosts → `<minikube-ip>` | Sur macOS avec le driver Docker, `192.168.49.2` n'est pas routable depuis l'hôte. | Documenté : utiliser `127.0.0.1` avec `minikube tunnel`. |

### 6.2 Bonnes pratiques ajoutées

| Domaine | Mise en œuvre |
|---|---|
| **Disponibilité** | 2 réplicas ; `RollingUpdate` avec `maxUnavailable: 0` (zéro interruption, démontré ci-dessus) ; `startupProbe` + `readinessProbe` + `livenessProbe` aux rôles distincts ; `timeoutSeconds` explicites. |
| **Ressources** | `requests` CPU/mémoire (placement par le scheduler) et `limits.memory` (protège le nœud). Pas de limite CPU, pour éviter le throttling. |
| **Sécurité** | Pod Security Admission `restricted` sur le namespace ; `runAsNonRoot`, `seccompProfile: RuntimeDefault`, `allowPrivilegeEscalation: false`, `capabilities.drop: [ALL]` ; `automountServiceAccountToken: false`. |
| **Lisibilité / maintenance** | Labels recommandés `app.kubernetes.io/*` ; ports **nommés** (`http`) référencés par le Service, l'Ingress et les sondes ; `ingressClassName` explicite ; `kustomization.yaml` pour `kubectl apply -k .`. |
| **Validation** | `kubectl apply --dry-run=server` avant application ; diagnostic automatisé (`05-check.sh`) avant et après ; manifeste réappliqué après le rollback (GitOps : le fichier reste la source de vérité). |

## 7. Problèmes rencontrés et résolution

1. **Image incompatible arm64.** Repérée avant le déploiement grâce à `docker manifest inspect`, puis remplacée (§ 6.1).

2. **Nœud surchargé : redémarrages en boucle.** Lors d'un premier essai, la VM Colima partagée avec d'autres labs (3 clusters kind, une stack ELK, etc.) était saturée : charge ≈ 57 sur 4 CPU, environ 110 Mo de RAM libre. Les événements Kubernetes montraient :

    * `Readiness probe failed: ... context deadline exceeded (Client.Timeout exceeded while awaiting headers)` ;
    * `Container echo failed liveness probe, will be restarted` ;
    * `Node is not ready`.

    L'application répondait pourtant `200` sur `/healthz` (visible dans ses logs). Le délai par défaut des sondes (`timeoutSeconds: 1`) était simplement trop court pour un nœud saturé. Corrections apportées :

    * ajout d'une `startupProbe` ;
    * `timeoutSeconds` porté à 3 s (readiness) et 5 s (liveness) ;
    * liveness plus tolérante (`failureThreshold: 6`).

    Avec ces réglages, les pods n'ont plus redémarré, même pendant un redémarrage de l'API server. Les autres labs ont ensuite été mis en pause (`docker pause`, sans perte d'état) le temps des captures finales.

3. **Faux négatifs du script.** Quand l'API server ne répondait pas, l'ancienne version du script affichait « namespace absent », ce qui était trompeur. Ajout d'un **contrôle 0** qui vérifie `/readyz` avant tout le reste et affiche un message explicite.

4. **Accès depuis macOS sans droits root.** Voir « Particularité macOS » aux étapes 3 à 5 (port-forward + `--resolve`).

## 8. Conclusion

Les trois objectifs du TP sont atteints :

1. l'application echo-server est déployée en 2 réplicas sécurisés, avec des sondes de santé ;
2. elle est exposée en interne par le Service ClusterIP `echo-svc` ;
3. elle est publiée par l'Ingress NGINX sur `echo.lab.local`, avec un routage par hôte vérifié (200 / 404), une répartition de charge entre les pods et le chemin d'origine conservé.

La démonstration volontaire montre concrètement le rôle de la readinessProbe : un pod non prêt est exclu du trafic, sans aucune erreur 503 côté client. Enfin, le script `05-check.sh` fournit en quelques secondes un tableau de bord vert/rouge de toute la chaîne.

## 9. Reproduire le TP

```bash
git clone https://github.com/Syrine0806/lab2-k8s-ingress.git
cd lab2-k8s-ingress/tp-ingress
minikube start && minikube addons enable ingress
kubectl apply -k .                # ou les 4 fichiers avec -f
minikube tunnel                   # autre terminal, laisser ouvert
# macOS / driver docker : 127.0.0.1 — Linux : $(minikube ip)
echo "127.0.0.1 echo.lab.local" | sudo tee -a /etc/hosts
./05-check.sh && curl http://echo.lab.local/
# Nettoyage
kubectl delete -k .
```
