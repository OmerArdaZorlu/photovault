#!/usr/bin/env bash
#
# Points both stacks at the remote state bucket and initialises them.
#
# The bucket name is not committed because it contains the AWS account id.
# Instead it is derived here from whoever is currently signed in, written to a
# gitignored backend.hcl next to each stack, and passed to terraform init. CI
# does the same thing with a repository variable rather than a file.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

PROJECT="${PROJECT:-photovault}"
REGION="${AWS_REGION:-eu-central-1}"

ACCOUNT_ID="$(aws sts get-caller-identity --query Account --output text)"
BUCKET="${PROJECT}-tfstate-${ACCOUNT_ID}"

echo "Account:      $ACCOUNT_ID"
echo "State bucket: $BUCKET"
echo

for STACK in azure aws; do
  cat > "$ROOT/infra/$STACK/backend.hcl" <<HCL
# Written by scripts/init.sh. Not committed: the bucket name contains the
# AWS account id.
bucket = "$BUCKET"
HCL

  echo "Initialising infra/$STACK"
  terraform -chdir="$ROOT/infra/$STACK" init -input=false -reconfigure \
    -backend-config="$ROOT/infra/$STACK/backend.hcl"
  echo
done

echo "Done. Apply the azure stack first, then aws:"
echo "  terraform -chdir=infra/azure apply -var-file=terraform.tfvars"
echo "  bash scripts/build-lambda.sh"
echo "  terraform -chdir=infra/aws   apply -var-file=terraform.tfvars"
