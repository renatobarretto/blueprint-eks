#!/usr/bin/env bash
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TERRAFORM_DIR="${SCRIPT_DIR}/../terraform"
ENV="${1:-dev}"

cd "$TERRAFORM_DIR"
if [[ -f "environments/${ENV}/terraform.tfvars" ]]; then
  terraform destroy -var-file="environments/${ENV}/terraform.tfvars" -auto-approve
else
  terraform destroy -auto-approve
fi
