#!/usr/bin/env bash
#
# Run once, before anything else.
#
# Creates the S3 bucket that holds the Terraform state for both stacks. This is
# the one place where Terraform has to run with local state, because the remote
# backend cannot store state in a bucket that does not exist yet.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

echo "Creating the Terraform state bucket"
terraform -chdir="$ROOT/infra/bootstrap" init -input=false
terraform -chdir="$ROOT/infra/bootstrap" apply -input=false "$@"

BUCKET="$(terraform -chdir="$ROOT/infra/bootstrap" output -raw state_bucket)"
echo
echo "State bucket: $BUCKET"
echo "Now run scripts/init.sh to point both stacks at it."
