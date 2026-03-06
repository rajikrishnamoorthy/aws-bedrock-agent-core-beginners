"""
Invoke a deployed AgentCore Runtime agent using boto3.

Usage:
    python invoke.py
    python invoke.py "What is the capital of France?"

Prerequisites:
    pip install boto3
    AWS credentials configured (aws configure)
    Agent deployed and endpoint READY
"""

import boto3
import json
import sys

# ── Configuration ──────────────────────────────────────────────
REGION = "us-east-1"
AGENT_RUNTIME_ARN = "arn:aws:bedrock-agentcore:us-east-1:<ACCOUNT_ID>:runtime/<RUNTIME_ID>"
ENDPOINT_QUALIFIER = "my_agent_endpoint"
# ───────────────────────────────────────────────────────────────


def invoke_agent(prompt: str) -> str:
    """Send a prompt to the deployed agent and print the streamed response."""

    client = boto3.client("bedrock-agentcore", region_name=REGION)

    response = client.invoke_agent_runtime(
        agentRuntimeArn=AGENT_RUNTIME_ARN,
        qualifier=ENDPOINT_QUALIFIER,
        payload=json.dumps({"prompt": prompt}).encode(),
        contentType="application/json",
        accept="text/event-stream",
    )

    # Note: use response['response'], not response['body']
    body = response["response"].read().decode()

    full_text = []
    for line in body.split("\n"):
        if line.startswith("data: "):
            data = json.loads(line[6:])

            # Handle AgentCore's double-encoding (see Gotcha #7)
            if isinstance(data, str):
                data = json.loads(data)

            text = data.get("text", "")
            if text:
                full_text.append(text)
                print(text, end="", flush=True)

    print()  # newline after streaming
    return "".join(full_text)


if __name__ == "__main__":
    prompt = sys.argv[1] if len(sys.argv) > 1 else "Hello, agent!"
    invoke_agent(prompt)
