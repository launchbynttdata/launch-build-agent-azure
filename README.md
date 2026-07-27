# launch-build-agent-azure

`launch-build-agent-azure` is a minimal, standalone Azure DevOps self-hosted
agent runtime. It uses Ubuntu 24.04, runs as non-root UID/GID `1001`, and
downloads the matching Azure Pipelines agent release when the container starts.

It deliberately contains only the agent runtime and utilities needed to
configure the agent. Images that need build tools should extend this image and
install only the tools required for their workload.

## Runtime configuration

Set `AZP_URL` to an Azure DevOps organization URL, or set `AZP_ORG` and the
entrypoint derives `https://dev.azure.com/$AZP_ORG`. `AZP_POOL` defaults to
`Default`, `AZP_AGENT_NAME` defaults to the container hostname, and `AZP_WORK`
defaults to `_work`.

Authentication is explicit through `AZP_AUTH_MODE`:

| Mode | Required environment variables |
| --- | --- |
| `pat` (default) | `AZP_TOKEN` or readable `AZP_TOKEN_FILE` |
| `spn` | `AZP_CLIENTID`, `AZP_CLIENTSECRET`, `AZP_TENANTID` |
| `azure_workload` | `AZURE_FEDERATED_TOKEN_FILE`, `AZURE_CLIENT_ID`, `AZURE_TENANT_ID` |

The `spn` and `azure_workload` modes acquire an Azure DevOps-scoped Microsoft
Entra token directly from the Entra token endpoint. The configured identity must
be present in the Azure DevOps organization and have permission to manage the
target agent pool. No cluster-specific behavior is embedded in the image; any
scheduler can provide the applicable environment variables and token file.

`AZP_RUN_ONCE` controls the agent lifecycle and defaults to `true`:

- `true`: runs one job, unregisters the agent, and exits. This is appropriate
  for schedulers that create a fresh container per job.
- `false`: stays connected and accepts jobs until the container receives a
  termination signal.

Additional optional controls are `AZP_CLEANUP_TIMEOUT_SECONDS` (defaults to
`300`) and `AZP_PLACEHOLDER_AGENT=true`. Placeholder mode registers an offline
agent and exits without unregistering it for systems that need a pre-registered
template agent. Operators running drain-sensitive pools should set
`terminationGracePeriodSeconds` to at least the maximum expected job duration
and keep `AZP_CLEANUP_TIMEOUT_SECONDS` in step.

For Kubernetes-managed one-shot containers, set
`AZP_RECYCLE_POD_AFTER_RUN_ONCE=true` as an additional, explicit opt-in. The
entrypoint requests deletion of its own pod only when **both** that flag and
`AZP_RUN_ONCE=true` are set, and only after it has successfully unregistered
the agent. It requires `POD_NAME`, `POD_NAMESPACE`, Kubernetes service
environment variables, a mounted service-account token, and RBAC allowing the
pod to delete itself. Set `AZP_KUBERNETES_SERVICE_ACCOUNT_TOKEN_FILE` and
`AZP_KUBERNETES_SERVICE_ACCOUNT_CA_FILE` only when the token mount is not at
the standard Kubernetes paths.

## Extending the image

```dockerfile
FROM ghcr.io/launchbynttdata/launch-build-agent-azure:latest

USER root
RUN apt-get update && apt-get install -y --no-install-recommends git make \
    && rm -rf /var/lib/apt/lists/*
USER 1001:1001
```

## Local validation

The startup-script tests run without contacting Azure DevOps or requiring
credentials. Install Docker, Docker Buildx, and [Bats](https://bats-core.readthedocs.io/), then run:

```bash
make check
```

`make test` runs mocked startup-script tests. `make structure-test` builds the
image for `PLATFORM` (default `linux/amd64`) and runs container-structure tests.
To test the arm64 image on a machine with Buildx emulation configured:

```bash
make check PLATFORM=linux/arm64 IMAGE=launch-build-agent-azure:arm64-test
```

## Release automation

Pull request titles are validated against Conventional Commits and receive the
`Conventional Commit PR Title` status check. When a pull request is merged to
`main`, Release Drafter updates a draft release and calculates the next version
from its labels. Publishing that draft creates the matching versioned container
image.

To test a release candidate, manually create and publish a GitHub prerelease
for a commit on `main` with a Docker-compatible SemVer tag such as
`2.0.0-rc.1`. The prerelease checkbox and the tag suffix must agree. Publishing
either a stable release or prerelease runs the same multi-architecture image
build.

| Release type | Image tags |
| --- | --- |
| Stable `2.0.0` | `2.0.0`, `2.0`, `2`, `latest`, and `sha-<12-character-commit>` |
| Prerelease `2.0.0-rc.1` | `2.0.0-rc.1` and `sha-<12-character-commit>` |

Each published image includes standard OCI source, revision, version, creation
time, title, description, and Apache-2.0 license labels.
