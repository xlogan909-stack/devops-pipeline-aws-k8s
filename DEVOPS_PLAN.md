# DevOps CI/CD Pipeline Plan

**Status legend:** ⬜ Not started · 🟨 In progress · ✅ Done
**Last updated:** 2026-07-31 (Phase 2 complete: kubeadm cluster bootstrapped, all 3 nodes Ready)

## Goal
Build a production-ready CI/CD pipeline for the root app (frontend + backend/MySQL, see [CLAUDE.md](CLAUDE.md)) using:
- **Terraform** — provisions the infrastructure
- **Kubernetes (self-hosted, kubeadm on VMs)** — deploy target, replacing the current docker-compose-on-a-single-host setup
- **Jenkins** — CI/CD orchestration
- **SonarQube** — code quality / security gate

## Scope
- In scope: root React/Vite frontend, Express/MySQL backend (`backend/`)
- Out of scope: `project-2/` (separate nested repo/app with its own AWS S3 deploy — not covered by this plan)

## Current state (baseline, as of 2026-07-29)
- `Jenkinsfile` exists but only does: docker login → pull prebuilt images from Docker Hub → `docker compose up -d` → health check. No build/test stages, no code scanning, no Terraform, no Kubernetes.
- Deployment target today is Docker Compose on a single host (`mysql` + `backend` + `frontend` containers).
- No SonarQube integration yet.
- No Terraform/IaC in the repo yet.

## Target architecture
- Terraform provisions the VM(s)/network for a self-managed Kubernetes cluster (kubeadm), plus hosts for Jenkins and SonarQube (unless run in-cluster — see Open Decisions).
- Kubernetes becomes the deploy target for frontend/backend/mysql.
- Jenkins pipeline stages: checkout → install deps → lint/test → SonarQube scan (quality gate) → build & push Docker images → `terraform apply` (infra, if changed) → deploy to Kubernetes (manifests/Helm) → smoke/health check → rollback on failure.
  - **Design note (2026-08-01):** the `terraform apply` stage must be conditional on `terraform/` actually changing in that commit (Jenkins declarative `when { changeset "terraform/**" }` or equivalent), not run unconditionally on every build. Terraform is idempotent (a no-op apply is harmless), but running it every single app-code build still wastes pipeline time on an AWS state refresh for no reason, and infra changes deserve a different review/risk posture than routine app-code pushes. Skip this only if we decide later to split infra and app deploys into fully separate Jenkins pipelines.
- SonarQube analyzes frontend + backend code on every run; a failed quality gate blocks deployment.

## Open decisions
Pin these down before writing real Terraform/Kubernetes code — update this section as each is decided:
- [x] Where do the VMs come from? — **AWS EC2** (bare IaaS, no managed K8s service — matches self-hosted constraint). AWS CLI creds already configured locally (IAM user `yaseen`, account `573630261779`, default region `ap-south-1`).
- [x] Node topology — **1 control-plane + 2 workers** (chosen over single-node to actually exercise multi-node networking/etcd behavior, which is the point of self-hosting).
- [x] Node OS — **Ubuntu 22.04 LTS** (plan's own default, going with it since nothing else was specified)
- [x] CNI plugin — **Calico** (chosen over Flannel/Cilium — supports network policies, which is a real production skill worth learning; less complex than Cilium's eBPF approach)
- [x] Ingress controller + how traffic reaches the cluster — **ingress-nginx exposed via NodePort** (chosen over MetalLB — MetalLB's L2/ARP mode fights AWS VPC networking since we're on EC2, not true bare-metal; NodePort is simple and reliable here)
- [x] Persistent storage for MySQL on K8s — **local-path-provisioner** (simplest option; fine for a single MySQL instance on 3× t3.small nodes — NFS needs extra infra, Longhorn is too resource-heavy for 2GB RAM nodes). Trade-off accepted: MySQL data gets pinned to whichever node it's scheduled on.
- [x] Where Jenkins runs — **own dedicated EC2 VM** (via Terraform), not in-cluster. Reasoning: Jenkins deploys to/manages the k8s cluster, so keeping it outside that cluster avoids a chicken-and-egg failure mode (a bad cluster change taking down the tool meant to fix it).
- [x] Where SonarQube runs — **in-cluster** (opposite call from Jenkins, deliberately — SonarQube doesn't manage/deploy the cluster, so the chicken-and-egg risk doesn't apply; reuses existing k8s infra instead of a new VM, and doubles as practice for the Deployment+PVC+Service pattern needed for MySQL in Phase 5). Own Postgres via a separate in-cluster Deployment+PVC.
  - **Incident, 2026-08-03:** the flagged RAM risk materialized for real. SonarQube's actual RSS footprint (Elasticsearch process alone: ~757MB RSS against only a 512m JVM heap — ES/Lucene use large amounts of native/off-heap memory beyond the heap) pushed a `t3.small` (2GB) worker to near-zero free memory, and the node's kubelet stopped posting status (`NotReady`) — not just a scheduling failure, the **node itself** became unresponsive (SSH, kubectl exec, everything timed out). Recovery required a hard `stop`/`start` power-cycle (plain `reboot` wasn't enough — the guest OS was too wedged to process the ACPI signal).
  - Added `podAntiAffinity` (`topologyKey: kubernetes.io/hostname` against `app: postgres`) to keep SonarQube and Postgres off the same node — necessary but **not sufficient**: SonarQube alone (without Postgres co-located) still destabilized a `t3.small` node by itself within ~5 minutes of starting.
  - **Resolved:** topology changed from "2× `t3.small` workers" to "1× `t3.small` + 1× `c7i-flex.large` (~4GB) worker" — `variables.tf` got a new `large_worker_instance_type` var, `worker_count` default dropped 2→1, and a new standalone `aws_instance.worker_large` resource added in `main.tf` (old worker-2 destroyed by the `count` change; its stale `kubectl` node object had to be manually `kubectl delete node`d since Terraform doesn't know about in-cluster node registration). The new large node was joined fresh via `kubeadm token create --print-join-command` + `kubeadm join` (the original Phase-2 token had long since expired — tokens default to a 24h TTL).
  - Gotcha: `local-path-provisioner`'s PV gets a hard `nodeAffinity` pin to whichever node it was first provisioned on (`WaitForFirstConsumer`). Every time the underlying node was destroyed/replaced, the old PVC had to be deleted and recreated from scratch (`kubectl delete pvc` + reapply) so a fresh PV could bind to a node that actually still exists — reusing the same PVC against a dead node just produces "volume node affinity conflict" forever.
  - Bumped `sonarqube-deployment.yaml` resources to `requests: 2500Mi` / `limits: 3500Mi` to use the new node's headroom. Also had to open the NodePort range (`30000-32767`) in the `k8s_cluster` security group — it was never opened for admin access even back in Phase 2 for ingress-nginx, so this was a pre-existing gap, not new.
  - **Verified working:** SonarQube pod logs show "SonarQube is operational", reachable externally at `http://<control-plane-ip>:30612` (HTTP 200), on a stable node (3.7Gi total RAM, ~1.2Gi free at idle — healthy margin vs. the ~17Mi free that caused the original crash).
- [ ] Container registry (keep Docker Hub, or self-host one alongside everything else) — defaulting to **Docker Hub** (already in use, no reason to add self-hosted registry complexity yet); revisit only if a real need comes up.

## Phases

### Phase 1 — Terraform: base infrastructure 🟨
- [x] Decide VM provisioning target (see Open Decisions) — AWS EC2, 1 control-plane + 2 workers, Ubuntu 22.04
- [x] Terraform: provision control-plane + worker VM(s), networking, firewall rules — done via `terraform/` (providers: aws, tls, local, http). Security group restricts SSH to admin's current IP (auto-detected via `http` data source) instead of `0.0.0.0/0`; SSH key pair generated by Terraform (`tls_private_key` + `local_sensitive_file`, saved to `terraform/generated/`, gitignored).
  - Gotcha hit: IAM user `yaseen` had zero permissions by default (AWS deny-by-default) — `ec2:Describe*`/`RunInstances`/etc. had to be granted before `plan`/`apply` would work. Needed a more-privileged identity to attach the policy since `yaseen` couldn't even list its own attached policies.
- [ ] Terraform: provision a VM for Jenkins (or confirm in-cluster instead) — blocked on Open Decision below
- [ ] Terraform: provision a VM for SonarQube (or confirm in-cluster instead) — blocked on Open Decision below
- [x] Done when `terraform apply` produces reachable nodes (SSH works from Terraform output) — verified: control-plane `3.110.109.126`, workers `65.1.242.100` / `13.234.10.149`, all SSH-reachable with the generated key.
- Note: VMs were `terraform destroy`'d after verification to stop billing while idle — re-run `terraform apply` from `terraform/` before any hands-on Phase 2 work (IPs will change on re-create).

### Phase 2 — Kubernetes cluster bootstrap ✅
- [x] OS prep on all 3 nodes (swapoff, `overlay`/`br_netfilter` modules, sysctl bridge/ip_forward settings, containerd with `SystemdCgroup=true`, kubelet/kubeadm/kubectl v1.30.14 held via `apt-mark hold`)
- [x] `kubeadm init` on control plane (`--pod-network-cidr=192.168.0.0/16`), `kubeadm join` on both workers
  - Gotcha: `kubeadm join` token + CA cert hash from `kubeadm init` output must be saved immediately — default token expires in 24h.
  - Gotcha: after `kubeadm init`, node stays `NotReady` until a CNI is installed — expected, not an error.
- [x] Install CNI — **Calico** `v3.28.0` (`kubectl create -f .../calico.yaml`)
- [x] Install ingress controller — **ingress-nginx** `controller-v1.11.3`, **baremetal** manifest variant (defaults to `NodePort` — the "cloud" variant would leave the Service stuck `Pending` forever since there's no cloud LB controller on a self-hosted cluster)
- [x] Install storage provisioner — **local-path-provisioner** `v0.0.30`, set as default StorageClass via `kubectl patch storageclass local-path ...`
- [x] Done when `kubectl get nodes` shows all nodes `Ready` — verified: control-plane + 2 workers all `Ready`, `v1.30.14`
- **Paused 2026-07-31 → resumed 2026-08-01:** confirmed the stop/start approach works — `aws ec2 start-instances` on the 3 instance IDs brought the cluster back with zero data loss (all pods `Running`, nodes `Ready`, storage class intact). Instance IDs (control-plane `i-011aaddf71782ca12`, worker-1 `i-0c7f20e9a1ea02694`, worker-2 `i-0b75d9f22ba8e9938`) — same pattern for future pauses: `stop-instances` to pause, `start-instances` to resume, never `terraform destroy`/fresh `apply`.
  - Gotcha hit on resume: public IP changes on every stop/start (private IP doesn't), and our security group's SSH rule is a **static snapshot** of whatever IP the `http` data source saw at the last `terraform apply` — so after a stop/start, both the SSH target IP *and* the allowed SSH source IP can be stale. Fix each time: re-run `terraform apply` (re-detects current IP, patches the SG rule in place, no instance recreation) and re-fetch public IPs via `aws ec2 describe-instances`.
- **Paused again 2026-08-01 (mid-Phase-4):** all 4 instances stopped (control-plane `i-011aaddf71782ca12`, worker-1 `i-0c7f20e9a1ea02694`, worker-2 `i-0b75d9f22ba8e9938`, jenkins `i-02c2639579de2a0d5`) — same stop/start pattern now covers the Jenkins VM too. **To resume:** `aws ec2 start-instances --instance-ids i-011aaddf71782ca12 i-0c7f20e9a1ea02694 i-0b75d9f22ba8e9938 i-02c2639579de2a0d5`, then `terraform apply` (SG IP refresh, also patches `jenkins_sg` now), then re-fetch public IPs. In-progress work at pause time: `k8s/sonarqube/namespace.yaml` and `k8s/sonarqube/secret.yml` written (had bugs being fixed: `apiVersion`/`kind` capitalization) — Postgres and SonarQube manifests not started yet.

### Phase 3 — Jenkins 🟨
- [x] Terraform: dedicated Jenkins EC2 VM (`t3.small`; see Open Decisions for the own-VM-vs-in-cluster reasoning), own security group (`jenkins_sg`: SSH + port 8080 from admin IP only), plus a `k8s_cluster` SG ingress rule allowing port 6443 (kube-api) from `jenkins_sg` specifically (via `security_groups = [...]`, not a CIDR — SG-to-SG reference).
  - Gotcha: account has an AWS Free Tier usage restriction — `t3.medium` was rejected (`InvalidParameterCombination: ... not eligible for Free Tier`). Confirmed via `aws ec2 describe-instance-types --filters Name=free-tier-eligible,Values=true` that this account's free-tier list is `t3.micro`, `t3.small`, `t4g.micro`, `t4g.small`, `c7i-flex.large`, `m7i-flex.large` — went with `t3.small` to match. Note `t4g.*` is ARM (Graviton) — avoid for Jenkins since it'd build images with a different architecture than the (x86_64) k8s cluster.
  - Gotcha (costly one): a trailing space in the security group's `name` argument (`"jenkins security group "`) caused a **perpetual forced-replacement loop** — AWS silently trims trailing whitespace from SG names server-side, so every subsequent `plan` saw config (`"...group "`) vs. real state (`"...group"`) as different, and `name` is `ForceNew` for `aws_security_group`. Worse, the resulting destroy hung for 15+ minutes because `k8s_cluster`'s SG still referenced the old `jenkins_sg` by ID (AWS won't delete a security group that's still referenced by another SG's rule) — had to kill the hung `terraform` process, clear the stale `.terraform.tfstate.lock.info`, and fix the trailing space at the source. Lesson: never leave stray leading/trailing whitespace in AWS resource name arguments.
- [x] Install Jenkins itself on the new VM — Java 21 + Jenkins LTS via apt, `admin` user set up through the setup wizard
  - Gotcha: Jenkins' apt GPG signing key had rotated (`jenkins.io-2023.key` → `jenkins.io-2026.key`) — the older key URL from memory/training was stale and caused `NO_PUBKEY`/"not signed" apt errors. Always re-check upstream install docs live rather than trusting cached instructions for anything involving signing keys.
- [x] Install plugins — Docker Pipeline, Kubernetes CLI, SonarQube Scanner (via suggested-plugins + manual install)
- [x] Configure credentials — Docker Hub (`dockerhub-creds`, username/password) and kubeconfig (`k8s-kubeconfig`, secret file, pulled from control-plane's `/home/ubuntu/.kube/config` — uses the control-plane's *private* IP `172.31.20.188:6443`, reachable from Jenkins because of the `jenkins_sg` → `k8s_cluster` SG rule from Phase 3's Terraform work). SonarQube token still pending (Phase 4).
- [x] AWS/Terraform access for Jenkins — **IAM instance profile** attached to the Jenkins EC2 instance (`aws_iam_role` + `aws_iam_role_policy` scoped to the same EC2 actions our own IAM user needed, + `aws_iam_instance_profile`), instead of storing static AWS access keys in Jenkins credentials. Verified via `curl http://169.254.169.254/latest/meta-data/iam/security-credentials/` from the Jenkins VM returning the role name — no secrets stored anywhere.
  - Gotcha: two real bugs while writing this — `jsondecode` used instead of `jsonencode` for the trust policy (wrong direction: need HCL→JSON, not JSON→HCL), and `iam_instance_profile` accidentally nested inside the `tags = {}` block instead of as a top-level `aws_instance` argument (silently became a useless tag instead of actually attaching the profile).
  - Gotcha: creating IAM roles/policies needs its own separate IAM permissions (`iam:CreateRole`, `iam:PutRolePolicy`, `iam:CreateInstanceProfile`, `iam:PassRole`, etc.) — same "account has zero IAM permissions by default" pattern as Phase 1, needed another manual grant via the AWS root/admin account.
- [x] Install pipeline tooling on the Jenkins VM itself — Docker Engine (with `jenkins` user added to the `docker` group so pipeline steps can run `docker` without permission errors), Terraform CLI, `kubectl`. Skipped AWS CLI (not actually needed — Terraform talks to AWS via its own SDK, doesn't shell out to the `aws` binary; kept the install lean). Verified network connectivity Jenkins → k8s API server (`curl https://172.31.20.188:6443/version` succeeds from the Jenkins VM).
- [ ] Rewrite `Jenkinsfile` with real stages (build/test → scan → image build/push → terraform apply → k8s deploy → health check → rollback)
  - **Sequencing decision (2026-08-01):** deliberately paused this last item and doing Phase 4 (SonarQube) then Phase 5 (K8s app manifests) first, so every Jenkinsfile stage can be written real and working in one pass instead of shipping placeholder/TODO stages for things that don't exist yet. Come back here once both are done.
  - **Prerequisites completed 2026-08-04** (Phase 4/5 done, now unblocking this item for real):
    - Two more Terraform SG rules: `k8s_cluster` → allow `jenkins_sg` on SonarQube's NodePort `30612`; `jenkins_sg` → allow `k8s_cluster` on `8080` (SonarQube's webhook callback). Gotcha: adding both directions as *inline* `ingress` blocks created a dependency **cycle** between the two security groups — had to pull the second rule out into a standalone `aws_security_group_rule` resource instead (cross-referencing SGs in both directions can't both be inline).
    - Jenkins ↔ SonarQube wired up: SonarQube server added in `Manage Jenkins → System` (URL `http://172.31.20.188:30612` — control-plane's *private* IP + NodePort, using the `sonarqube-token` credential), and a webhook added in SonarQube (`Administration → Webhooks`, `http://172.31.20.99:8080/sonarqube-webhook/` — Jenkins's *private* IP, no secret set since this is intra-VPC-only traffic).
    - Root `Dockerfile` rewritten as a proper multi-stage production build (was dev-mode, `npm run dev`, port 5173 — wrong for k8s): stage 1 (`node:24.0.0-alpine AS builder`) runs `npm run build`, stage 2 (`nginx:alpine`) serves the resulting `dist/` on port 80. `VITE_API_URL` is a build `ARG` (promoted to `ENV` so Vite's build process can see it) defaulting to the relative path `/api` — works regardless of what IP/domain fronts the Ingress, since frontend and backend share one Ingress host. Built and run-tested on the Jenkins VM directly (`docker build` + `docker run` + `curl` → HTTP 200) before wiring into the pipeline.

### Phase 4 — SonarQube 🟨
- [x] Deploy SonarQube (+ its own Postgres) — in-cluster, `k8s/sonarqube/` manifests (namespace, Secret, Postgres Deployment+PVC+Service, SonarQube Deployment+PVC+Service). See Open Decisions + the "Incident, 2026-08-03" note above for the full story (node instability, worker resized to `c7i-flex.large`, podAntiAffinity, stale-PV gotcha). Verified reachable at `http://<control-plane-ip>:30612`, logs confirm "SonarQube is operational".
- [x] Log in, change default `admin`/`admin` password, generate a Global Analysis Token — done; stored as a Jenkins credential (`sonarqube-token`, Secret text kind), not wired into any pipeline yet.
- [ ] Configure quality gate rules — deferred; default "Sonar way" gate is active and fine for now, revisit only if we want custom thresholds.
- [ ] Wire SonarQube Scanner into `Jenkinsfile` for frontend + backend analysis — bundled into the final Jenkinsfile-writing session per the Phase 3 sequencing decision.
- [ ] Pipeline fails the build when the quality gate fails — same, bundled into the Jenkinsfile work.

### Phase 5 — Kubernetes manifests for the app ⬜
- [x] Deployment/Service manifests for frontend, backend, mysql (StatefulSet) — `k8s/app/` (namespace `todo-app`, `mysecret` Secret for `MYSQL_ROOT_PASSWORD`/`MYSQL_DATABASE`, MySQL as a StatefulSet + headless Service + `volumeClaimTemplates`-backed PVC, backend + frontend as plain Deployments + ClusterIP Services). Env var names cross-checked directly against `backend/index.js` and `docker-compose.yml` (`DB_HOST`/`DB_USER`/`DB_PASS`/`DB_NAME`) rather than guessed.
- [x] Externalize config/secrets (ConfigMap/Secret) instead of the current `.env` files — done via the `mysecret` Secret + `env`/`envFrom` wiring.
- [x] Ingress rule(s) to expose the frontend (and backend) — `app-ingress` (path-based: `/api` → backend:5000, `/` → frontend:80), first real use of the `ingress-nginx` installed back in Phase 2.
- [x] Validate manually via `kubectl apply` — done. MySQL StatefulSet confirmed working end-to-end (`mysql-0` `Running`, PVC auto-provisioned and bound). Ingress created successfully with an assigned address.
  - **Known limitation, deferred to Phase 3's Jenkinsfile work:** backend/frontend images (`yaseen1299/backend:latest`, `yaseen1299/frontend:latest`) are placeholders that don't exist on Docker Hub yet (`ImagePullBackOff` — "repository does not exist"), and the frontend's `VITE_API_URL` is a Vite **build-time** value baked into the JS bundle, not a runtime env var — so even once real images exist, the frontend image must be *rebuilt* with the correct ingress-based API URL. Both resolve naturally once the Jenkinsfile actually builds and pushes real images with the right build args.

### Phase 6 — End-to-end pipeline validation ⬜
- [ ] Full pipeline run: commit → Jenkins build → SonarQube gate → image push → Terraform (no-op if infra unchanged) → K8s deploy → health check
- [ ] Rollback tested (simulate a bad deploy, confirm recovery)
- [ ] Decommission the old docker-compose deployment path once the K8s path is proven stable

## Update protocol
When an item or phase is completed: check it off, flip the phase's status emoji, and bump **Last updated** above. If a decision gets made that later work depends on, add a one-line note under that phase (e.g. "chose Calico for CNI because...").
