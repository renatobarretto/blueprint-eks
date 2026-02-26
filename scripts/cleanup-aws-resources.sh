#!/usr/bin/env bash
# Remove da AWS todos os recursos criados pelo blueprint EKS (cluster, VPC, IAM, etc.)
# quando não há state do Terraform. Use para "começar do zero" sem conflitos.
# Uso: ./cleanup-aws-resources.sh [dev|staging|prod]

set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TERRAFORM_DIR="${SCRIPT_DIR}/../terraform"
ENV="${1:-dev}"
REGION="${AWS_REGION:-us-east-1}"

# Carrega project_name e environment do tfvars (parse portável para macOS e Linux)
TFVARS="${TERRAFORM_DIR}/environments/${ENV}/terraform.tfvars"
if [[ -f "$TFVARS" ]]; then
  PROJECT_NAME=$(awk -F'"' '/^[[:space:]]*project_name[[:space:]]*=/ { print $2 }' "$TFVARS" | head -1)
  ENVIRONMENT=$(awk -F'"' '/^[[:space:]]*environment[[:space:]]*=/ { print $2 }' "$TFVARS" | head -1)
fi
PROJECT_NAME="${PROJECT_NAME:-eks-blueprint}"
ENVIRONMENT="${ENVIRONMENT:-$ENV}"

CLUSTER_NAME="${PROJECT_NAME}-${ENVIRONMENT}"
PREFIX="${CLUSTER_NAME}"
echo "=== Limpando recursos AWS: prefixo ${PREFIX}, região ${REGION} ==="
read -r -p "Isso vai APAGAR cluster EKS, VPC e recursos relacionados. Continuar? [y/N] " resp
if [[ "${resp:-n}" != "y" && "${resp:-n}" != "Y" ]]; then
  echo "Abortado."
  exit 1
fi

# 0) VPC ID e OIDC antes de apagar o cluster
VPC_ID=""
if aws eks describe-cluster --name "$CLUSTER_NAME" --region "$REGION" &>/dev/null; then
  VPC_ID=$(aws eks describe-cluster --name "$CLUSTER_NAME" --region "$REGION" --query 'cluster.resourcesVpcConfig.vpcId' --output text 2>/dev/null || true)
  OIDC_ISSUER=$(aws eks describe-cluster --name "$CLUSTER_NAME" --region "$REGION" --query 'cluster.identity.oidc.issuer' --output text 2>/dev/null | sed 's|https://||')
  if [[ -n "$OIDC_ISSUER" && "$OIDC_ISSUER" != "None" ]]; then
    OIDC_ARN=$(aws iam list-open-id-connect-providers --query "OpenIDConnectProviderList[?contains(Arn, '${OIDC_ISSUER}')].Arn" --output text)
    if [[ -n "$OIDC_ARN" ]]; then
      echo "Removendo OIDC provider..."
      aws iam delete-open-id-connect-provider --open-id-connect-provider-arn "$OIDC_ARN" 2>/dev/null || true
    fi
  fi
fi

# 1) EKS Cluster (demora vários minutos)
if aws eks describe-cluster --name "$CLUSTER_NAME" --region "$REGION" &>/dev/null; then
  echo "Deletando cluster EKS ${CLUSTER_NAME}..."
  aws eks delete-cluster --name "$CLUSTER_NAME" --region "$REGION" || true
  echo "Aguardando cluster ser removido (até ~15 min)..."
  aws eks wait cluster-deleted --name "$CLUSTER_NAME" --region "$REGION" || true
else
  echo "Cluster ${CLUSTER_NAME} não encontrado ou já removido."
fi

# Se não obteve VPC do cluster, tenta por tag
if [[ -z "$VPC_ID" || "$VPC_ID" == "None" ]]; then
  VPC_ID=$(aws ec2 describe-vpcs --region "$REGION" --filters "Name=tag:Name,Values=${PREFIX}-vpc" --query 'Vpcs[0].VpcId' --output text 2>/dev/null || true)
fi
if [[ -z "$VPC_ID" || "$VPC_ID" == "None" ]]; then
  VPC_ID=$(aws ec2 describe-vpcs --region "$REGION" --filters "Name=tag:kubernetes.io/cluster/${CLUSTER_NAME},Values=shared" --query 'Vpcs[0].VpcId' --output text 2>/dev/null || true)
fi

# 2) NAT Gateways e EIPs (para liberar a VPC)
if [[ -n "$VPC_ID" && "$VPC_ID" != "None" ]]; then
  for nat in $(aws ec2 describe-nat-gateways --region "$REGION" --filter "Name=vpc-id,Values=$VPC_ID" "Name=state,Values=available,pending" --query 'NatGateways[*].NatGatewayId' --output text); do
    echo "Deletando NAT Gateway $nat..."
    aws ec2 delete-nat-gateway --nat-gateway-id "$nat" --region "$REGION" || true
  done
  echo "Aguardando NAT Gateways serem removidos..."
  for nat in $(aws ec2 describe-nat-gateways --region "$REGION" --filter "Name=vpc-id,Values=$VPC_ID" --query 'NatGateways[*].NatGatewayId' --output text); do
    aws ec2 wait nat-gateway-deleted --nat-gateway-ids "$nat" --region "$REGION" 2>/dev/null || true
  done
  for alloc in $(aws ec2 describe-addresses --region "$REGION" --filters "Name=domain,Values=vpc" --query "Addresses[?AssociationId==null].AllocationId" --output text); do
    aws ec2 release-address --allocation-id "$alloc" --region "$REGION" 2>/dev/null || true
  done
fi

# 3) Subnets, Route Tables, IGW, Security Groups, VPC (por VPC_ID)
if [[ -n "$VPC_ID" && "$VPC_ID" != "None" ]]; then
  echo "Removendo subnets, route tables, IGW e VPC ${VPC_ID}..."
  for subnet in $(aws ec2 describe-subnets --region "$REGION" --filters "Name=vpc-id,Values=$VPC_ID" --query 'Subnets[*].SubnetId' --output text); do
    aws ec2 delete-subnet --subnet-id "$subnet" --region "$REGION" 2>/dev/null || true
  done
  for rtb in $(aws ec2 describe-route-tables --region "$REGION" --filters "Name=vpc-id,Values=$VPC_ID" --query 'RouteTables[?Associations[0].Main!=`true`].RouteTableId' --output text); do
    aws ec2 delete-route-table --route-table-id "$rtb" --region "$REGION" 2>/dev/null || true
  done
  igw=$(aws ec2 describe-internet-gateways --region "$REGION" --filters "Name=attachment.vpc-id,Values=$VPC_ID" --query 'InternetGateways[0].InternetGatewayId' --output text)
  if [[ -n "$igw" && "$igw" != "None" ]]; then
    aws ec2 detach-internet-gateway --internet-gateway-id "$igw" --vpc-id "$VPC_ID" --region "$REGION" || true
    aws ec2 delete-internet-gateway --internet-gateway-id "$igw" --region "$REGION" || true
  fi
  for sg in $(aws ec2 describe-security-groups --region "$REGION" --filters "Name=vpc-id,Values=$VPC_ID" --query 'SecurityGroups[?GroupName!=`default`].GroupId' --output text); do
    aws ec2 delete-security-group --group-id "$sg" --region "$REGION" 2>/dev/null || true
  done
  # Desassociar CIDRs secundários (ex.: 10.147.0.0/16) antes de deletar a VPC
  for assoc in $(aws ec2 describe-vpcs --vpc-ids "$VPC_ID" --region "$REGION" --query 'Vpcs[0].CidrBlockAssociationSet[?CidrBlock!=`10.0.0.0/16`].AssociationId' --output text 2>/dev/null); do
    [[ -n "$assoc" && "$assoc" != "None" ]] && aws ec2 disassociate-vpc-cidr-block --association-id "$assoc" --region "$REGION" 2>/dev/null || true
  done
  aws ec2 delete-vpc --vpc-id "$VPC_ID" --region "$REGION" || true
fi

# 4) Secondary CIDR / VPC associations (por tag)
for assoc in $(aws ec2 describe-vpc-cidr-block-associations --region "$REGION" --filters "Name=association-state,Values=associated" --query 'VpcCidrBlockAssociationSet[*].VpcCidrBlockAssociationId' --output text 2>/dev/null); do
  vpc_id_assoc=$(aws ec2 describe-vpc-attribute --vpc-id "$(aws ec2 describe-vpc-cidr-block-associations --association-ids "$assoc" --region "$REGION" --query 'VpcCidrBlockAssociationSet[0].VpcId' --output text 2>/dev/null)" 2>/dev/null || true)
  # Só desassociar se for da nossa VPC (já deletada) ou por tag; por simplicidade tentamos desassociar apenas os que falham não atrapalham
  true
done

# 5) CloudWatch Log Group (flow logs)
aws logs delete-log-group --log-group-name "/aws/vpc/${PREFIX}-flow-logs" --region "$REGION" 2>/dev/null || true

# 6) IAM: instance profiles e roles (prefixo do cluster)
for profile in $(aws iam list-instance-profiles --query "InstanceProfiles[?contains(InstanceProfileName, '${CLUSTER_NAME}')].InstanceProfileName" --output text); do
  for role in $(aws iam get-instance-profile --instance-profile-name "$profile" --query 'InstanceProfile.Roles[*].RoleName' --output text); do
    aws iam remove-role-from-instance-profile --instance-profile-name "$profile" --role-name "$role" 2>/dev/null || true
  done
  aws iam delete-instance-profile --instance-profile-name "$profile" 2>/dev/null || true
done

ROLES=(
  "${CLUSTER_NAME}-karpenter-node"
  "${CLUSTER_NAME}-karpenter-controller"
  "${CLUSTER_NAME}-gateway-api-controller"
  "${CLUSTER_NAME}-ebs-csi-driver"
  "${CLUSTER_NAME}-eks-auto-mode-node"
  "${CLUSTER_NAME}-eks-node-group"
  "${CLUSTER_NAME}-eks-fargate-pod-execution"
  "${CLUSTER_NAME}-eks-cluster-role"
  "${PREFIX}-vpc-flow-logs-role"
)

for role in "${ROLES[@]}"; do
  if aws iam get-role --role-name "$role" &>/dev/null; then
    echo "Removendo IAM role $role..."
    for pol in $(aws iam list-attached-role-policies --role-name "$role" --query 'AttachedPolicies[*].PolicyArn' --output text); do
      aws iam detach-role-policy --role-name "$role" --policy-arn "$pol" 2>/dev/null || true
    done
    for pol in $(aws iam list-role-policies --role-name "$role" --query 'PolicyNames[*]' --output text); do
      aws iam delete-role-policy --role-name "$role" --policy-name "$pol" 2>/dev/null || true
    done
    aws iam delete-role --role-name "$role" 2>/dev/null || true
  fi
done

# 7) KMS keys (alias e key)
for alias in "alias/${PREFIX}-eks" "alias/${PREFIX}-ebs"; do
  key_id=$(aws kms describe-key --key-id "$alias" --query 'KeyMetadata.KeyId' --output text 2>/dev/null || true)
  if [[ -n "$key_id" && "$key_id" != "None" ]]; then
    aws kms schedule-key-deletion --key-id "$key_id" --pending-window-in-days 7 2>/dev/null || true
  fi
  aws kms delete-alias --alias-name "$alias" 2>/dev/null || true
done

echo "=== Limpeza concluída. Recursos com prefixo ${PREFIX} foram removidos (ou não existiam). ==="
echo "Agora você pode rodar terraform apply do zero (com state vazio ou novo)."
