# Projet Kube — schémas d'architecture

*Compagnon de [`PROJECT-STATUS.md`](PROJECT-STATUS.md). Mis à jour le 2026-12-04.
Les schémas sont en Mermaid : GitHub les affiche directement.*

## 1. Vue d'ensemble : réseau, nœuds et services

Deux chemins d'accès bien séparés : **Internet → 80/443** (seuls ports ouverts
par le security group de l'école) pour les outils web, et **Tailscale** depuis
le PC « mother » pour tout le reste (SSH, API Kubernetes, Ansible).

```mermaid
flowchart LR
    subgraph OP["Poste de pilotage — PC fixe « mother » (WSL)"]
        ANS["Ansible<br/>(playbook site.yml)"]
        KCTL["kubectl / helm / kubeseal"]
        GIT["Git<br/>D:\Projet Kube → ~/kube-project"]
    end

    USER(["Navigateur<br/>(toi / évaluateur)"])
    GH[("GitHub<br/>TheoDeschamps/kube-project<br/>branche main")]
    LE(["Let's Encrypt"])
    DISCORD(["Discord<br/>salon d'alertes"])

    subgraph AWS["AWS eu-west-3 — VPC 10.0.0.0/24"]
        SG{{"Security group école<br/>entrée : 80/443 uniquement"}}
        EFS[("EFS fs-0830b546aab35a39b<br/>monté sur chaque nœud (TLS)")]

        subgraph K1["kube-1 — 10.0.0.49 — IP publique 35.181.88.225<br/>control plane + worker — Tailscale 100.114.21.88"]
            CP["API server · etcd<br/>scheduler · controller-manager"]
            NP1["NodePort 80 / 443"]
            W1["pods applicatifs"]
        end
        subgraph K2["kube-2 — 10.0.0.80 — worker"]
            W2["pods applicatifs"]
        end
        subgraph K3["kube-3 — 10.0.0.93 — worker"]
            W3["pods applicatifs"]
        end
    end

    USER -- "HTTPS *.35-181-88-225.sslip.io" --> SG --> NP1
    OP == "Tailscale (SSH, 6443, Ansible)" ==> K1
    K1 -. "rebond SSH (ProxyCommand)" .-> K2
    K1 -. "rebond SSH (ProxyCommand)" .-> K3
    GIT -- "git push origin main" --> GH
    GH -- "ArgoCD lit main" --> CP
    LE -- "validation HTTP-01 (port 80)" --> NP1
    W2 -- "alertes" --> DISCORD
    K1 --- EFS
    K2 --- EFS
    K3 --- EFS
```

## 2. Les composants du cluster et leurs liens

Ce qui tourne dans le cluster (Kubernetes 1.36.7), regroupé par namespace.
Les pods sont répartis librement par le scheduler sur les 3 nœuds.

```mermaid
flowchart TB
    INET(["Internet → kube-1:80/443"])

    subgraph traefik["namespace traefik"]
        TRAEFIK["Traefik<br/>Ingress controller (NodePort 80/443)<br/>HTTP → HTTPS"]
    end

    subgraph certm["namespace cert-manager"]
        CM["cert-manager"]
        ISS["ClusterIssuers<br/>letsencrypt-staging / prod"]
    end

    subgraph argocd["namespace argocd"]
        ARGO["ArgoCD<br/>(se gère lui-même)"]
    end

    subgraph headlamp["namespace headlamp"]
        HL["Headlamp<br/>tableau de bord"]
    end

    subgraph monitoring["namespace monitoring"]
        PROM["Prometheus<br/>rétention 3 j"]
        GRAF["Grafana<br/>sans état"]
        AM["Alertmanager"]
        EXP["node-exporter (×3)<br/>kube-state-metrics"]
    end

    subgraph logging["namespace logging"]
        LOKI["Loki<br/>(single binary, 72 h)"]
        ALLOY["Grafana Alloy (×3)<br/>lit /var/log/pods"]
    end

    subgraph sealed["namespace sealed-secrets"]
        SS["Sealed Secrets<br/>contrôleur"]
    end

    subgraph storage["stockage"]
        LP["local-path<br/>(StorageClass par défaut)"]
        EFSCSI["driver EFS<br/>(StorageClass efs, statique)"]
    end

    subgraph ks["namespace kube-system"]
        CTRL["control plane<br/>etcd · scheduler · controller-manager · kube-proxy"]
        DNS["CoreDNS · Calico"]
    end

    INET --> TRAEFIK
    TRAEFIK -- "argocd.…sslip.io" --> ARGO
    TRAEFIK -- "headlamp.…sslip.io" --> HL
    TRAEFIK -- "grafana.…sslip.io" --> GRAF
    CM -- "certificats TLS des Ingress" --> TRAEFIK
    ISS --- CM

    EXP -- "métriques" --> PROM
    CTRL -- "métriques (2381, 10257, 10259, 10249)" --> PROM
    PROM -- "alertes" --> AM
    AM -- "webhook" --> DISCORD(["Discord"])
    GRAF -- "requêtes" --> PROM
    GRAF -- "requêtes" --> LOKI
    ALLOY -- "logs des pods" --> LOKI

    SS -- "déchiffre → Secrets<br/>(mot de passe Grafana, webhook Discord)" --> monitoring
    PROM -. "volume 5 Gi" .-> LP
    AM -. "volume 1 Gi" .-> LP
    LOKI -. "volume 5 Gi" .-> LP
    EFSCSI -. "base de l'application<br/>(sous-projet 4)" .-> EFS[("EFS")]
```

## 3. Le flux GitOps : du commit au cluster

Ansible ne fait qu'**un seul geste impératif** (installer ArgoCD et l'application
racine). Ensuite, toute modification passe par un commit.

```mermaid
flowchart LR
    DEV["Modification<br/>dans D:\Projet Kube"] --> VAL["scripts/validate.sh<br/>(schémas 1.36, limits,<br/>labels, TLS, versions)"]
    VAL --> COMMIT["git commit<br/>(branche feat → main)"]
    COMMIT --> PULL["WSL :<br/>git pull winrepo main"]
    PULL --> PUSH["git push origin main"]
    PUSH --> GH[("GitHub main")]
    GH --> ROOT["ArgoCD — application racine<br/>(infra/gitops/cluster/apps)"]
    ROOT --> APPS["11 Applications<br/>(une par composant)"]
    APPS --> K8S["Cluster<br/>synchronisé et auto-réparé<br/>(selfHeal)"]

    subgraph BOOT["Amorçage — une seule fois (Ansible)"]
        B1["Restaurer la clé<br/>Sealed Secrets"] --> B2["helm install ArgoCD<br/>(mêmes valeurs que Git)"] --> B3["Appliquer<br/>l'application racine"]
    end
    B3 -.-> ROOT
```

## 4. L'ordre de déploiement (sync waves)

ArgoCD déploie les composants vague par vague : une vague ne démarre que
lorsque la précédente est saine.

```mermaid
flowchart LR
    W2["wave -2<br/>Sealed Secrets<br/>local-path<br/>driver EFS"] --> W1["wave -1<br/>Traefik<br/>cert-manager"]
    W1 --> W0["wave 0<br/>ClusterIssuers<br/>ArgoCD (auto-géré)"]
    W0 --> WA["wave 1<br/>Headlamp<br/>(dashboard)"]
    WA --> WB["wave 2<br/>kube-prometheus-stack<br/>(monitoring)"]
    WB --> WC["wave 3<br/>Loki + Alloy<br/>(logs)"]
```

## 5. Le provisioning Ansible (playbook `site.yml`)

Un seul `ansible-playbook`, lancé depuis mother via Tailscale, mène d'un cluster
vide à un cluster qui se déploie seul depuis Git.

```mermaid
flowchart TB
    P1["1. Préparer les 3 nœuds<br/>common · containerd · kube-pkgs (1.36)"]
    P2["2. Control plane (kube-1)<br/>kubeadm-init (fichier de config) · Calico v3.33.1<br/>kubeadm-reconfigure · dossier EFS"]
    P3["3. Joindre kube-2 et kube-3<br/>kubeadm-join"]
    P4["4. Réserves mémoire/CPU des kubelets<br/>kubelet-config (3 nœuds)"]
    P5["5. Amorçage GitOps (kube-1)<br/>clé Sealed Secrets · ArgoCD · application racine"]
    P1 --> P2 --> P3 --> P4 --> P5
```

## 6. Avancement des sous-projets

```mermaid
flowchart LR
    S1["1. Accès & bootstrap infra<br/>✅ terminé"] --> S2["2. Socle GitOps<br/>🟡 déployé, finitions"]
    S2 --> S3["3. Sécurité<br/>OIDC (dex + Keycloak)<br/>admission policy<br/>⏳ à faire"]
    S2 --> S4["4. Application<br/>chart Helm, GitOps app,<br/>base sur EFS, rollout progressif<br/>⏳ à faire"]
    S3 --> S5["5. Soutenance<br/>⏳ à faire"]
    S4 --> S5
```
