# Deploying Your AI Agent to Amazon Bedrock AgentCore Runtime — The Playbook

> **In https://medium.com/@raji-krishnamoorthy/natures-guide-to-deploying-ai-agents-on-aws-0319d169724e, we explored *why* AgentCore keeps your source code private. Now let's build.

---

## Repository Structure

```
agentcore-deployment-playbook/
├── agent/
│   ├── src/app.py              # Agent entry point
│   ├── requirements.txt        # Python dependencies
│   ├── Dockerfile              # Two-stage build
│   └── .dockerignore
├── iam/
│   ├── trust-policy.json       # AgentCore trust policy
│   └── agent-policy.json       # Bedrock model access permissions
├── client/
│   └── invoke.py               # Client invocation example
├── scripts/
│   └── deploy.sh               # Automated deployment script
└── README.md                   # This file
```

Clone this repo and follow the steps below. Every CLI command references files from this structure — no copy-pasting JSON blobs from blog posts.

---

## Prerequisites

| Requirement | How to verify |
|---|---|
| Python 3.10+ | `python3 --version` |
| AWS CLI v2 | `aws --version` (must support `bedrock-agentcore-control` commands) |
| Docker with buildx | `docker buildx version` |
| AWS account | With Bedrock AgentCore access enabled |
| IAM permissions | Ability to create roles, ECR repos, and AgentCore resources |
| Model access | Enable your chosen model (e.g., Claude Sonnet 4.0) in the Bedrock console |

### Available Regions (as of late 2025)

| Region | Code |
|---|---|
| US East (N. Virginia) | `us-east-1` |
| US East (Ohio) | `us-east-2` |
| US West (Oregon) | `us-west-2` |
| Asia Pacific (Mumbai) | `ap-south-1` |
| Asia Pacific (Singapore) | `ap-southeast-1` |
| Asia Pacific (Sydney) | `ap-southeast-2` |
| Asia Pacific (Tokyo) | `ap-northeast-1` |
| Europe (Frankfurt) | `eu-central-1` |
| Europe (Ireland) | `eu-west-1` |

---

## Step 1: Understand the Container Contract

AgentCore Runtime doesn't care what framework or model your agent uses. It cares about one thing: your container must speak HTTP on the correct port and respond to the correct endpoints.

### Protocol Modes

AgentCore supports three protocol modes. Choose based on how clients will interact with your agent:

| | HTTP Agent | MCP Server | A2A Server |
|---|---|---|---|
| **Port** | 8080 | 8000 | 9000 |
| **Invocation endpoint** | `POST /invocations` | `POST /mcp` | `POST /` |
| **Health / discovery** | `GET /ping` | — | `GET /.well-known/agent-card.json` |
| **Platform** | ARM64 (Graviton) | ARM64 (Graviton) | ARM64 (Graviton) |
| **Response format** | JSON or SSE stream | JSON-RPC | JSON-RPC 2.0 |

This playbook uses **HTTP Agent** mode. For MCP or A2A, see the [AWS documentation](https://docs.aws.amazon.com/bedrock-agentcore/latest/devguide/agents-tools-runtime.html).

### Two Ways to Deploy

Before writing a Dockerfile, know that AgentCore offers two deployment paths:

| Dimension | Container (Docker + ECR) | Direct Code (Zip + S3) |
|---|---|---|
| **Language support** | Any (Python, Go, Java, etc.) | Python only |
| **Docker required?** | Yes | No |
| **Source code protection** | Strong (compiled bytecode in sealed image) | Minimal (source visible in zip) |
| **Best for** | Production, IP protection | Rapid prototyping, fast iteration |
| **Max package size** | ECR image limits | 250 MB zipped / 750 MB unzipped |

This playbook covers **container-based deployment** — the approach that keeps your source code private. For direct code deployment, see [AWS's guide](https://docs.aws.amazon.com/bedrock-agentcore/latest/devguide/runtime-get-started-code-deploy.html).

---

## Step 2: Write the Agent Entry Point

→ [`agent/src/app.py`](agent/src/app.py)

The `BedrockAgentCoreApp` SDK handles HTTP routing, health checks (`/ping`), and the invocation endpoint (`/invocations`). You provide the handler.

```python
from bedrock_agentcore import BedrockAgentCoreApp
from strands import Agent

app = BedrockAgentCoreApp()
agent = Agent()

@app.entrypoint
def invoke(payload):
    user_message = payload.get("prompt", "Hello!")
    result = agent(user_message)
    return {"result": result.message}

if __name__ == "__main__":
    app.run()  # starts on port 8080
```

The `@app.entrypoint` decorator registers your function as the handler for `POST /invocations`. The SDK takes care of everything else — starting the HTTP server, responding to health checks, and parsing the incoming payload.

Replace the `Agent()` constructor with your own agent setup — add tools, configure the model, set system prompts. The entry point structure stays the same.

---

## Step 3: Write the Dockerfile (Two-Stage Build)

→ [`agent/Dockerfile`](agent/Dockerfile)

The two-stage build is what keeps your source code out of the final image. Stage 1 compiles. Stage 2 copies only the compiled output. Stage 1 is never pushed.

```dockerfile
# Stage 1: Build (discarded — never leaves your machine)
FROM python:3.11-slim AS builder
WORKDIR /app
COPY requirements.txt ./
RUN pip install --no-cache-dir -r requirements.txt -t /app/deps
COPY src/ ./src/
RUN python -m compileall -b src/ && find src/ -name "*.py" -delete

# Stage 2: Production (this is what gets pushed to ECR)
FROM python:3.11-slim
WORKDIR /app
COPY --from=builder /app/deps /app/deps
COPY --from=builder /app/src ./src/
ENV PYTHONPATH=/app/deps:/app/src
EXPOSE 8080
CMD ["python", "src/app.pyc"]
```

The key line is `python -m compileall -b src/ && find src/ -name "*.py" -delete`. This compiles every `.py` file to `.pyc` bytecode and then deletes the original source. The final image contains only bytecode — not your readable Python.

### What's in the final image vs what's left behind

| Pushed to ECR (final image) | Never pushed (build stage) |
|---|---|
| Compiled `.pyc` bytecode | Original `.py` source files |
| Production dependencies (`/app/deps`) | Build tools, compilers |
| | Tests, docs, internal configs |
| | `.git` history, `.env` files |

### The `.dockerignore`

→ [`agent/.dockerignore`](agent/.dockerignore)

This prevents sensitive files from entering the Docker build context at all. Even if your Dockerfile doesn't explicitly copy them, they shouldn't be in the build context.

---

## Step 4: Build and Verify

### Build for ARM64

AgentCore runs on AWS Graviton (ARM64). If you're building on an Intel/AMD machine — which most developers are — you need to cross-compile:

```bash
docker buildx build --platform linux/arm64 \
  -f agent/Dockerfile \
  -t my-agent:latest \
  agent/
```

Without `--platform linux/arm64`, you'll get `exec /bin/sh: exec format error` at deploy time.

### Verify no source code leaked

```bash
docker run --rm my-agent:latest find /app -name "*.py" 2>/dev/null
```

This should return **nothing**. If you see any `.py` files listed, your source code is leaking into the final image. Go back and fix the Dockerfile.

### Test locally before deploying

```bash
# Start the container
docker run -p 8080:8080 my-agent:latest

# In another terminal — send a test request
curl -X POST http://localhost:8080/invocations \
  -H "Content-Type: application/json" \
  -d '{"prompt": "Hello, agent!"}'
```

If this works locally, it will work on AgentCore. If it doesn't, debug here — not after deploying.

---

## Step 5: Push to Amazon ECR

### Create a private repository

```bash
aws ecr create-repository \
  --repository-name my-agent \
  --region us-east-1
```

Save the `repositoryUri` from the output — you'll need it in the next steps.

### Authenticate, tag, and push

```bash
# Authenticate Docker with ECR
aws ecr get-login-password --region us-east-1 | \
  docker login --username AWS --password-stdin \
  <ACCOUNT_ID>.dkr.ecr.us-east-1.amazonaws.com

# Tag and push
docker tag my-agent:latest \
  <ACCOUNT_ID>.dkr.ecr.us-east-1.amazonaws.com/my-agent:latest

docker push \
  <ACCOUNT_ID>.dkr.ecr.us-east-1.amazonaws.com/my-agent:latest
```

Replace `<ACCOUNT_ID>` with your 12-digit AWS account ID throughout.

---

## Step 6: Create IAM Execution Role

AgentCore needs a role it can assume to pull your container image and access AWS services on behalf of your agent.

### Trust policy

→ [`iam/trust-policy.json`](iam/trust-policy.json)

This tells AWS that the `bedrock-agentcore.amazonaws.com` service is allowed to assume this role.

### Agent permissions

→ [`iam/agent-policy.json`](iam/agent-policy.json)

This grants your agent access to invoke Bedrock foundation models. In production, scope the `Resource` to specific model ARNs instead of using `foundation-model/*`.

### Create the role and attach policies

```bash
# Create the role
aws iam create-role \
  --role-name my-agent-runtime-role \
  --assume-role-policy-document file://iam/trust-policy.json

# Attach ECR pull permissions
aws iam attach-role-policy \
  --role-name my-agent-runtime-role \
  --policy-arn arn:aws:iam::aws:policy/AmazonEC2ContainerRegistryReadOnly

# Attach Bedrock model access
aws iam put-role-policy \
  --role-name my-agent-runtime-role \
  --policy-name agent-permissions \
  --policy-document file://iam/agent-policy.json
```

If your agent accesses other AWS services (DynamoDB, S3, SQS, etc.), add those permissions to `agent-policy.json`.

---

## Step 7: Create AgentCore Runtime

```bash
aws bedrock-agentcore-control create-agent-runtime \
  --agent-runtime-name my_agent \
  --agent-runtime-artifact '{
    "containerConfiguration": {
      "containerUri": "<ACCOUNT_ID>.dkr.ecr.us-east-1.amazonaws.com/my-agent:latest"
    }
  }' \
  --role-arn "arn:aws:iam::<ACCOUNT_ID>:role/my-agent-runtime-role" \
  --network-configuration '{"networkMode": "PUBLIC"}' \
  --region us-east-1
```

This returns an `agentRuntimeId` and automatically creates **Version 1** of your runtime.

### Wait for READY

```bash
aws bedrock-agentcore-control get-agent-runtime \
  --agent-runtime-id <RUNTIME_ID> \
  --region us-east-1 \
  --query 'status' --output text
```

Poll until `READY` — typically 30 to 90 seconds.

### If it fails

| Failure | Common cause | Fix |
|---|---|---|
| ECR pull error | Role missing ECR permissions | Verify `AmazonEC2ContainerRegistryReadOnly` is attached |
| Container won't start | Crash on startup or wrong port | Test locally first: `docker run -p 8080:8080 my-agent:latest` |
| Architecture mismatch | Image built for x86 instead of ARM64 | Rebuild with `--platform linux/arm64` |

---

## Step 8: Create Runtime Endpoint

```bash
aws bedrock-agentcore-control create-agent-runtime-endpoint \
  --agent-runtime-id <RUNTIME_ID> \
  --name my_agent_endpoint \
  --agent-runtime-version 1 \
  --region us-east-1
```

Wait for endpoint status `READY`. Your agent is now live and accepting requests.

---

## Step 9: Invoke Your Agent

→ [`client/invoke.py`](client/invoke.py)

```python
import boto3
import json

client = boto3.client("bedrock-agentcore", region_name="us-east-1")

response = client.invoke_agent_runtime(
    agentRuntimeArn="arn:aws:bedrock-agentcore:us-east-1:<ACCOUNT_ID>:runtime/<RUNTIME_ID>",
    qualifier="my_agent_endpoint",
    payload=json.dumps({"prompt": "Hello, agent!"}).encode(),
    contentType="application/json",
    accept="text/event-stream",
)

# Note: response['response'], not response['body']
body = response["response"].read().decode()

for line in body.split("\n"):
    if line.startswith("data: "):
        data = json.loads(line[6:])
        # Handle double-encoding (see Gotcha #7)
        if isinstance(data, str):
            data = json.loads(data)
        print(data.get("text", ""), end="")
```

### Three things that will trip you up

1. **`response['response']`, not `response['body']`** — unlike most boto3 calls, the response body lives on the `response` key.

2. **Payload must be bytes** — `json.dumps(...).encode()`, not a plain string.

3. **SSE data may be double-encoded** — AgentCore wraps your JSON in another JSON string. Parse once, check if the result is still a string, parse again if so.

---

## How Session Isolation Works

This is what makes AgentCore fundamentally different from running a container on ECS or EKS.

Each client session gets a **dedicated microVM** — not a shared container, not a thread in a pool. An isolated virtual machine with its own CPU, memory, and filesystem.

```
AgentCore Runtime
┌────────────────────────────────────────────────────┐
│                                                    │
│   Session A (user-123)       Session B (user-456)  │
│   ┌──────────────────┐      ┌──────────────────┐   │
│   │    microVM        │      │    microVM        │   │
│   │  ┌─────────────┐  │      │  ┌─────────────┐  │   │
│   │  │ CPU         │  │      │  │ CPU         │  │   │
│   │  │ Memory      │  │      │  │ Memory      │  │   │
│   │  │ Filesystem  │  │      │  │ Filesystem  │  │   │
│   │  │ Agent Code  │  │      │  │ Agent Code  │  │   │
│   │  └─────────────┘  │      │  └─────────────┘  │   │
│   └──────────────────┘      └──────────────────┘   │
│                                                    │
│   No shared state. No cross-session data.          │
│   Session ends → microVM destroyed & sanitized.    │
└────────────────────────────────────────────────────┘
```

### Session Lifecycle

| State | What happens | Timeout |
|---|---|---|
| **Created** | microVM provisioned with your container image | — |
| **Active** | Processes requests, maintains conversation context | — |
| **Idle** | No incoming requests, microVM stays warm | 15 minutes |
| **Terminated** | microVM destroyed, memory fully sanitized | Max lifetime: 8 hours |
| **New request after termination** | Fresh microVM created with latest runtime version | — |

**Important:** Existing sessions continue running on the code version that was active when the session started. If you push an update, only new sessions pick up the new version. Running sessions are unaffected — no mid-conversation disruptions.

---

## Updating Your Agent

```bash
# 1. Build and push the updated image
docker buildx build --platform linux/arm64 \
  -f agent/Dockerfile -t my-agent:latest agent/
docker push <ACCOUNT_ID>.dkr.ecr.us-east-1.amazonaws.com/my-agent:latest

# 2. Update the runtime (creates a new immutable version)
#    --role-arn and --network-configuration are REQUIRED every time,
#    even if they haven't changed (see Gotcha #10)
aws bedrock-agentcore-control update-agent-runtime \
  --agent-runtime-id <RUNTIME_ID> \
  --agent-runtime-artifact '{"containerConfiguration":{"containerUri":"<ACCOUNT_ID>.dkr.ecr.us-east-1.amazonaws.com/my-agent:latest"}}' \
  --role-arn "arn:aws:iam::<ACCOUNT_ID>:role/my-agent-runtime-role" \
  --network-configuration '{"networkMode":"PUBLIC"}' \
  --region us-east-1

# 3. Wait for READY, then point endpoint to the new version
aws bedrock-agentcore-control update-agent-runtime-endpoint \
  --agent-runtime-id <RUNTIME_ID> \
  --endpoint-name my_agent_endpoint \
  --agent-runtime-version <NEW_VERSION> \
  --region us-east-1
```

Or run the automated script: `./scripts/deploy.sh`

---

## Gotchas — Lessons from a Real Deployment

These are real issues we hit. Each one cost us a failed build or a silent runtime bug.

---

### Gotcha #1: `response['response']`, Not `response['body']`

**Symptom:** Your client receives nothing. `response['body']` is undefined.

Unlike most boto3 calls, `invoke_agent_runtime` returns the response body on the `response` key:

```python
# ❌  body = response['body'].read()
# ✅
body = response['response'].read().decode()
```

---

### Gotcha #2: Payload Must Be Bytes

**Symptom:** `SerializationError` or malformed request.

```python
# ❌  payload='{"prompt": "Hello"}'
# ✅
payload=json.dumps({"prompt": "Hello"}).encode()
```

---

### Gotcha #3: AgentCore Double-Encodes SSE Data

**Symptom:** SSE events arrive but `data.get('text')` returns `None`.

AgentCore wraps your JSON in another JSON string. The `data:` field arrives as `"{\"text\":\"hello\"}"` instead of `{"text":"hello"}`.

```python
data = json.loads(line[6:])
if isinstance(data, str):       # still a string — double-encoded
    data = json.loads(data)     # parse again
```

---

### Gotcha #4: ARM64 Required

**Symptom:** `exec /bin/sh: exec format error` after deploying.

AgentCore runs on AWS Graviton (ARM64). Always build with:

```bash
docker buildx build --platform linux/arm64 ...
```

---

### Gotcha #5: Docker COPY Can't Reach Outside Build Context

**Symptom:** `COPY failed: file not found in build context`

Docker can't see files outside the directory you pass as the build context. If your Dockerfile is in a subdirectory and you need files from a sibling folder, build from the project root:

```bash
docker buildx build --platform linux/arm64 -f agent/Dockerfile -t my-agent:latest .
```

---

### Gotcha #6: `update-agent-runtime` Requires All Arguments

**Symptom:** `the following arguments are required: --role-arn`

Unlike most AWS update commands, `update-agent-runtime` requires `--role-arn` and `--network-configuration` on every call, even if they haven't changed. Always pass all required fields.

---

### Gotcha #7: Existing Sessions Don't Pick Up New Code

**Symptom:** You deployed an update, but your agent still behaves like the old version.

Existing sessions continue running on the code version from when they started. Only new sessions use the updated version. If you need to test the new version, use a new session ID.

---

### Gotcha Summary

| # | Issue | Where | Severity |
|---|---|---|---|
| 1 | `response` vs `body` | Client runtime | Silent empty response |
| 2 | Payload not bytes | Client runtime | Serialization error |
| 3 | Double-encoded SSE | Client runtime | Silent empty response |
| 4 | ARM64 required | Docker build | Deploy fails |
| 5 | COPY outside context | Docker build | Build fails |
| 6 | Update requires all args | CLI deployment | CLI error |
| 7 | Sessions keep old code | Runtime | Stale behavior |

---

## Security Checklist

### Source Code Protection

- [ ] Two-stage Docker build — source only in builder stage
- [ ] `.dockerignore` excludes `.git`, `.env`, tests, docs
- [ ] Final image verified — `find /app -name "*.py"` returns nothing
- [ ] `.py` files compiled to `.pyc` and originals deleted

### Container & Registry

- [ ] ECR repository is private (default)
- [ ] ECR image scanning enabled (`scanOnPush: true`)
- [ ] No secrets baked into image — use `--environment-variables` at runtime
- [ ] Base images pinned to digest (`python:3.11-slim@sha256:...`)
- [ ] ARM64 build target verified

### IAM & Access Control

- [ ] Least-privilege execution role
- [ ] No wildcard resources — scope Bedrock model access to specific ARNs
- [ ] Separate roles for separate agents
- [ ] CloudTrail enabled for AgentCore API calls

### Runtime

- [ ] Environment variables for all configuration
- [ ] Network mode `PRIVATE` with VPC if accessing internal resources
- [ ] No debug or admin endpoints in production container

---

## AgentCore vs DIY — What You Get

| Capability | DIY (ECS / EKS / EC2) | AgentCore Runtime |
|---|---|---|
| Container hosting | You manage clusters, tasks, services | Serverless — no infrastructure |
| Session isolation | You build it yourself | Dedicated microVM per session |
| Auto-scaling | ALB + ASG + target tracking | Automatic — thousands in seconds |
| Identity & Auth | You integrate Cognito/Okta | Built-in (AgentCore Identity) |
| Observability | You instrument OpenTelemetry | Built-in tracing of reasoning steps |
| Multi-protocol (MCP, A2A) | You implement the protocol layer | Native support |
| Pricing | Pay for allocated resources | Pay per actual usage |
| Long-running agents | You manage timeouts | Up to 8 hours |
| Max payload | You configure load balancer | Up to 100 MB (multi-modal) |
| WebSocket streaming | You configure | Built-in bidirectional |

---

## The Broader AgentCore Ecosystem

Runtime is one service in a larger platform. These work independently or together.

| Service | What It Does |
|---|---|
| **Runtime** | Host and run agents or tools *(this playbook)* |
| **Gateway** | Convert APIs and Lambda functions into MCP-compatible tools |
| **Memory** | Persistent memory across sessions (short-term + long-term) |
| **Identity** | Agent auth with Okta, Entra ID, Cognito, OAuth providers |
| **Observability** | Tracing, dashboards, metrics for agent reasoning (OpenTelemetry) |
| **Code Interpreter** | Secure sandboxed code execution |
| **Browser** | Cloud browser runtime for web-based workflows |
| **Evaluation** | Assess agent quality — helpfulness, correctness, goal success |

---

## Quick Start (Automated)

If you want to skip the manual steps:

```bash
# 1. Edit the configuration variables at the top of the script
vim scripts/deploy.sh

# 2. Run it
chmod +x scripts/deploy.sh
./scripts/deploy.sh

# 3. After deploy, create the endpoint (Step 8) and invoke
python client/invoke.py "Hello, agent!"
```

See [`scripts/deploy.sh`](scripts/deploy.sh) for the full automated pipeline covering Steps 4 through 7.
