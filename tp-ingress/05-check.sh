#!/usr/bin/env bash
# 05-check.sh — Script de diagnostic « magique » du TP Ingress
# Affiche un tableau de bord : vert = OK, rouge = ce qui manque.
# Usage : ./05-check.sh            (variables surchargeables : NS, HOST)
set -uo pipefail   # pas de "set -e" : on veut exécuter TOUS les contrôles et
                   # afficher chaque problème, puis sortir en erreur à la fin.

NS="${NS:-tp-ingress}"
HOST="${HOST:-echo.lab.local}"
DEPLOY=echo-server
SVC=echo-svc
ING=echo-ingress

if [[ -t 1 || -n "${FORCE_COLOR:-}" ]]; then
  GREEN=$'\e[32m'; RED=$'\e[31m'; YELLOW=$'\e[33m'; BOLD=$'\e[1m'; RESET=$'\e[0m'
else
  GREEN=""; RED=""; YELLOW=""; BOLD=""; RESET=""
fi

FAILED=0
ok()   { printf '   %s✔ OK%s   %s\n' "$GREEN" "$RESET" "$*"; }
ko()   { printf '   %s✘ KO%s   %s\n' "$RED" "$RESET" "$*"; FAILED=$((FAILED + 1)); }
hint() { printf '   %s➜%s %s\n' "$YELLOW" "$RESET" "$*"; }
step() { printf '\n%s%s%s\n' "$BOLD" "$*" "$RESET"; }

command -v kubectl >/dev/null || { echo "kubectl introuvable dans le PATH"; exit 2; }

# 0. Pré-requis : sans API server joignable, tous les contrôles suivants
#    afficheraient « absent » à tort → on s'arrête avec un message clair.
step "0. Cluster ($(kubectl config current-context 2>/dev/null || echo '?')) :"
if err=$(kubectl --request-timeout=15s get --raw /readyz 2>&1); then
  ok "API server joignable"
else
  ko "API server injoignable : ${err##*: }"
  hint "minikube status   |   minikube start   (nœud surchargé ? attendre puis relancer)"
  exit 1
fi

step "1. Namespace :"
if kubectl get ns "$NS" 2>/dev/null; then
  ok "namespace $NS présent"
else
  ko "namespace $NS absent";  hint "kubectl apply -f 01-namespace.yaml"
fi

step "2. Pods :"
kubectl -n "$NS" get pods -l app=echo-server -o wide 2>/dev/null
desired=$(kubectl -n "$NS" get deploy "$DEPLOY" -o jsonpath='{.spec.replicas}' 2>/dev/null)
ready=$(kubectl -n "$NS" get deploy "$DEPLOY" -o jsonpath='{.status.readyReplicas}' 2>/dev/null)
if [[ -n "$desired" && "${ready:-0}" == "$desired" ]]; then
  ok "$ready/$desired pods Ready (readinessProbe OK)"
else
  ko "${ready:-0}/${desired:-?} pods Ready"
  hint "kubectl -n $NS describe pods -l app=echo-server   |   kubectl -n $NS logs -l app=echo-server"
fi

step "3. Service :"
if kubectl -n "$NS" get svc "$SVC" 2>/dev/null; then
  eps=$(kubectl -n "$NS" get endpointslices -l kubernetes.io/service-name="$SVC" \
        -o jsonpath='{range .items[*].endpoints[?(@.conditions.ready==true)]}{.addresses[0]}{" "}{end}' 2>/dev/null)
  if [[ -n "${eps// /}" ]]; then
    ok "service $SVC → endpoints prêts : $eps"
  else
    ko "service $SVC sans endpoint prêt (→ 503 côté Ingress)"; hint "vérifier selector / readinessProbe"
  fi
else
  ko "service $SVC absent"; hint "kubectl apply -f 03-service.yaml"
fi

step "4. Ingress :"
if kubectl -n "$NS" get ingress "$ING" 2>/dev/null; then
  hosts=$(kubectl -n "$NS" get ingress "$ING" -o jsonpath='{.spec.rules[*].host}')
  [[ " $hosts " == *" $HOST "* ]] && ok "règle pour $HOST" || ko "aucune règle pour $HOST (trouvé : $hosts)"
else
  ko "ingress $ING absent"; hint "kubectl apply -f 04-ingress.yaml"
fi
if kubectl -n ingress-nginx get deploy ingress-nginx-controller >/dev/null 2>&1; then
  ok "contrôleur ingress-nginx installé"
else
  ko "contrôleur ingress-nginx absent"; hint "minikube addons enable ingress"
fi

step "5. Adresse Ingress :"
addr=$(kubectl -n "$NS" get ingress "$ING" \
       -o jsonpath='{.status.loadBalancer.ingress[0].ip}{.status.loadBalancer.ingress[0].hostname}' 2>/dev/null)
if [[ -n "$addr" ]]; then
  ok "ADDRESS = $addr"
else
  ko "pas encore d'adresse"; hint "patienter ~30 s / lancer « minikube tunnel »"
fi

step "6. Test DNS local :"
# nslookup interroge directement le serveur DNS et IGNORE /etc/hosts (surtout sur macOS) :
# on utilise le résolveur système, qui lit /etc/hosts comme le navigateur et curl.
if [[ "$(uname)" == "Darwin" ]]; then
  resolved=$(dscacheutil -q host -a name "$HOST" 2>/dev/null | awk '/ip_address/ {print $2; exit}')
else
  resolved=$(getent hosts "$HOST" 2>/dev/null | awk '{print $1; exit}')
fi
if [[ -n "$resolved" ]]; then
  ok "$HOST → $resolved"
else
  ko "$HOST non résolu"; hint "Ajoutez « <IP> $HOST » dans /etc/hosts"
fi

step "7. Test HTTP de bout en bout :"
if [[ -n "$resolved" ]]; then
  code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 5 "http://$HOST/" 2>/dev/null)
  if [[ "$code" == "200" ]]; then
    ok "http://$HOST/ → HTTP $code"
  else
    ko "http://$HOST/ → HTTP ${code:-timeout}"; hint "minikube tunnel lancé ? IP correcte dans /etc/hosts ?"
  fi
else
  ko "test HTTP ignoré (DNS non résolu)"
fi

echo
if (( FAILED == 0 )); then
  printf '%s%sTout est vert → le site est accessible sur http://%s%s\n' "$BOLD" "$GREEN" "$HOST" "$RESET"
else
  printf '%s%s%d contrôle(s) en échec → voir les lignes rouges ci-dessus%s\n' "$BOLD" "$RED" "$FAILED" "$RESET"
fi
exit $(( FAILED > 0 ))
