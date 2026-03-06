# =============================================================
# Stage 1: Build (this stage is discarded — never pushed)
# =============================================================
FROM python:3.11-slim AS builder
WORKDIR /app

# Install dependencies into a separate directory
COPY requirements.txt ./
RUN pip install --no-cache-dir -r requirements.txt -t /app/deps

# Copy source code
COPY src/ ./src/

# Compile to .pyc bytecode and remove original .py source files
RUN python -m compileall -b src/ && find src/ -name "*.py" -delete

# =============================================================
# Stage 2: Production (this is what gets pushed to ECR)
# =============================================================
FROM python:3.11-slim
WORKDIR /app

# Copy only compiled output and production dependencies
COPY --from=builder /app/deps /app/deps
COPY --from=builder /app/src ./src/

ENV PYTHONPATH=/app/deps:/app/src
EXPOSE 8080

CMD ["python", "src/app.pyc"]
