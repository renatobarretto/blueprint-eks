# Blueprint EKS com Terraform

Blueprint modular para provisionar um cluster EKS na AWS com rede avançada, **EKS Auto Mode** ou Karpenter (auto-scaling), ArgoCD (GitOps), Gateway API e integração com IAM Identity Center.

## Especificações

- **Região:** us-east-1
- **Kubernetes:** 1.34
- **Terraform:** >= 1.5, AWS Provider >= 5.0
- **Rede:** VPC 10.0.0.0/16, 3 subnets públicas e 3 privadas, NAT por AZ, rede secundária 10.147.0.0/16 opcional
- **EKS:** Endpoint público e privado, logging CloudWatch, IRSA, KMS para etcd
- **Compute:** **EKS Auto Mode** (padrão em dev) — AWS gerencia compute, storage e load balancing; ou **Karpenter** (Fargate + provisionamento de nodes) com `enable_karpenter = true` e `enable_eks_auto_mode = false`
- **Ordem de deploy:** Control plane → (Fargate + Karpenter se habilitado) ou Auto Mode → add-ons → ArgoCD, Gateway API
- **Storage:** EBS gp3 100GB, 3000 IOPS, 125 MB/s, criptografia KMS
- **Componentes:** ArgoCD, Gateway API (ALB), add-ons (vpc-cni, coredns, kube-proxy, ebs-csi, metrics-server)

## Estrutura

```
eks-blueprint/
├── README.md
├── terraform/
│   ├── main.tf, variables.tf, outputs.tf, versions.tf, providers.tf
│   ├── terraform.tfvars.example
│   ├── modules/
│   │   ├── vpc/
│   │   ├── secondary-network/
│   │   ├── eks-cluster/
│   │   ├── eks-addons/
│   │   ├── karpenter/
│   │   ├── argocd/
│   │   ├── gateway-api/
│   │   └── iam-identity-center/
│   └── environments/
│       ├── dev/
│       ├── staging/
│       └── prod/
├── helm/
│   ├── argocd-values.yaml
│   ├── karpenter-values.yaml
│   └── gateway-api-values.yaml
├── kubernetes/
│   ├── argocd-config/
│   └── karpenter-config/
└── scripts/
    ├── init.sh
    ├── deploy.sh
    ├── destroy.sh
    └── validate.sh
```

## Autenticação

A autenticação **não fica no código Terraform**. Ela vem do ambiente onde o Terraform roda:

- **Provider AWS:** usa as credenciais AWS do ambiente (variáveis `AWS_ACCESS_KEY_ID` / `AWS_SECRET_ACCESS_KEY` / `AWS_SESSION_TOKEN` ou perfil configurado).
- **Providers Kubernetes e Helm:** não armazenam senha; na hora do `plan`/`apply` eles executam `aws eks get-token`, que usa as **mesmas** credenciais AWS para obter o token do cluster. Ou seja: quem autentica é o ambiente (local ou CI).

No **GitHub Actions**, configure as credenciais AWS no workflow (antes de rodar Terraform), por exemplo com OIDC (recomendado) ou com segredos. O runner passa a ter credenciais AWS e o Terraform usa `aws eks get-token` (no provider Kubernetes/Helm) com essas credenciais. Veja o exemplo em `.github/workflows/terraform.yml`.

## Pré-requisitos

- Terraform >= 1.5
- AWS CLI configurado (credenciais com permissão na conta)
- kubectl >= 1.34
- Helm >= 3.12
- Conta AWS 684120556098 (ou ajuste `aws_account_id` e `ebs_kms_key_id`)

## Uso

### 1. Inicializar

```bash
cd terraform
terraform init
```

### 2. Variáveis

Copie o exemplo e ajuste:

```bash
cp terraform.tfvars.example terraform.tfvars
# Edite terraform.tfvars (região, conta, KMS key, etc.)
```

Ou use um ambiente:

```bash
terraform plan -var-file=environments/dev/terraform.tfvars -out=tfplan
```

### 3. IAM Identity Center (opcional)

Para acesso ao cluster via SSO, obtenha o ARN da role IAM criada pelo IAM Identity Center na conta:

```bash
aws iam list-roles --query 'Roles[?starts_with(RoleName, `AWSReservedSSO`)].Arn' --output text
```

Defina `sso_principal_arn` em `terraform.tfvars` (ou no tfvars do ambiente) com esse ARN e `enable_iam_identity_center = true`.

### 4. Deploy (sem intervenção)

Para subir a stack do zero sem prompts (ideal para CI ou script):

```bash
./scripts/init.sh
./scripts/deploy.sh dev
```

O script não pede confirmação quando não há TTY (ex.: GitHub Actions). Com state local, use sempre a mesma pasta; para rodar de qualquer lugar, configure backend S3 em `environments/<env>/backend.tf`.

### 5. Destroy e apply do zero (sem intervenção)

O blueprint foi pensado para subir **inteiramente por Terraform**, sem passos manuais (CoreDNS no Fargate, VPC CNI custom networking, IRSA do aws-node, ENIConfigs, etc.).

Para destruir e recriar tudo:

```bash
./scripts/destroy.sh dev
# Aguarde o destroy terminar (alguns minutos).
./scripts/deploy.sh dev
```

Um único `deploy.sh` faz: criar VPC/EKS, add-ons, esperar CoreDNS no Fargate (com patch de toleration), Karpenter, esperar nós/NodePool, add-ons restantes, ArgoCD e Gateway API. Os primeiros nós EC2 são provisionados pelo Karpenter quando há pods pendentes; pode levar alguns minutos até todos os pods ficarem Ready.

### 6. Configurar kubectl

```bash
aws eks update-kubeconfig --region us-east-1 --name eks-blueprint-dev
```

(Nome do cluster = `{project_name}-{environment}`.)

### 7. Verificar

```bash
kubectl get nodes
kubectl get pods -A
```

**EKS Auto Mode:** o cluster começa com **0 nós**. Nós só são criados quando há **pods pendentes** (ex.: CoreDNS, add-ons ou workloads). Para checar o estado do NodeClass e dos NodePools:

```bash
kubectl get nodeclass default -o wide
kubectl get nodepool general-purpose system -o wide
kubectl get nodeclaims
kubectl get events --sort-by='.lastTimestamp'
```

Se o NodeClass estiver `Ready` e ainda não houver nós, aplique um deploy de teste para forçar o provisionamento:

```bash
kubectl apply -f kubernetes/samples/test-deployment.yaml
# Aguarde 1–3 min e verifique: kubectl get nodes
```

## Outputs

- **VPC:** `vpc_id`, `public_subnet_ids`, `private_subnet_ids`, `nat_gateway_ips`
- **EKS:** `cluster_name`, `cluster_arn`, `cluster_endpoint`, `cluster_security_group_id`, `cluster_iam_role_arn`
- **Karpenter:** `karpenter_namespace`, `karpenter_irsa_arn`
- **ArgoCD:** `argocd_endpoint`, `argocd_admin_username`, `argocd_namespace`
- **Gateway API:** `gateway_api_controller_role_arn`, `gateway_api_namespace`
- **Rede secundária:** `secondary_vpc_cidr_association_id`, `secondary_route_table_id`
- **IAM Identity Center:** `eks_access_entry_arn`, `rbac_cluster_role_binding_name`

## Notas

1. **Fargate (Karpenter):** Com `karpenter_on_fargate = true`, só **dois** Fargate profiles são criados: um para o namespace do **Karpenter** e outro só para o **CoreDNS** (selector `kube-system` + label `k8s-app=kube-dns`). O restante do `kube-system` não roda no Fargate. O deploy reinicia os pods do CoreDNS e do Karpenter após configurar o cluster para que eles subam no Fargate; se ainda ficarem Pending, confira os profiles no console EKS e os eventos: `kubectl get events -A --sort-by='.lastTimestamp'`.

2. **EKS 1.34:** Confirme na documentação AWS que a versão 1.34 está disponível na região; se não, altere `cluster_version` em `variables.tf` / tfvars.
2. **KMS EBS:** A chave informada deve permitir uso pelo serviço EC2 (key policy).
3. **Fargate:** O controller do Karpenter roda em Fargate; o Fargate profile para o namespace `karpenter` é criado no módulo `eks-cluster`.
4. **Estado (state):** O Terraform guarda o estado em `terraform/terraform.tfstate` (local). **Sempre rode `terraform` e os scripts a partir do mesmo diretório do projeto** onde esse arquivo existe; se rodar de outro lugar (backup, cópia), não haverá state e o Terraform tentará criar tudo de novo. Para não depender da pasta, use backend S3 + DynamoDB (exemplos em `environments/*/backend.tf`).
5. **Gateway API CRDs:** Instalados via `kubectl apply` no módulo (requer `kubectl` e kubeconfig configurado no apply).

## Referências

- [AWS EKS Best Practices](https://aws.github.io/aws-eks-best-practices/)
- [Terraform AWS Provider](https://registry.terraform.io/providers/hashicorp/aws/latest/docs)
- [Karpenter](https://karpenter.sh/)
- [ArgoCD](https://argo-cd.readthedocs.io/)
- [Kubernetes Gateway API](https://gateway-api.sigs.k8s.io/)
# blueprint-eks
# blueprint-eks
