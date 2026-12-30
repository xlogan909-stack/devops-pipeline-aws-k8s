# Self-hosted CI/CD pipeline on AWS: Terraform · Kubernetes · Jenkins · SonarQube

This is a full CI/CD pipeline that I built from scratch, without any managed Kubernetes service. Terraform provisions EC2 machines, I bootstrapped Kubernetes with `kubeadm` myself, and Jenkins builds, scans, pushes and deploys a 3-tier app (React + Express + MySQL) on every commit. If a deploy fails, it rolls back.

The app itself is a simple todo app. The point of the project is the pipeline and the infrastructure underneath it.

## Architecture

```mermaid
flowchart LR
    Dev[git push] --> J

    subgraph AWS["AWS (ap-south-1)"]
        J["Jenkins<br/>own EC2 VM<br/>IAM instance profile"]
        subgraph K8s["Kubernetes cluster (kubeadm)<br/>1 control plane + workers · Calico CNI"]
            S[SonarQube + Postgres]
            ING[ingress-nginx<br/>NodePort]
            FE[frontend<br/>React]
            BE[backend<br/>Express]
            DB[(MySQL<br/>StatefulSet + PVC)]
        end
        TF[(S3 bucket<br/>Terraform state)]
    end

    J -- "1. lint" --> J
    J -- "2. scan + quality gate" --> S
    J -- "3. build & push images" --> DH[Docker Hub]
    J -- "4. terraform apply<br/>(only if *.tf changed)" --> TF
    J -- "5. kubectl apply / set image" --> K8s
    ING -- "/" --> FE
    ING -- "/api" --> BE
    BE --> DB
```

## Pipeline (`Jenkinsfile`)

1. **Checkout → install → lint.**
2. **SonarQube scan and quality gate.** If the gate fails, the build stops before anything is deployed. I tested this with a real failing gate.
3. **Build and push** frontend and backend images to Docker Hub, tagged with the Jenkins build number.
4. **`terraform apply` only when the infrastructure changed**, using `when { changeset "**/*.tf" }`. App-only commits skip the AWS state refresh.
5. **Deploy to Kubernetes** with `kubectl apply` and `kubectl set image`.
6. **Health check.** Waits for `kubectl rollout status` and then runs `curl` against the app.
7. **On failure:** `kubectl rollout undo` for both deployments.

## Infrastructure

**Terraform (`terraform/`)**

- EC2 machines: a Kubernetes control plane and workers on Ubuntu 22.04, plus a separate VM for Jenkins.
- Security groups that allow SSH and the admin UI only from my IP.
- A generated SSH key pair.
- An IAM role and instance profile for Jenkins, so it runs Terraform without static AWS keys.
- Remote state in an S3 bucket, so that my laptop and Jenkins share one state.

**Kubernetes (`k8s/`)**

- The cluster was bootstrapped by hand with `kubeadm` (v1.30), using **Calico** for networking, **ingress-nginx** on NodePort and **local-path-provisioner** for storage.
- The app runs in the `todo-app` namespace:
  - frontend and backend Deployments and Services
  - MySQL as a StatefulSet with a PVC
  - path-based Ingress (`/` goes to the frontend, `/api` to the backend)
  - secrets kept in a Kubernetes Secret, not in `.env` files
- SonarQube runs inside the cluster, with its own Postgres.

## Design decisions

- **Self-managed Kubernetes instead of EKS.** Doing it myself showed me what managed services hide: kubeadm, CNI, ingress and storage classes.
- **Jenkins outside the cluster, SonarQube inside.** Jenkins deploys to the cluster, so it shouldn't live in it. If the cluster breaks, the tool that fixes it still works. SonarQube has no such problem.
- **ingress-nginx on NodePort instead of MetalLB.** MetalLB's L2/ARP mode doesn't work on an AWS VPC.
- **Calico instead of Flannel**, because Calico supports network policies.
- **Remote Terraform state in S3.** Without it, Jenkins and my laptop each had their own state and disagreed about what exists.

## What I learned (the hard parts)

- **IAM is deny-by-default.** Jenkins' role kept failing on one more `Describe*` permission after another. In the end I attached `ReadOnlyAccess` and kept a small custom policy for writes. The commit history shows the whole hunt.
- **Health checks inside AWS** must use the control plane's _private_ IP, because the Jenkins VM can't reach its public NodePort.
- A quality gate that "passes" because of a status **case mismatch** (`OK` vs `ok`) is a silent bug. I fixed it and then proved it by making the gate fail for real.

## Status

- ✅ Terraform base infrastructure
- ✅ Kubernetes bootstrap (kubeadm, Calico, ingress-nginx, storage)
- ✅ Jenkins on its own VM, with the full pipeline running green
- ✅ SonarQube in-cluster, with a quality gate that blocks deploys
- ✅ App manifests (StatefulSet, Ingress, Secret)
- ⬜ Next: test the rollback on purpose with a bad deploy

The step-by-step plan, decisions and gotchas are in [`DEVOPS_PLAN.md`](DEVOPS_PLAN.md).

## Repo layout

```
terraform/      EC2, security groups, IAM, S3 backend
k8s/app/        todo app: Deployments, Services, StatefulSet, Ingress
k8s/sonarqube/  SonarQube + Postgres
Jenkinsfile     the pipeline
backend/        Express + MySQL API
src/            React frontend
```

## Run the app locally

```bash
docker compose up -d    # frontend + backend + MySQL
```
