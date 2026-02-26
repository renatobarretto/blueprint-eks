#!/usr/bin/env bash
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TERRAFORM_DIR="${SCRIPT_DIR}/../terraform"
ENV="${1:-dev}"

cd "$TERRAFORM_DIR"

# Sem state: só avisa; em CI ou sem TTY não pede confirmação (segue para criar do zero).
if [[ ! -f terraform.tfstate ]]; then
  echo "AVISO: terraform.tfstate não encontrado. Terraform vai criar todos os recursos."
  if [[ -t 0 ]] && [[ -z "${CI:-}" ]]; then
    read -r -p "Continuar? [y/N] " resp
    if [[ "${resp:-n}" != "y" && "${resp:-n}" != "Y" ]]; then
      echo "Abortado."
      exit 1
    fi
  fi
fi

VAR_FILE_ARG=""
[[ -f "environments/${ENV}/terraform.tfvars" ]] && VAR_FILE_ARG="-var-file=environments/${ENV}/terraform.tfvars"

terraform plan -input=false $VAR_FILE_ARG -out=tfplan
terraform apply -input=false -auto-approve tfplan

echo "Deploy complete. Configure kubectl: aws eks update-kubeconfig --region us-east-1 --name eks-blueprint-${ENV}"
