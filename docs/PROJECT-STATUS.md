# Projet Kube — résumé et état d'avancement

*Mis à jour le 2026-12-03.*

## Le projet en bref

Projet Epitech « Kube » : concevoir et déployer un cluster Kubernetes complet
sur 3 VMs AWS fournies par l'école (`kube-1` control plane + worker,
`kube-2` / `kube-3` workers), avec ses outils d'administration (exposition
HTTPS, tableau de bord, supervision, journaux, GitOps, sécurité), puis y
convertir et déployer une application initialement prévue pour docker-compose.

Sujet : [`docs/kube-project.pdf`](kube-project.pdf). Consignes de
l'intervenant : [`docs/superpowers/PROJECT-NOTES.md`](superpowers/PROJECT-NOTES.md).
Schémas d'architecture : [`docs/ARCHITECTURE.md`](ARCHITECTURE.md).

**Jalons**

| Date | Jalon | État |
|---|---|---|
| 2026-09-21 | Follow-up #1 : cluster qui tourne + accès | ✅ satisfait |
| ~2026-12-15 | Follow-up #2 : 90 % du projet | 🔜 en cours |

## Contraintes qui structurent tout

- **Ports** : le security group (géré par l'école, non modifiable) n'ouvre
  que 80/443 depuis Internet. **Tailscale** (sur kube-1 uniquement) est le
  seul chemin pour SSH, l'API Kubernetes (6443) et Ansible depuis le poste de
  pilotage, le **PC fixe « mother »**. kube-2/kube-3 sont joints par rebond via
  kube-1.
- **Droits AWS limités** : session SSM de base seulement ; aucun droit sur
  l'API EFS → stockage EFS en provisioning **statique**.
- **Machines** : 3 × t4g.medium (2 vCPU arm64, ~3,7 Go de RAM chacune) →
  budget mémoire serré, tous les composants ont des requests/limits.
- **Arrêt nocturne** automatique des VMs : le cluster doit redémarrer seul
  (vérifié).

## Découpage en 5 sous-projets

| # | Sous-projet | État |
|---|---|---|
| 1 | Accès & bootstrap infra (Ansible, kubeadm, Calico) | ✅ terminé (2026-09-21) |
| 2 | Socle GitOps (exposition, HTTPS, dashboard, monitoring, logs, secrets, stockage) | 🟡 déployé, finitions en cours |
| 3 | Sécurité : OIDC (dex + Keycloak) sur tous les outils et l'API, ValidatingAdmissionPolicy | ⏳ à faire |
| 4 | Application : chart Helm, dépôt GitOps applicatif, base sur EFS, CronJob, registre privé, déploiement progressif | ⏳ à faire |
| 5 | Préparation de la soutenance | ⏳ à faire |

**Estimation globale** : environ **50 %** du projet une fois le sous-projet 2
terminé. Les sous-projets 3 et 4 portent l'essentiel des points restants
(l'OIDC est explicitement mis en avant par le sujet ; 2 des 4 démos
obligatoires nécessitent l'application).

## Sous-projet 2 en détail

Documents : spec
[`2026-10-02-gitops-foundation-design.md`](superpowers/specs/2026-10-02-gitops-foundation-design.md),
plan
[`2026-10-02-gitops-foundation-plan.md`](superpowers/plans/2026-10-02-gitops-foundation-plan.md).

### Principe

Ansible fait **un seul geste impératif** : préparer le cluster et installer
ArgoCD avec une application racine. Ensuite, **tout vient de Git**
(`infra/gitops/`) : ArgoCD déploie les composants par vagues (*sync waves*).
Chaque composant est une base kustomize réutilisable (charts Helm inclus),
instanciée pour notre cluster par un overlay. Un script `validate.sh` contrôle
hors ligne chaque composant (schémas Kubernetes 1.36, requests/limits, labels,
TLS des Ingress, versions fixées).

### Composants déployés (Kubernetes **1.36.7**)

| Vague | Composant | Version | Rôle |
|---|---|---|---|
| -2 | Sealed Secrets | chart 2.22.0 | Secrets chiffrés commitables dans Git |
| -2 | local-path-provisioner | v0.0.37 | Stockage local par défaut (Prometheus, Loki) |
| -2 | Driver EFS (nœud seul) | chart 4.6.0 | Stockage partagé EFS, mode statique, TLS |
| -1 | Traefik | chart 42.4.3 | Ingress, NodePort 80/443, HTTP→HTTPS |
| -1 / 0 | cert-manager + émetteurs | v1.21.3 | Certificats Let's Encrypt (staging puis prod) |
| 0 | ArgoCD (auto-géré) | chart 10.20.4 (v3.6.4) | Opérateur GitOps |
| 1 | Headlamp | 0.46.0 | Tableau de bord |
| 2 | kube-prometheus-stack | 94.4.0 | Prometheus, Grafana, Alertmanager → Discord |
| 3 | Loki + Grafana Alloy | 7.7.0 / 1.16.0 | Collecte et consultation des logs |

**Accès** (HTTPS) : `argocd.35-181-88-225.sslip.io`,
`headlamp.35-181-88-225.sslip.io`, `grafana.35-181-88-225.sslip.io`.
Prometheus, Alertmanager et Loki ne sont pas exposés publiquement.

### Vérifié en conditions réelles

- ✅ Cluster reconstruit à neuf en 1.36 par un seul `ansible-playbook` depuis mother
- ✅ Les 11 applications ArgoCD `Synced` + `Healthy`
- ✅ HTTPS : certificats émis (staging), redirection HTTP → HTTPS
- ✅ Connexion à ArgoCD, Headlamp et Grafana
- ✅ Secrets chiffrés (Sealed Secrets) déchiffrés dans le cluster
- ✅ Alertes reçues sur Discord
- ✅ Prometheus collecte tout le cluster (control plane compris), aucune alerte hors `Watchdog`
- ✅ Montage EFS testé (écriture depuis un pod, relecture depuis un autre nœud)
- ✅ Redémarrage automatique du cluster après l'arrêt nocturne

### En cours / reste à faire (tâche 17 du plan)

- 🔧 **Grafana sans sources de données** : correction en cours (chargement
  des sources par un conteneur d'initialisation).
- ⏳ Vérifier les logs dans Grafana (Loki)
- ⏳ Relancer le playbook : il ne doit plus rien changer (idempotence)
- ⏳ Tester la restauration de la clé Sealed Secrets
- ⏳ Passer Let's Encrypt en **production**
- ⏳ Reporter dans la spec, le plan et les README les corrections de la mise
  en service (ci-dessous), puis clore le sous-projet 2

### Leçons de la mise en service (2026-12-02/03)

| Problème rencontré | Correction |
|---|---|
| Kubernetes 1.31 hors support (aucun cert-manager maintenu ne le supporte) | Passage à **1.36**, cluster reconstruit |
| Redémarrer les 3 nœuds en même temps coupe l'accès aux workers (rebond via kube-1) | Redémarrer les workers d'abord, kube-1 ensuite |
| Calico prenait l'IP Tailscale de kube-1 → réseau inter-nœuds cassé | `IP_AUTODETECTION_METHOD=kubernetes-internal-ip` (rôle Ansible `calico`) |
| Notre label `part-of` écrasait celui d'ArgoCD → ArgoCD ne trouvait plus sa config | Label projet dédié : `kube-project/scope: infra` |
| Ingress sans adresse derrière un NodePort → ArgoCD bloqué en `Progressing` | Traefik publie l'IP publique de kube-1 dans les Ingress |
| Mémoire sous-estimée : ArgoCD controller (512 Mi), Grafana (256 Mi), sidecars (64 Mi) | Limites relevées sur mesure réelle (1 Gi, 512 Mi, 256 Mi) |
| Synchronisations ArgoCD accrochées à une ancienne version | Annuler l'opération (`/operation`) puis relire GitHub |
| Deux Grafana en parallèle saturaient le disque | Stratégie `Recreate` + sonde de vie plus patiente |

## Comment travailler sur le projet

- Dépôt de travail : `D:\Projet Kube` (branche de travail
  `feat/gitops-foundation`, fusionnée dans `main`).
- Copie WSL sur mother : `~/kube-project` (Ansible, kubectl, validations).
- Publication : `D:` → `git pull winrepo main` dans WSL →
  `git push origin main` vers GitHub, que lit ArgoCD.
- Le passage au dépôt Epitech se fera à la main (une seule variable :
  `gitops_repo_url` dans `infra/ansible/inventory/group_vars/all.yml`).
- Les secrets (clé SSH, clé Sealed Secrets, mots de passe, webhook Discord)
  sont hors Git, sauvegardés dans Proton.

## Prochaines étapes

1. Finir la tâche 17 et clore le sous-projet 2.
2. Sous-projet 3 (OIDC, admission policy) et sous-projet 4 (application) :
   ordre à décider, l'application débloquant 2 des 4 démos obligatoires.
3. Objectif : un maximum des deux avant le follow-up du ~15 décembre.
