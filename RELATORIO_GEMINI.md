# Relatório para o Gemini – Blueprint EKS com Karpenter

**Data:** 22/02/2026  
**Objetivo:** Documentar o que foi feito, as bases das decisões e a **barreira atual** (problema de versão do Karpenter) para permitir que o Gemini analise o backup do projeto e apoie na solução.

---

## 1. Contexto do projeto

- **Stack:** EKS 1.34 na AWS, provisionado com Terraform.
- **Compute:** Karpenter como único provedor de nós (sem managed node group; `enable_managed_node_group = false`).
- **Karpenter:** Controller no **Fargate** (namespace `karpenter`); nós EC2 provisionados sob demanda via NodePool/EC2NodeClass.
- **Requisitos:** CoreDNS e Karpenter no Fargate; apenas esses dois no Fargate (não todo o `kube-system`); nós EC2 devem conseguir registrar no cluster (AL2023 + EKS Access Entries).

---

## 2. O que foi feito (resumo)

### 2.1 Compatibilidade Karpenter × Kubernetes 1.34

- **Problema:** Karpenter 1.2.1 não é compatível com K8s 1.34 (erro nos logs: `karpenter version is not compatible with K8s version 1.34`).
- **Base:** Documentação de compatibilidade e releases do karpenter-provider-aws (K8s 1.34 exige Karpenter ≥ 1.6).
- **Decisão:** Variável `karpenter_version` atualizada no Terraform de `1.2.1` para `1.6.6` e depois para **`1.9.0`** (última estável na época).
- **Onde:** `terraform/variables.tf` (default), `terraform/main.tf` (CRDs usando `v${var.karpenter_version}`).

### 2.2 Nós EC2 não registrando no cluster (AL2023 + Access Entries)

- **Problema:** NodeClaims em estado `Launched=True` mas `Registered=Unknown` (“Node not registered with cluster”); instâncias EC2 existiam mas não apareciam em `kubectl get nodes`.
- **Base:** Artigo [Fix Karpenter AL2023 Nodes Not Joining EKS 1.29+](https://blog.searchspot.ai/karpenter-al2023-eks-access-entries-node-not-joining/) e documentação EKS: com AL2023 e EKS 1.29+, o bootstrap usa `nodeadm` e exige os grupos **`system:bootstrappers`** e **`system:nodes`**. O Access Entry **EC2_LINUX** só concede `system:nodes`, então o bootstrap falha.
- **Decisão:** Inclusão da role IAM das nodes do Karpenter no **ConfigMap `aws-auth`** (em `kube-system`) com `username: system:node:{{EC2PrivateDNSName}}` e `groups: [system:bootstrappers, system:nodes]`, em conjunto com o Access Entry.
- **Onde:** Script no `null_resource.wait_for_nodes` em `terraform/main.tf` (cria/atualiza `aws-auth` com a role do módulo Karpenter; output `karpenter_node_role_arn` adicionado em `terraform/modules/karpenter/outputs.tf`).

### 2.3 Fargate: só CoreDNS e Karpenter; ordem de criação

- **Problema 1:** Fargate profile para todo o `kube-system` fazia todo o namespace ir para Fargate; desejo era apenas CoreDNS e Karpenter.
- **Decisão:** Remoção do profile `kube_system` (selector só `namespace = kube-system`). Mantidos dois profiles: **coredns** (selector `kube-system` + label `k8s-app=kube-dns`) e **karpenter** (selector `namespace = karpenter`).
- **Onde:** `terraform/modules/eks-cluster/main.tf`.

- **Problema 2:** Karpenter e CoreDNS precisavam subir no Fargate; Karpenter depende de DNS (CoreDNS) para funcionar.
- **Decisão:** Ordem de criação: (1) cluster + Fargate profiles; (2) add-ons **bootstrap** (só vpc-cni + coredns); (3) `wait_for_coredns_on_fargate` (patch CoreDNS, restart, wait); (4) Karpenter; (5) `wait_for_nodes`; (6) add-ons restantes (kube-proxy, ebs-csi, metrics-server).
- **Onde:** `terraform/main.tf`: `module.eks_addons_bootstrap`, `null_resource.wait_for_coredns_on_fargate`, `module.karpenter` com `depends_on` em `eks_addons_bootstrap` e `wait_for_coredns_on_fargate`; `module.eks_addons` só com add-ons restantes e `depends_on = [null_resource.wait_for_nodes]`.

### 2.4 Add-ons antes vs depois do Karpenter

- **Problema:** Add-ons entravam antes do Karpenter estar pronto, gerando pods pendentes e confusão.
- **Decisão:** Add-ons divididos em: **bootstrap** (vpc-cni + coredns) logo após o cluster; **restantes** (kube-proxy, ebs-csi, efs-csi, metrics-server) apenas após `wait_for_nodes` (Karpenter pronto + CRDs aplicados).
- **Onde:** Dois usos do módulo `eks-addons`: `eks_addons_bootstrap` (só vpc_cni e coredns) e `eks_addons` (resto, com `enable_vpc_cni` e `enable_coredns` em false).

### 2.5 Interruption queue (SQS + EventBridge)

- **Base:** Documentação Karpenter para AWS (interruption handling).
- **Decisão:** Fila SQS `{cluster}-interruption`, regras EventBridge (Spot, Rebalance, Instance State Change, Health); IAM do controller restrita ao ARN dessa fila; variável `local.interruption_queue_name_full` usada no Helm.
- **Onde:** `terraform/modules/karpenter/interruption_queue.tf`, `iam.tf`.

### 2.6 IAM e EKS Access Entry

- **Controller:** IRSA, políticas para EC2, SSM (AMI al2023), SQS, interruption; `ec2:DescribeInstanceTypeOfferings` e SSM para AMI.
- **Nodes:** Instance profile com role; role com políticas EKS worker (AmazonEKSWorkerNodePolicy, CNI, ECR, SSM); **EKS Access Entry** tipo `EC2_LINUX` para a role das nodes (além do aws-auth para bootstrap AL2023).
- **Onde:** `terraform/modules/karpenter/iam.tf`.

### 2.7 Security group e NodePool/EC2NodeClass

- **SG:** Tag `kubernetes.io/cluster/<cluster_name>: shared` no cluster security group para o EC2NodeClass resolver o SG.
- **NodePool/EC2NodeClass:** Template em `terraform/templates/karpenter-provisioners.yaml.tpl` (NodePool default + EC2NodeClass com `al2023@latest`, role, subnets por tag `kubernetes.io/role/internal-elb=1`, security groups por tag do cluster); aplicado via `null_resource.wait_for_nodes` (CRDs + `generated-karpenter-provisioners.yaml`).

### 2.8 Feature gates e panic no controller (1.9.0)

- **Problema:** Após upgrade Helm para 1.9.0, o controller entrava em panic: `parsing feature gates, invalid value of ReservedCapacity: , err: strconv.ParseBool: parsing "": invalid syntax`.
- **Base:** Issue [Default values.yaml have wrong StaticCapacity featureGate name](https://github.com/aws/karpenter-provider-aws/issues/8608) (v1.8.0): mismatch de nome no chart (PascalCase vs camelCase) deixava valor vazio; fix em v1.8.1. Para 1.9.0, mesmo tipo de problema com `ReservedCapacity`.
- **Decisão:** Definir **feature gates explicitamente** nos values do Helm, em **camelCase** conforme o `values.yaml` do chart v1.9.0: `reservedCapacity`, `staticCapacity`, `spotToSpotConsolidation`, `nodeRepair`, `nodeOverlay` (todos `false` exceto se quiser usar ODCR).
- **Onde:** `terraform/modules/karpenter/main.tf` → `settings.featureGates` com chaves em camelCase e valores booleanos.

---

## 3. Bases utilizadas nas decisões

| Decisão | Fonte / base |
|--------|----------------|
| Karpenter ≥ 1.6 para K8s 1.34 | Compatibilidade oficial karpenter-provider-aws; releases GitHub (v1.6.6, v1.9.0). |
| aws-auth com system:bootstrappers + system:nodes | Blog “Fix Karpenter AL2023 Nodes Not Joining EKS 1.29+”; documentação EKS Access Entries e nodeadm/AL2023. |
| Fargate só para coredns e karpenter | Requisito do usuário; documentação EKS Fargate (selectors por namespace/labels). |
| Ordem CoreDNS → Karpenter → add-ons restantes | Dependência lógica (DNS antes do controller); Terraform `depends_on`. |
| Feature gates em camelCase | `values.yaml` do chart v1.9.0 em aws/karpenter-provider-aws (featureGates: reservedCapacity, staticCapacity, etc.). |
| Interruption queue SQS + EventBridge | Documentação Karpenter – Interruption handling (AWS). |
| Tag do cluster SG para EC2NodeClass | Documentação Karpenter AWS – EC2NodeClass securityGroupSelectorTerms. |

---

## 4. Barreira atual (problema de versão)

- **Estado:** Cluster EKS 1.34; Terraform configurado para Karpenter **1.9.0** com feature gates explícitos em camelCase no módulo.
- **O que já ocorreu na prática:**
  1. Upgrade manual com Helm para 1.9.0 (`helm upgrade ... --version 1.9.0 --reuse-values`) fez o controller subir com imagem 1.9.x, mas em seguida **panic** por `ReservedCapacity` vazio (valor não chegando ao container).
  2. Ajuste no Terraform com `settings.featureGates` em camelCase foi feito; porém o namespace `karpenter` ficou em **Terminating** e foi forçado a terminar (remoção de finalizers). Ou seja, o Karpenter foi “perdido” no cluster e ainda **não foi reaplicado** com o Terraform após a correção das feature gates.
- **Dúvida central:** Será que o chart 1.9.0 do repositório **oci://public.ecr.aws/karpenter/karpenter** está passando as feature gates corretamente para o deployment (env ou args)? No `values.yaml` oficial do GitHub (v1.9.0) as chaves estão em camelCase; no entanto o panic indica que o controller recebe string vazia para `ReservedCapacity` (nome em PascalCase no código Go). Pode haver:
  - Bug no chart 1.9.0 (template não injeta `reservedCapacity` no env/args), ou
  - Formato esperado diferente (ex.: env `FEATURE_GATES=ReservedCapacity=false,...`) que o chart não está montando a partir de `settings.featureGates`.
- **Pedido ao Gemini:** Analisar o backup do projeto (em especial `terraform/modules/karpenter/main.tf`, template de provisioners, e qualquer outro trecho relevante) e:
  1. Confirmar ou corrigir a forma como as feature gates estão sendo passadas ao Karpenter 1.9.0 (Helm values vs env vs chart).
  2. Sugerir um caminho estável para ter Karpenter rodando no EKS 1.34 sem panic (seja fix no Terraform, seja versão alternativa do chart/controller até correção upstream).
  3. Se útil, sugerir um passo a passo para reimplantar o Karpenter a partir do Terraform atual (namespace + Helm + CRDs + aws-auth já tratado no `wait_for_nodes`).

---

## 5. Estrutura relevante do projeto (para análise)

```
blueprint-eks/
├── RELATORIO_GEMINI.md          # Este relatório
├── terraform/
│   ├── main.tf                  # Ordem de criação, null_resources, módulos
│   ├── variables.tf             # karpenter_version = "1.9.0", etc.
│   ├── templates/
│   │   └── karpenter-provisioners.yaml.tpl   # NodePool + EC2NodeClass
│   ├── generated-karpenter-provisioners.yaml # Gerado
│   └── modules/
│       ├── eks-cluster/         # Fargate profiles coredns + karpenter
│       ├── karpenter/           # Helm, IAM, interruption queue, featureGates
│       │   ├── main.tf          # helm_release + settings.featureGates (camelCase)
│       │   ├── iam.tf
│       │   ├── interruption_queue.tf
│       │   └── outputs.tf       # karpenter_node_role_arn
│       └── eks-addons/          # vpc-cni, coredns, kube-proxy, ebs-csi, metrics-server
├── helm/
│   └── karpenter-values.yaml    # (opcional; Terraform sobrescreve via values)
└── kubernetes/
    └── karpenter-config/        # provisioners, pod-templates (referência)
```

---

## 6. Comandos úteis para reprodução / debug

```bash
# Reaplicar só o módulo Karpenter (após correções)
cd terraform && terraform apply -target=module.karpenter[0].helm_release.karpenter

# Ver valores atuais do Helm
helm get values karpenter -n karpenter

# Logs do controller (se estiver rodando)
kubectl logs -n karpenter deployment/karpenter -c controller -f
```

---

**Fim do relatório.** O backup do projeto está no arquivo indicado na mensagem de conclusão (ex.: `blueprint-eks-backup-YYYYMMDD-HHMMSS.tar.gz`).
