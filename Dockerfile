FROM ubuntu:24.04

ARG TARGETOS
ARG TARGETARCH

ENV DEBIAN_FRONTEND=noninteractive

# Keep this image to the agent runtime. Images that need build tooling should
# extend it and install their own language, cloud, or container toolchains.
RUN set -eux; \
    apt-get update; \
    apt-get install -y --no-install-recommends \
      ca-certificates \
      curl \
      gnupg \
      jq \
      libicu74 \
      libssl3 \
      procps \
      tar; \
    install -d -m 0755 /usr/share/keyrings; \
    curl -fsSL https://packages.microsoft.com/keys/microsoft.asc | gpg --dearmor -o /usr/share/keyrings/microsoft-prod.gpg; \
    chmod go+r /usr/share/keyrings/microsoft-prod.gpg; \
    . /etc/os-release; \
    echo "deb [arch=$(dpkg --print-architecture) signed-by=/usr/share/keyrings/microsoft-prod.gpg] https://packages.microsoft.com/repos/azure-cli/ ${VERSION_CODENAME} main" > /etc/apt/sources.list.d/azure-cli.list; \
    apt-get update; \
    apt-get install -y --no-install-recommends azure-cli; \
    rm -rf /var/lib/apt/lists/*; \
    az version

# Match the default non-root security context used by the existing agent
# deployments while remaining usable by any scheduler that honors image USER.
RUN set -eux; \
    groupadd --gid 1001 agent; \
    useradd --uid 1001 --gid 1001 --create-home --home-dir /home/agent --shell /bin/bash agent; \
    install -d --owner=agent --group=agent --mode=0755 /azp /azp/_work

WORKDIR /azp

COPY --chown=agent:agent --chmod=0755 ./scripts/az-entry.sh /azp/start.sh

USER 1001:1001

HEALTHCHECK --interval=10s --timeout=3s --start-period=180s --retries=3 \
  CMD ["bash", "-c", "pgrep -f '[A]gent.Listener' >/dev/null || exit 1"]

ENTRYPOINT ["/azp/start.sh"]
