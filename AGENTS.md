# AGENTS.md

## Cursor Cloud specific instructions

Este repositório é um **blueprint Terraform** para EKS (não há app web/`docker-compose`). O “runtime” local é Terraform + CLI tools; deploy real exige AWS.

### Ferramentas esperadas no ambiente

- Terraform `>= 1.5` (CI usa 1.5.x)
- AWS CLI v2
- kubectl
- Helm `>= 3.12`

### Comandos úteis (fonte: `README.md` e `scripts/`)

- Init providers: `./scripts/init.sh` (ou `cd terraform && terraform init -input=false`)
- Validar: `cd terraform && terraform validate`
- Formatar/checar: `./scripts/validate.sh` — **atenção:** `terraform fmt -recursive -check` pode falhar só por alinhamento de espaços; a config ainda pode ser válida (`terraform validate` OK)
- Deploy/destroy (precisa AWS): `./scripts/deploy.sh <env>`, `./scripts/destroy.sh <env>`
- Variáveis: copiar `terraform/terraform.tfvars.example` → `terraform.tfvars` (gitignored). O CI referencia `environments/dev/terraform.tfvars`, que **não** vem no repo por padrão

### Gotchas

- **Sem credenciais AWS** não dá para `terraform plan`/`apply` nem `aws eks get-token` (providers Kubernetes/Helm). Validação local (`init` + `validate` + sintaxe de scripts/manifests) é o fluxo padrão sem conta.
- State local fica em `terraform/terraform.tfstate`. Rode Terraform sempre a partir de `terraform/` (ou dos scripts na raiz) para não criar state “fantasma”.
- `terraform init -upgrade` pode alterar `.terraform.lock.hcl`; preferir `terraform init -input=false` no refresh automático.
- Não há serviços locais para subir (sem Kind/minikube no fluxo oficial). Kind não exercita IRSA/Fargate/Karpenter/ALB deste blueprint.
- `kubectl apply --dry-run=client` sem kubeconfig/cluster pode falhar ao falar com `localhost:8080`; para checar YAML localmente, parseie o manifesto ou use `--validate=false` com cuidado.

### Escopo de teste sem AWS

| Check | Comando |
|-------|---------|
| Init | `./scripts/init.sh` |
| Validate | `cd terraform && terraform validate` |
| Scripts | `bash -n scripts/*.sh` |
| Helm values | `helm template ... -f helm/argocd-values.yaml` |
| Manifests | parse YAML em `kubernetes/` |
