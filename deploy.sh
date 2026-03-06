#!/bin/bash
# =============================================================
# deploy.sh — Build, push, and deploy an agent to AgentCore
#
# Usage:
#   ./scripts/deploy.sh
#
# Prerequisites:
#   - AWS CLI v2 installed and configured
#   - Docker with buildx support
#   - IAM permissions for ECR, IAM, and AgentCore
# =============================================================
set -euo pipefail

# ── Configuration (edit these) ─────────────────────────────────
ACCOUNT_ID="<YOUR_ACCOUNT_ID>"
REGION="us-east-1"
AGENT_NAME="my_agent"
REPO_NAME="my-agent"
ROLE_NAME="my-agent-runtime-role"
# ───────────────────────────────────────────────────────────────

ECR_URI="$ACCOUNT_ID.dkr.ecr.$REGION.amazonaws.com/$REPO_NAME"

echo "=== Step 1: Create ECR repository (if not exists) ==="
aws ecr create-repository \
  --repository-name "$REPO_NAME" \
  --region "$REGION" 2>/dev/null || echo "Repository already exists."

echo ""
echo "=== Step 2: Build Docker image (ARM64 for Graviton) ==="
docker buildx build \
  --platform linux/arm64 \
  -f agent/Dockerfile \
  -t "$REPO_NAME:latest" \
  agent/

echo ""
echo "=== Step 3: Verify no source code in final image ==="
echo "Checking for leaked source files..."
LEAKED=$(docker run --rm "$REPO_NAME:latest" \
  find /app -name "*.py" 2>/dev/null || true)
if [ -n "$LEAKED" ]; then
  echo "WARNING: Source files found in final image:"
  echo "$LEAKED"
  echo "Fix your Dockerfile before pushing."
  exit 1
fi
echo "Clean — no source files found."

echo ""
echo "=== Step 4: Push to ECR ==="
aws ecr get-login-password --region "$REGION" | \
  docker login --username AWS --password-stdin \
  "$ACCOUNT_ID.dkr.ecr.$REGION.amazonaws.com"

docker tag "$REPO_NAME:latest" "$ECR_URI:latest"
docker push "$ECR_URI:latest"

echo ""
echo "=== Step 5: Create IAM role (if not exists) ==="
aws iam create-role \
  --role-name "$ROLE_NAME" \
  --assume-role-policy-document file://iam/trust-policy.json \
  2>/dev/null || echo "Role already exists."

aws iam attach-role-policy \
  --role-name "$ROLE_NAME" \
  --policy-arn arn:aws:iam::aws:policy/AmazonEC2ContainerRegistryReadOnly \
  2>/dev/null || true

aws iam put-role-policy \
  --role-name "$ROLE_NAME" \
  --policy-name agent-permissions \
  --policy-document file://iam/agent-policy.json \
  2>/dev/null || true

echo "Waiting 10s for IAM propagation..."
sleep 10

echo ""
echo "=== Step 6: Create or update AgentCore Runtime ==="
RUNTIME_ID=$(aws bedrock-agentcore-control list-agent-runtimes \
  --region "$REGION" \
  --query "agentRuntimeSummaries[?agentRuntimeName=='${AGENT_NAME}'].agentRuntimeId" \
  --output text 2>/dev/null || echo "")

ROLE_ARN="arn:aws:iam::${ACCOUNT_ID}:role/$ROLE_NAME"
ARTIFACT="{\"containerConfiguration\":{\"containerUri\":\"$ECR_URI:latest\"}}"

if [ -z "$RUNTIME_ID" ]; then
  echo "Creating new runtime..."
  RESULT=$(aws bedrock-agentcore-control create-agent-runtime \
    --agent-runtime-name "$AGENT_NAME" \
    --agent-runtime-artifact "$ARTIFACT" \
    --role-arn "$ROLE_ARN" \
    --network-configuration '{"networkMode":"PUBLIC"}' \
    --region "$REGION")

  RUNTIME_ID=$(echo "$RESULT" | python3 -c \
    "import sys,json; print(json.load(sys.stdin)['agentRuntimeId'])")
  echo "Created runtime: $RUNTIME_ID"
else
  echo "Updating existing runtime: $RUNTIME_ID"
  aws bedrock-agentcore-control update-agent-runtime \
    --agent-runtime-id "$RUNTIME_ID" \
    --agent-runtime-artifact "$ARTIFACT" \
    --role-arn "$ROLE_ARN" \
    --network-configuration '{"networkMode":"PUBLIC"}' \
    --region "$REGION"
fi

echo ""
echo "=== Step 7: Wait for READY ==="
while true; do
  STATUS=$(aws bedrock-agentcore-control get-agent-runtime \
    --agent-runtime-id "$RUNTIME_ID" \
    --region "$REGION" \
    --query 'status' --output text)
  echo "  Status: $STATUS"
  [ "$STATUS" = "READY" ] && break
  [ "$STATUS" = "CREATE_FAILED" ] || [ "$STATUS" = "UPDATE_FAILED" ] && {
    echo "FAILED — check runtime details for error message:"
    echo "  aws bedrock-agentcore-control get-agent-runtime --agent-runtime-id $RUNTIME_ID --region $REGION"
    exit 1
  }
  sleep 10
done

echo ""
echo "=== Done ==="
echo "Runtime ID:  $RUNTIME_ID"
echo "Runtime ARN: arn:aws:bedrock-agentcore:$REGION:$ACCOUNT_ID:runtime/$RUNTIME_ID"
echo ""
echo "Next steps:"
echo "  1. Create a runtime endpoint (see README.md Step 8)"
echo "  2. Invoke with: python client/invoke.py 'Hello!'"
