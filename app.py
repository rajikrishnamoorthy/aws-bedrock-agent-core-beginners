from bedrock_agentcore import BedrockAgentCoreApp
from strands import Agent

app = BedrockAgentCoreApp()
agent = Agent()


@app.entrypoint
def invoke(payload):
    """
    Entry point for AgentCore Runtime.
    Receives the request payload and returns the agent's response.
    """
    user_message = payload.get("prompt", "Hello! How can I help you today?")
    result = agent(user_message)
    return {"result": result.message}


if __name__ == "__main__":
    app.run()  # Starts HTTP server on port 8080
