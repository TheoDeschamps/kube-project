# Sous-projet 2 — Socle GitOps (exposition, dashboard, monitoring, logging)

Statut : design validé le 2026-10-02. Plan d'implémentation :
[2026-10-02-gitops-foundation-plan.md](../plans/2026-10-02-gitops-foundation-plan.md).
Les écarts décidés pendant la planification sont reportés ci-dessous (section
"Écarts décidés lors de la planification") et intégrés au texte.

## Contexte

Deuxième des 5 sous-projets du projet Epitech "Kube" (1. accès & bootstrap
infra — terminé ; 2. socle GitOps — ce document ; 3. sécurité/OIDC ;
4. application ; 5. préparation soutenance). Référence du sujet :
[docs/kube-project.pdf](../../kube-project.pdf) (v2.0.0). Consignes de
l'intervenant : [PROJECT-NOTES.md](../PROJECT-NOTES.md).

Ce sous-projet couvre, côté **infrastructure** (dépôt `infra/gitops/`) :
exposition (Ingress), HTTPS (cert-manager + Let's Encrypt), dashboard,
monitoring avec alerting, logging, opérateur GitOps, gestion des secrets,
stockage — plus les évolutions Ansible du sous-projet 1 qu'ils nécessitent.

## Contraintes structurantes

- **Security group géré par l'école, non modifiable** : seuls 80/443 sont
  ouverts depuis Internet. Tailscale (sur kube-1 uniquement) est le seul
  chemin pour tout autre port (SSH, apiserver 6443, Ansible) depuis la
  machine de pilotage, le **PC fixe "mother"**.
- **Exposition imposée** (sujet p.4) : Ingress controller joignable en
  NodePort, noms sslip.io sur l'IP publique stable de kube-1
  (`35.181.88.225`). **Tous** les endpoints exposés en HTTPS via
  cert-manager + Let's Encrypt (sujet p.3), y compris les outils d'admin
  (sujet p.2 : "apps **and services** of your infrastructure").
- **Pas de hairpin NAT** : depuis le VPC, l'IP publique de kube-1 n'est pas
  joignable (déjà rencontré au sous-projet 1). Sans impact ici, à traiter au
  sous-projet 3 (OIDC).
- **Capacités mesurées (2026-10-02)** : 3 × t4g.medium (2 vCPU Graviton2
  arm64, 3,7 GiB RAM vus par l'OS, disque 30 Go). RAM disponible : kube-1
  2,7 GiB (control plane ≈ 480 Mi), kube-2/3 3,2 GiB chacun → ≈ 8 GiB
  allouables après réserves. Mode de crédit CPU (standard/unlimited) inconnu.
- **EFS** `fs-0830b546aab35a39b` déjà monté par l'école sur chaque nœud
  (`/mnt/efs`, efs-utils + TLS). Le rôle d'instance
  `kubequest2-group-02-ec2-role` n'a **aucun droit sur l'API EFS**
  (`DescribeFileSystems`/`DescribeAccessPoints` refusés) → pas de
  provisioning dynamique possible.

## Décisions

| Sujet | Choix | Justification courte |
|---|---|---|
| Version de Kubernetes | **1.36** (révision du 2026-12-02, était 1.31) | Seule version maintenue (jusqu'au 2027-06-28) supportée par toute la stack : cert-manager 1.21 (1.33→1.36), ArgoCD 3.6 (1.34→1.37), kube-prometheus 0.19 et Calico 3.33 (1.35→1.37) ; 1.31 est hors maintenance depuis 2025 |
| Ordre de mise en place | Opérateur GitOps d'abord ; dashboard puis monitoring = premiers composants réconciliés | Rien d'installé "à la main" puis repris ; l'ordre de l'intervenant devient l'ordre des sync waves |
| Opérateur GitOps | **ArgoCD** | UI "Sync/Health" = vocabulaire exact du sujet ; app-of-apps + sync waves ; OIDC natif ; coût RAM absorbable |
| Exposition | **Ingress + Traefik** | Un Ingress = un hôte + son TLS, autonome par app ; respecte la séparation infra/app (Gateway API imposerait un listener par hôte dans la Gateway infra, faute de wildcard possible sur sslip.io) ; ingress-nginx retiré en mars 2026 |
| Entrée réseau | **NodePort 80/443** via `service-node-port-range=80-32767` | Lecture littérale du sujet ; déclaratif ; Traefik non épinglé à un nœud |
| Taint control plane | **Retiré** de kube-1 | Sujet : kube-1 = "control plane + worker" ; +≈1,5 GiB ; apiserver/etcd protégés par requests/limits + réserves kubelet |
| Dashboard | **Headlamp** | Léger, OIDC natif (sous-projet 3), successeur officiel (kubernetes-dashboard archivé début 2026) |
| Monitoring | **kube-prometheus-stack** | Référence, alertes K8s prêtes, CRD ServiceMonitor/PrometheusRule utilisables depuis le dépôt app. Plan B : VictoriaMetrics si RAM insuffisante |
| Alerting | Alertmanager → **Discord** | Démontrable en direct ; webhook stocké en SealedSecret |
| Logging | **Loki (SingleBinary) + Grafana Alloy** | Promtail EOL depuis le 2026-03-02 ; Alloy = successeur officiel |
| Secrets | **Sealed Secrets** | Autonome, interne au cluster ; External Secrets exigerait AWS Secrets Manager (droits IAM absents) ou un Vault |
| Stockage outils | **local-path-provisioner** (StorageClass par défaut) | Prometheus déconseille NFS ; historique conservé entre arrêts nocturnes |
| Stockage EFS | **aws-efs-csi-driver, mode statique**, DaemonSet nœud seul | TLS en transit (comme le montage école) ; pas de droits IAM → PV statiques déclarés dans Git |
| Organisation dépôt | **kustomize avec `helmCharts:`** (ArgoCD `--enable-helm`) | Chaque composant = base kustomize réutilisable (exigence du sujet), Helm en détail d'implémentation |
| Évolutions Ansible | **Phase 0** du plan de ce sous-projet | Changements faits pour ce sous-projet ; inclut le follow-up Tailscale de l'intervenant |

## Architecture et ordre de déploiement

Ansible fait **un seul geste impératif** (préparer le cluster, amorcer
ArgoCD) ; tout le reste vient de Git. ArgoCD lit
`infra/gitops/cluster/apps/` (app-of-apps) et déploie par sync waves, une
wave ne démarrant que lorsque la précédente est Healthy.

```
mother ──Tailscale──► kube-1 : ansible-playbook site.yml
   Phase 0 : kubeadm config (SANs Tailscale, NodePort 80-32767, réserves,
             métriques control plane), retrait du taint, dossier EFS
   gitops-bootstrap : restaure clé Sealed Secrets → helm install ArgoCD
                      → applique l'application racine
                                  │
                                  ▼  ArgoCD réconcilie depuis Git
 wave -2  socle        sealed-secrets · local-path-provisioner · efs-csi
 wave -1  réseau/TLS   traefik · cert-manager
 wave  0  émetteurs    ClusterIssuers LE (staging + prod) · argocd (auto-géré)
 wave  1  DASHBOARD    headlamp
 wave  2  MONITORING   kube-prometheus-stack (Prometheus, Grafana, Alertmanager→Discord)
 wave  3  LOGGING      loki · alloy
```

Endpoints publics (Ingress + Let's Encrypt) :
`argocd.35-181-88-225.sslip.io`, `headlamp.35-181-88-225.sslip.io`,
`grafana.35-181-88-225.sslip.io`. **Non exposés** (volontairement) :
Prometheus, Alertmanager, Loki, dashboard Traefik — consultés via Grafana
ou `kubectl port-forward` à travers Tailscale (réduit la surface à couvrir
par OIDC ; `port-forward` est couvert par l'OIDC de `kubectl`).

ArgoCD ≥ 1.8 ne calcule plus la santé des `Application` enfants : la
réactiver via `resource.customizations` (sinon les waves de l'app-of-apps
n'attendent pas réellement la wave précédente).

## Phase 0 — évolutions Ansible du cluster

### Pilotage depuis mother via Tailscale

- Nouveau `inventory/hosts-tailscale.ini` : kube-1 à `100.114.21.88`,
  kube-2/kube-3 par IP privée avec
  `ProxyJump ec2-user@100.114.21.88`.
- `inventory/hosts.ini` (exécution sur kube-1 via SSM) **conservé** comme
  filet de secours, sans dépendance à Tailscale.
- `group_vars/all.yml` : `kube1_private_ip: 10.0.0.49`,
  `kube1_tailscale_ip: 100.114.21.88`, `kube1_public_ip: 35.181.88.225` ;
  `control_plane_endpoint` pointe sur `kube1_private_ip` (découplé de
  `ansible_host`, cf. PROJECT-NOTES).
- Kubeconfig supplémentaire `fetched/kubeconfig-tailscale`
  (`server: https://100.114.21.88:6443`), gitignoré.
- Sur mother, exécution depuis le clone WSL `~/kube-project`, jamais
  depuis `/mnt/d`.

### `kubeadm-init` : fichier de configuration

Template `kubeadm-config.yaml.j2` (API `v1beta4`, Kubernetes 1.36) :

- `ClusterConfiguration` : `controlPlaneEndpoint` = IP privée ;
  `podSubnet` ; `apiServer.certSANs` = IP privée + IP Tailscale ;
  `apiServer.extraArgs` `service-node-port-range=80-32767` ; métriques
  exposées : `controllerManager`/`scheduler` `bind-address=0.0.0.0`,
  `etcd.local.extraArgs` `listen-metrics-urls=http://0.0.0.0:2381`.
- `KubeProxyConfiguration` : `metricsBindAddress: 0.0.0.0:10249`.
- `InitConfiguration` : `nodeRegistration.taints: []` (kube-1 jamais
  tainté sur un cluster neuf).
- `KubeletConfiguration` : `systemReserved` et `kubeReserved`
  (≈ 200 Mi / 100m chacun), en plus du seuil d'éviction existant.

Exposer les métriques du control plane évite que les alertes
`KubeSchedulerDown`/`etcdMembersDown`… sonnent en permanence. Risque
limité : ports non ouverts par le security group ; scheduler et
controller-manager exigent une authentification ; seul accès externe via
Tailscale (ACL restreinte aux appareils de l'utilisateur).

### Migration du cluster existant (idempotente)

Sur cluster neuf, `kubeadm init --config` suffit. Sur le cluster actuel,
exécuté uniquement si la config rendue a changé :

- certificat apiserver régénéré (`kubeadm init phase certs apiserver`) si
  l'IP Tailscale manque dans ses SANs (vérifié via `openssl`) ;
- manifests régénérés (`kubeadm init phase control-plane apiserver|
  controller-manager|scheduler`, `kubeadm init phase etcd local`) —
  coupure apiserver de quelques secondes ;
- `kubeadm init phase upload-config kubeadm|kubelet` ; ConfigMap
  `kube-proxy` mise à jour puis pods kube-proxy redémarrés ;
- sur chaque nœud : `kubeadm upgrade node phase kubelet-config` puis
  redémarrage du kubelet ;
- taint retiré **seulement s'il est présent** (nom de nœud réel à vérifier,
  probablement `ip-10-0-0-49…` et non `kube-1`).

### EFS

Rôle `efs-dirs` : crée `/mnt/efs/kube-project/` sur kube-1 (EFS partagé, un
seul nœud suffit). Le sous-dossier de la base sera ajouté au sous-projet 4.

## Amorçage GitOps — rôle `gitops-bootstrap`

S'exécute sur kube-1 (qui détient `admin.conf`), quel que soit
l'inventaire. Installe `helm` (version arm64 épinglée) et la librairie
Python `kubernetes` (modules `kubernetes.core.helm`/`k8s`). Idempotent.

1. **Clé Sealed Secrets** : si `secrets/sealed-secrets-key.yaml` existe sur
   la machine qui lance Ansible, l'appliquer dans le namespace
   `sealed-secrets` avant que le contrôleur n'existe. Sinon (premier
   cluster), sauter. En fin de playbook : attendre le contrôleur, puis
   rapatrier la clé dans `secrets/` (gitignoré) si absente.
2. **ArgoCD** : `helm install` du chart `argo-cd` (version épinglée) avec
   **le même fichier de valeurs** (`components/argocd/values.yaml`) et **le
   même nom de release** que ceux utilisés par kustomize, pour une reprise
   en main sans diff. Valeurs incluant `kustomize.buildOptions:
   --enable-helm` et la santé des `Application`.
3. **Application racine** : template du rôle
   (`roles/gitops-bootstrap/templates/root-app.yaml.j2`) →
   `infra/gitops/cluster/apps/`. Elle injecte le dépôt et la branche dans
   chaque Application enfant (`spec.source.kustomize.patches`).

Dépôt suivi : GitHub public `TheoDeschamps/kube-project`, sans identifiants.
`gitops_repo_url` et `gitops_revision` (= `main`) en variables Ansible
(`group_vars`), seul endroit où ils sont définis → bascule vers le dépôt école
en un point. Déployer = commit dans `D:\Projet Kube` (`main`), puis dans le
clone WSL `git pull winrepo main` et `git push origin main`.

Vigilance : si l'on alterne entre mother et le filet de secours kube-1, les
deux copies de `secrets/` doivent porter la même clé Sealed Secrets
(documenté dans le README).

## Réseau et TLS

### Traefik (wave -1)

Chart officiel, 1 replica. Service **NodePort** `nodePort: 80` / `443`,
`externalTrafficPolicy: Cluster`. IngressClass `traefik` par défaut ; seuls
des Ingress standards (`networking.k8s.io/v1`) sont utilisés (CRD Traefik
disponibles si besoin). Redirection HTTP→HTTPS globale sur l'entrée 80
(Let's Encrypt suit les redirections en HTTP-01). Dashboard Traefik non
exposé.

### cert-manager (waves -1 et 0)

Chart officiel (CRD incluses) en wave -1 ; `ClusterIssuer`
`letsencrypt-staging` et `letsencrypt-prod` en wave 0, HTTP-01 via
IngressClass `traefik`, compte ACME `theo.deschamps@epitech.eu`. Chaque
Ingress porte `cert-manager.io/cluster-issuer` + section `tls` (pas de
`Certificate` manuel).

### Limites Let's Encrypt

5 certificats identiques par semaine : les reconstructions de cluster
redemandent tous les certificats. Règle : l'émetteur est fixé **en un
seul endroit** (patch de l'overlay `cluster/`) ; **staging** pendant le
développement et les tests de reconstruction, **prod** pour les
validations réelles et la soutenance (bascule = une ligne dans Git).
sslip.io étant sur la Public Suffix List, le quota de 50/semaine porte sur
`35-181-88-225.sslip.io` seul.

### Noms d'hôtes

Schéma `<outil>.35-181-88-225.sslip.io`, suffixe défini une seule fois
dans `cluster/` (dérivé de `kube1_public_ip`).

## Socle, stockage, ArgoCD, dashboard

- **Sealed Secrets** (wave -2) : 1 replica, namespace `sealed-secrets`.
  Secrets du sous-projet : mot de passe admin Grafana, URL webhook Discord.
  Procédure `kubeseal --controller-namespace sealed-secrets` documentée.
- **local-path-provisioner** (wave -2) : StorageClass `local-path` **par
  défaut**.
- **aws-efs-csi-driver** (wave -2) : DaemonSet nœud uniquement (pas de
  contrôleur, inutile sans provisioning dynamique), StorageClass `efs`
  explicite (non par défaut). Aucun PV EFS permanent dans ce sous-projet ;
  vérification par un test ponctuel (PV/PVC/pod appliqués à la main puis
  supprimés). À vérifier : résolution de l'EFS par efs-utils via le DNS du
  VPC, sans appel API.
- **ArgoCD** (wave 0, auto-géré) : sans HA ; `applicationset-controller`,
  `notifications` et dex embarqué désactivés (dex : décision au
  sous-projet 3) ; `server.insecure: true` (TLS terminé par Traefik) ;
  Ingress `argocd.…` ; compte `admin` local jusqu'au sous-projet 3
  (mot de passe initial jamais dans Git).
- **Headlamp** (wave 1) : 1 replica, Ingress `headlamp.…`. Jusqu'au
  sous-projet 3 : jeton de ServiceAccount `headlamp-admin`
  (`cluster-admin`) à durée courte, généré à la demande
  (`kubectl create token headlamp-admin --duration=8h`), jamais stocké.
  Remplacé par l'OIDC natif de Headlamp au sous-projet 3.

## Observabilité

### kube-prometheus-stack (wave 2)

- Prometheus : 1 replica, rétention 3 jours, `retentionSize` 4 Go, PVC
  `local-path` 5 Gi, scrape 60 s.
- Grafana **sans état** : datasources Prometheus + Loki dans les valeurs ;
  dashboards via ConfigMaps (sidecar) ; mot de passe admin depuis le
  SealedSecret ; pas de PVC ; Ingress `grafana.…`.
- Prometheus Operator, kube-state-metrics, node-exporter conservés.
- Cibles control plane (etcd, scheduler, controller-manager, kube-proxy)
  joignables grâce à la phase 0.

### Alerting

Alertmanager 1 replica, PVC `local-path` 1 Gi. Récepteur `discord_configs`,
URL lue via `webhook_url_file` depuis le Secret issu du SealedSecret.
`Watchdog` routé vers un récepteur nul ; sévérité `info` non envoyée.
Démo : `PrometheusRule` de test ou pod volontairement en CrashLoop.

### Logging (wave 3)

- Loki `deploymentMode: SingleBinary`, 1 replica, stockage filesystem, PVC
  `local-path` 5 Gi, rétention 72 h (compactor). **Désactivés** :
  `chunksCache`/`resultsCache` (memcached, plusieurs Go demandés par
  défaut), MinIO, gateway, canary, tests.
- Alloy en DaemonSet : lit `/var/log/pods`, labels `namespace`, `pod`,
  `container`, `app` ; envoie au Service interne de Loki.
- Consultation via Grafana (Explore) ; Loki non exposé.

## Dépôt `infra/gitops/`

```
infra/gitops/
├── README.md           # structure, waves, ajouter un composant
├── scripts/validate.sh # contrôles hors ligne (build, schémas, règles projet)
├── components/         # bases kustomize réutilisables, une par brique
│   ├── sealed-secrets/  local-path/  efs-csi/
│   ├── traefik/  cert-manager/
│   ├── argocd/  headlamp/
│   ├── kube-prometheus-stack/
│   └── loki/  alloy/
└── cluster/            # spécifique à NOTRE cluster
    ├── shared/common/   # composant kustomize commun : label projet,
    │                    # bascule staging/prod LE, domaine sslip.io
    ├── apps/            # une Application ArgoCD par composant + sync wave
    └── overlays/        # instance de chaque composant (+ ses SealedSecrets)
```

Chaque composant : `kustomization.yaml` (`helmCharts:` avec chart, version
épinglée, `valuesFile`) + `values.yaml` + manifests propres (Ingress,
SealedSecret, ClusterIssuer…). `components/` reste générique ; tout ce qui
dépend du cluster (IP dans les hôtes, choix staging/prod) est dans
`cluster/`.

## Conventions

- **Labels recommandés** (`app.kubernetes.io/name`, `instance`,
  `component`, `part-of: kube-project`, `managed-by`) via
  `labels`/`commonLabels` kustomize.
- **Un namespace par composant** : `traefik`, `cert-manager`, `argocd`,
  `headlamp`, `monitoring`, `logging`, `sealed-secrets`,
  `local-path-storage`, efs-csi dans `kube-system`.
- **Versions épinglées** (charts et images) ; montée de version = commit.
- **Requests et limits CPU + RAM partout** (lettre du sujet) ; limites CPU
  **larges** pour éviter le bridage au démarrage.

## Budget de ressources (point de départ, à recalibrer via Prometheus)

| Composant | RAM requests (Mi) | RAM limits (Mi) |
|---|---|---|
| sealed-secrets | 64 | 128 |
| local-path-provisioner | 32 | 64 |
| efs-csi (nœud) × 3 | 3 × 64 | 3 × 128 |
| traefik | 100 | 200 |
| cert-manager (3 pods) | 128 | 256 |
| ArgoCD (server, repo-server, controller, redis) | 700 | 1 400 |
| headlamp | 64 | 128 |
| Prometheus | 512 | 1 024 |
| Grafana (+ sidecars) | 192 | 384 |
| Alertmanager + operator + kube-state-metrics | 192 | 384 |
| node-exporter × 3 | 3 × 32 | 3 × 64 |
| Loki | 256 | 512 |
| Alloy × 3 | 3 × 96 | 3 × 192 |
| **Total** | **≈ 2,8 GiB** | **≈ 5,6 GiB** |

≈ 8 GiB allouables : ≈ 5 GiB restent pour Keycloak/dex (sous-projet 3) et
l'application (sous-projet 4), estimés à ≈ 1,5–2 GiB. Le scheduler place
sur les requests ; la somme des limits peut dépasser la RAM d'un nœud.

## Vérification

- **Phase 0** : `ansible -i inventory/hosts-tailscale.ini all -m ping`
  depuis mother ; `kubectl get nodes` avec le kubeconfig Tailscale ; taint
  de kube-1 = `<none>` ; `service-node-port-range` dans le manifest
  apiserver ; allocatable réduit des réserves ; second run `changed=0`.
- **Bootstrap** : pods `argocd` Running ; application racine Synced/Healthy ;
  waves au vert dans l'ordre ; `secrets/sealed-secrets-key.yaml` présent ;
  test de restauration (suppression du Secret de clé, re-run, un
  SealedSecret existant se déchiffre toujours).
- **Réseau/TLS** : `curl -I http://grafana.…` → 308 vers HTTPS ;
  `kubectl get certificate -A` tous Ready ; émetteur Let's Encrypt visible
  via `openssl s_client` ; cadenas navigateur après bascule prod.
- **Socle/dashboard** : `kubectl get sc` montre `local-path (default)` et
  `efs` ; test EFS ponctuel OK ; connexion ArgoCD (admin) et Headlamp
  (jeton) en HTTPS ; application `argocd` Synced dans ArgoCD.
- **Observabilité** : toutes les cibles Prometheus `UP` (control plane
  compris) ; aucune alerte active au repos hors `Watchdog` ; alerte de test
  reçue sur Discord ; dashboards nœuds alimentés ; Explore
  `{namespace="kube-system"}` renvoie des logs ; historique conservé après
  un arrêt nocturne.

## Risques

| Risque | Parade |
|---|---|
| OOM au démarrage du matin | requests/limits, waves ordonnées, mesure via Prometheus, plan B VictoriaMetrics |
| Crédits CPU t4g en mode standard | démarrage lent = symptôme ; demander le mode à l'équipe pédagogique |
| Limites Let's Encrypt aux reconstructions | staging par défaut, prod en une ligne |
| Perte de la clé Sealed Secrets | sauvegarde automatique dans `secrets/` + test de restauration |
| Coupure apiserver pendant la migration | quelques secondes, migration lancée volontairement |
| Rendu Helm via kustomize (hooks) | vérifié composant par composant, options de chart adaptées |
| Changement d'IP privée de kube-2/3 | inventaire mis à jour à la main (déjà documenté) |

## Documentation à mettre à jour (validation fichier par fichier)

- `docs/superpowers/PROJECT-NOTES.md` : rôle de Tailscale (seul accès hors
  80/443), machine de pilotage = PC fixe "mother", follow-up Tailscale pris
  en charge par la phase 0.
- `infra/ansible/DISCOVERY.md` : capacités mesurées des nœuds, EFS
  `fs-0830b546aab35a39b`, rôle IAM sans droits EFS.
- `infra/ansible/README.md` : exécution depuis mother, kubeconfig
  Tailscale, bootstrap GitOps, procédure `kubeseal`.
- `docs/superpowers/plans/2026-09-21-infra-bootstrap-plan.md` : "laptop" →
  "PC fixe (mother)" dans la note de follow-up.
- Nouveau `infra/gitops/README.md`.

## Révision du 2026-12-02 : Kubernetes 1.31 → 1.36

Découvert à la tâche 10 du plan : aucune version maintenue de cert-manager ne
supporte Kubernetes 1.31 (seule la 1.19, en fin de vie depuis juillet 2026).
La cause de fond est l'âge de 1.31 lui-même (hors maintenance depuis 2025),
choisi au sous-projet 1. Déployer un composant de sécurité hors support n'est
pas acceptable ; le cluster passe donc à **Kubernetes 1.36**.

- **Pourquoi 1.36** : versions maintenues au 2026-12-02 = 1.35 (support actif
  jusqu'au 2026-12-28), 1.36 (jusqu'au 2027-06-28), 1.37. cert-manager 1.21
  s'arrête à 1.36 → 1.36 est la plus récente commune à toute la stack.
- **Calico** : v3.28.0 → **v3.33.1** (testé 1.35→1.37, manifeste `calico.yaml`
  toujours publié, images multi-architecture).
- **Méthode : reconstruction à neuf** plutôt que mise à jour version par version
  (1.31→1.32→…→1.36). Le cluster n'héberge encore aucune application ; la
  reconstruction répète en plus la démo "provisioning a fresh cluster with
  Ansible". Procédure manuelle et volontaire (geste destructeur), documentée
  dans le plan : `kubeadm reset` + désinstallation des paquets 1.31 sur les 3
  nœuds (le rôle `kube-pkgs` installe en `state: present` et bloque les mises à
  jour dans `dnf.conf`), puis le playbook.
- **Autres impacts** : `kubectl` 1.36 sur mother ; `validate.sh` valide contre
  les schémas 1.36 ; versions déjà fixées (Sealed Secrets 2.22.0, EFS 4.6.0,
  Traefik 42.4.3) compatibles. Driver EFS : pas de matrice publiée, vérifié en
  réel par le test de montage de la tâche 17.
- La procédure de reconstruction peut nourrir le bonus "documentation of the
  cluster upgrade process".

## Écarts décidés lors de la planification (2026-10-02)

1. **Application racine** générée par Ansible (template du rôle
   `gitops-bootstrap`) au lieu d'un fichier `infra/gitops/bootstrap/` : elle
   transmet dépôt et branche aux Applications enfants, définis une seule fois
   dans `group_vars`.
2. **`cluster/shared/common/`** ajouté : composant kustomize commun à tous les
   overlays (label projet, bascule staging/prod Let's Encrypt, domaine
   sslip.io via `cluster-settings`).
3. **Mesure des ressources via Prometheus** (PromQL) plutôt que `kubectl top` :
   metrics-server ne fait pas partie du périmètre.
4. **Phase 0 en deux nouveaux rôles** : `kubeadm-reconfigure` (migration du
   control plane existant, taint) et `kubelet-config` (réserves sur chaque
   nœud), plutôt qu'un `kubeadm-init` alourdi.
5. **`become: false`** sur les tâches Ansible déléguées à la machine locale
   (sinon le playbook demanderait le mot de passe sudo de mother) —
   correction d'un défaut latent du sous-projet 1.

## Hors périmètre

- **Sous-projet 3** : OIDC (dex + Keycloak) pour apiserver, Grafana,
  ArgoCD, Headlamp, kubectl ; réécriture CoreDNS (hairpin) ; RBAC fin ;
  ValidatingAdmissionPolicy.
- **Sous-projet 4** : application, Helm chart, PV EFS de la base, CronJob,
  registre privé, dépôt GitOps applicatif (`app/`).
- **Bonus** : kube-rbac-proxy pour Prometheus/Loki, NetworkPolicies.
