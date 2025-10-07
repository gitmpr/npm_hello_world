# GitHub Actions Docker Workflow Authentication Findings

## Overview

This document details the authentication architecture for a GitHub Actions workflow that builds a Docker image containing an npm package from GitHub Package Registry and pushes it to Docker Hub.

## Architecture

The workflow consists of three layers:

1. **Dispatched Workflow** (`.github/workflows/dispatched_workflow.yml`) - Entry point
2. **Called Workflow** (`.github/workflows/called_workflow.yml`) - Reusable workflow
3. **Composite Action** (`.github/actions/docker/build_and_push/action.yml`) - Local composite action
4. **Public Actions** - Third-party actions (docker/login-action, docker/build-push-action)

```
dispatched_workflow.yml (manual trigger)
    |
    v
called_workflow.yml (reusable workflow)
    |
    v
composite action (build_and_push/action.yml)
    |
    +---> docker/login-action@v3 (Docker Hub auth)
    |
    +---> docker/build-push-action@v6 (build & push)
```

## Authentication Requirements

### 1. Docker Hub Authentication
- **Purpose**: Push built image to Docker Hub registry
- **Credentials**: Username + Access Token
- **Storage**: GitHub repository secrets

### 2. GitHub Package Registry Authentication
- **Purpose**: Install npm package during Docker build
- **Credentials**: GITHUB_TOKEN
- **Storage**: Automatically provided by GitHub Actions

## Token Passing Architecture

### Layer 1: Dispatched Workflow → Called Workflow

**File**: `.github/workflows/dispatched_workflow.yml`

```yaml
jobs:
  call-docker-build:
    uses: ./.github/workflows/called_workflow.yml
    with:
      image: gitmpr/hello-world-npm
      tag: latest
    secrets:
      DOCKERHUB_USERNAME: ${{ secrets.DOCKERHUB_USERNAME }}
      DOCKERHUB_ACCESS_TOKEN: ${{ secrets.DOCKERHUB_ACCESS_TOKEN }}
```

**Key Points**:
- User-defined secrets (Docker Hub credentials) are passed explicitly
- `GITHUB_TOKEN` is NOT passed as a secret (see findings below)
- Only `inputs` and `secrets` can be passed to reusable workflows
- Uses `secrets:` mapping to pass repository secrets

### Layer 2: Called Workflow → Composite Action

**File**: `.github/workflows/called_workflow.yml`

```yaml
jobs:
  build-and-push:
    runs-on: ubuntu-latest
    steps:
      - name: Checkout repository
        uses: actions/checkout@v4

      - name: Use composite action for Docker build and push
        uses: ./.github/actions/docker/build_and_push
        with:
          DOCKERHUB_USERNAME: ${{ secrets.DOCKERHUB_USERNAME }}
          DOCKERHUB_TOKEN: ${{ secrets.DOCKERHUB_ACCESS_TOKEN }}
          IMAGE: ${{ inputs.image }}
          TAG: ${{ inputs.tag }}
          GITHUB_TOKEN: ${{ github.token }}
```

**Key Points**:
- Secrets received from dispatched workflow are accessible via `secrets.*`
- `GITHUB_TOKEN` is accessed via `github.token` context (NOT `secrets.GITHUB_TOKEN`)
- Composite actions receive everything as `inputs` (they cannot access secrets directly)
- The `with:` block passes all values as inputs to the composite action

### Layer 3: Composite Action → Public Actions

**File**: `.github/actions/docker/build_and_push/action.yml`

```yaml
inputs:
  DOCKERHUB_USERNAME:
    description: Docker Hub username
    required: true
  DOCKERHUB_TOKEN:
    description: Docker Hub access token or password
    required: true
  IMAGE:
    description: Image name on Docker Hub (e.g. myuser/hello)
    required: true
  TAG:
    description: Image tag
    required: false
    default: latest
  CONTEXT:
    description: Build context
    required: false
    default: .
  DOCKERFILE_PATH:
    description: Path to Dockerfile
    required: false
    default: Dockerfile
  GITHUB_TOKEN:
    description: GitHub token for accessing GitHub Package Registry
    required: true

runs:
  using: composite
  steps:
    - uses: actions/checkout@v4

    - name: Login to Docker Hub
      uses: docker/login-action@v3
      with:
        registry: docker.io
        username: ${{ inputs.DOCKERHUB_USERNAME }}
        password: ${{ inputs.DOCKERHUB_TOKEN }}

    - name: Build and push
      uses: docker/build-push-action@v6
      with:
        context: ${{ inputs.CONTEXT }}
        file: ${{ inputs.DOCKERFILE_PATH }}
        push: true
        tags: docker.io/${{ inputs.IMAGE }}:${{ inputs.TAG }}
        build-args: |
          GITHUB_TOKEN=${{ inputs.GITHUB_TOKEN }}
```

**Key Points**:
- All values received via `inputs.*` (composite actions don't have access to `secrets.*`)
- `GITHUB_TOKEN` is passed as a build argument to Docker
- `docker/login-action` authenticates to Docker Hub
- `docker/build-push-action` receives `GITHUB_TOKEN` as a build arg

### Layer 4: Docker Build Context

**File**: `Dockerfile`

```dockerfile
FROM node:20-slim

# Set up npm to authenticate with GitHub Package Registry
ARG GITHUB_TOKEN
RUN echo "//npm.pkg.github.com/:_authToken=${GITHUB_TOKEN}" > ~/.npmrc && \
    echo "@gitmpr:registry=https://npm.pkg.github.com" >> ~/.npmrc

# Install the package from GitHub Package Registry
RUN npm install -g @gitmpr/hello-world-npm

# Clean up npmrc to remove token from final image
RUN rm ~/.npmrc

CMD ["hello-world"]
```

**Key Points**:
- `ARG GITHUB_TOKEN` receives the token from build args
- Token is used to configure npm for GitHub Package Registry
- Token is removed from final image (security best practice)
- Each `RUN` command creates a layer; token is in build-time layers only

## Critical Findings

### Finding 1: GITHUB_TOKEN Cannot Be Passed As Secret in workflow_call

**Problem**:
```yaml
# ❌ THIS FAILS
secrets:
  GITHUB_TOKEN:
    description: GitHub token
    required: true
```

**Error**:
```
error parsing called workflow: secret name `GITHUB_TOKEN` within `workflow_call`
can not be used since it would collide with system reserved name
```

**Explanation**:
- `GITHUB_TOKEN` is a reserved name in GitHub Actions
- It cannot be declared as a secret parameter in reusable workflows
- GitHub automatically provides `GITHUB_TOKEN` in all workflow contexts

### Finding 2: Use github.token Context Instead

**Solution**:
```yaml
# ✅ CORRECT APPROACH
steps:
  - name: Use composite action
    uses: ./.github/actions/docker/build_and_push
    with:
      GITHUB_TOKEN: ${{ github.token }}
```

**Why This Works**:
- `github.token` is a special context variable
- Automatically available in all workflow jobs and steps
- Has appropriate permissions for the repository
- No need to pass through secrets mechanism

### Finding 3: Composite Actions Only Receive Inputs

**Comparison**:

| Feature | Reusable Workflow | Composite Action |
|---------|-------------------|------------------|
| Access secrets directly | ✅ Yes (`secrets.*`) | ❌ No |
| Access GITHUB_TOKEN | ✅ Automatic | ✅ Via `github.token` |
| Receive parameters | Via `inputs.*` and `secrets.*` | Via `inputs.*` only |
| Can define jobs | ✅ Yes | ❌ No (steps only) |

**Implication**:
- All sensitive values must be explicitly passed as inputs to composite actions
- Composite actions cannot access repository secrets directly
- Use `with:` block to pass all required values

### Finding 4: Docker Build Secrets for Enhanced Security

**In Composite Action**:
```yaml
- name: Build and push
  uses: docker/build-push-action@v6
  with:
    secrets: |
      github_token=${{ inputs.GITHUB_TOKEN }}
```

**Why secrets instead of build-args**:
- Secrets are NOT stored in image layers or history
- More secure than build args which can leak in intermediate layers
- Available during build time via secret mount
- Automatically cleaned up after build

**In Dockerfile**:
```dockerfile
RUN --mount=type=secret,id=github_token \
    echo "//npm.pkg.github.com/:_authToken=$(cat /run/secrets/github_token)" > ~/.npmrc && \
    echo "@gitmpr:registry=https://npm.pkg.github.com" >> ~/.npmrc && \
    npm install -g @gitmpr/hello-world-npm && \
    rm ~/.npmrc
```

**How it works**:
- `--mount=type=secret,id=github_token` creates temporary mount at `/run/secrets/github_token`
- Secret is only available during this specific RUN command
- Secret is never written to any image layer
- All operations (auth, install, cleanup) happen in single layer

### Finding 5: Verification - No Token in Image Layers

**Test locally**:
```bash
# Build with secret
GITHUB_TOKEN=$(gh auth token) docker build \
  --secret id=github_token,env=GITHUB_TOKEN \
  -t hello-world-npm:test .

# Verify no token in history
docker history hello-world-npm:test --no-trunc | grep -i "gho_"
# Should return: No token found

# Verify no token in image metadata
docker inspect hello-world-npm:test | grep -i "gho_"
# Should return: No actual token value found
```

**Comparison: Build Args vs Secrets**

| Aspect | Build Args (ARG) | Build Secrets (--mount=type=secret) |
|--------|------------------|-------------------------------------|
| Stored in layers | ❌ Yes | ✅ No |
| Visible in history | ❌ Yes | ✅ No |
| Visible in inspect | ❌ Yes | ✅ No |
| Security | ⚠️ Low | ✅ High |
| BuildKit required | No | Yes |

## Repository Secrets Configuration

Required secrets in GitHub repository settings:

```
DOCKERHUB_USERNAME       = "gitmpr"
DOCKERHUB_ACCESS_TOKEN   = "dckr_pat_..." (Docker Hub access token)
```

**Not Required**:
- `GITHUB_TOKEN` - Automatically provided by GitHub Actions

## Workflow Execution Flow

1. User triggers `dispatched_workflow.yml` via workflow_dispatch
2. Dispatched workflow calls `called_workflow.yml` with:
   - Input parameters (image name, tag)
   - Docker Hub secrets
3. Called workflow executes job steps:
   - Checks out repository code
   - Calls composite action with all parameters + `github.token`
4. Composite action executes:
   - Checks out code (redundant but harmless)
   - Logs into Docker Hub using provided credentials
   - Builds Docker image with GITHUB_TOKEN as secret mount
   - Pushes image to Docker Hub
5. Docker build process:
   - Receives GITHUB_TOKEN as secret mount (not stored in layers)
   - Configures npm authentication using secret
   - Installs package from GitHub Package Registry
   - Removes authentication config (.npmrc)
   - Secret automatically cleaned up (never persisted to image)
   - Finalizes image

## Testing

### Local Testing

Build and test the Docker image locally:

```bash
# Build with your GitHub token using secret mount (secure)
GITHUB_TOKEN=$(gh auth token) docker build \
  --secret id=github_token,env=GITHUB_TOKEN \
  -t hello-world-npm:test .

# Test the container
docker run --rm hello-world-npm:test
# Expected output: Hello, world!
```

### Workflow Testing

Trigger workflow manually:

```bash
gh workflow run dispatched_workflow.yml
```

Check workflow status:

```bash
gh run list --limit 3
gh run view <run-id> --log
```

## Common Issues and Solutions

### Issue 1: "secret name GITHUB_TOKEN cannot be used"
**Solution**: Remove `GITHUB_TOKEN` from workflow_call secrets declaration, use `github.token` context instead

### Issue 2: npm install fails in Docker build
**Solution**: Verify GITHUB_TOKEN is passed as build-arg and used correctly in Dockerfile

### Issue 3: Docker Hub push fails with auth error
**Solution**: Verify `DOCKERHUB_USERNAME` and `DOCKERHUB_ACCESS_TOKEN` secrets are set correctly

### Issue 4: Composite action can't access secrets
**Solution**: Pass all secrets explicitly via `with:` block as inputs

## Best Practices

1. **Never pass GITHUB_TOKEN as a secret parameter in reusable workflows**
   - Always use `github.token` context

2. **Clean up tokens in Docker images**
   - Remove `.npmrc` or other token-containing files
   - Consider multi-stage builds for production

3. **Use workflow_dispatch for testing**
   - Avoid automatic triggers during development
   - Enable manual triggering for controlled testing

4. **Verify token permissions**
   - Ensure GITHUB_TOKEN has `read:packages` permission
   - Docker Hub token needs push access to repository

5. **Separate concerns**
   - Dispatched workflow: orchestration and triggering
   - Called workflow: job definition and coordination
   - Composite action: reusable step sequences
   - Public actions: specific tasks (login, build, push)

## Security Enhancement: Build Secrets vs Build Args

### Initial Implementation (Insecure)

The first iteration used Docker build args to pass the GitHub token:

```yaml
# composite action
with:
  build-args: |
    GITHUB_TOKEN=${{ inputs.GITHUB_TOKEN }}
```

```dockerfile
# Dockerfile
ARG GITHUB_TOKEN
RUN echo "//npm.pkg.github.com/:_authToken=${GITHUB_TOKEN}" > ~/.npmrc && \
    npm install -g @gitmpr/hello-world-npm && \
    rm ~/.npmrc
```

**Problem**: Build args are stored in image layers and visible in `docker history` output, even after cleanup.

### Final Implementation (Secure)

The improved version uses Docker BuildKit secret mounts:

```yaml
# composite action
with:
  secrets: |
    github_token=${{ inputs.GITHUB_TOKEN }}
```

```dockerfile
# Dockerfile
RUN --mount=type=secret,id=github_token \
    echo "//npm.pkg.github.com/:_authToken=$(cat /run/secrets/github_token)" > ~/.npmrc && \
    echo "@gitmpr:registry=https://npm.pkg.github.com" >> ~/.npmrc && \
    npm install -g @gitmpr/hello-world-npm && \
    rm ~/.npmrc
```

**Benefits**:
- Secret is mounted at `/run/secrets/github_token` during RUN execution only
- Secret never written to any image layer
- No token visible in `docker history` or `docker inspect`
- All operations in single RUN command = single layer
- BuildKit automatically cleans up secret after RUN completes

### Verification

```bash
# Build image
GITHUB_TOKEN=$(gh auth token) docker build \
  --secret id=github_token,env=GITHUB_TOKEN \
  -t test-image .

# Check history - only sees command structure, not actual token
docker history test-image --no-trunc | grep token
# Output shows: $(cat /run/secrets/github_token)
# Does NOT show: gho_actualTokenValueHere

# Check image metadata - no token present
docker inspect test-image | grep "gho_"
# Output: (empty - no token found)
```

This approach follows Docker security best practices for handling sensitive data during builds.

## References

- [GitHub Actions: Automatic token authentication](https://docs.github.com/actions/security-guides/automatic-token-authentication)
- [GitHub Actions: Reusing workflows](https://docs.github.com/actions/using-workflows/reusing-workflows)
- [GitHub Actions: Creating composite actions](https://docs.github.com/actions/creating-actions/creating-a-composite-action)
- [Docker Build Push Action](https://github.com/docker/build-push-action)
- [Docker BuildKit Build Secrets](https://docs.docker.com/build/building/secrets/)
- [Stack Overflow: Using Secrets in Composite Actions](https://stackoverflow.com/questions/70098241/using-secrets-in-composite-actions-github)

## Conclusion

The key insights for this architecture are:

1. **GITHUB_TOKEN Handling**: `GITHUB_TOKEN` is a reserved name in GitHub Actions and must be accessed via the `github.token` context rather than passed as a workflow_call secret.

2. **Composite Action Inputs**: Composite actions receive all parameters as inputs (not secrets), requiring explicit passing of values through the `with:` block.

3. **Docker Secret Mounts**: Using BuildKit secret mounts instead of build args ensures tokens are never persisted in image layers, following security best practices.

This layered approach provides separation of concerns while maintaining secure authentication for both Docker Hub and GitHub Package Registry, with proper secret handling throughout the build pipeline.
