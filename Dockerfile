# opencode-box: a rootless Debian workspace running the OpenCode v2 server.
# You talk to it from the browser or the OpenCode app; it edits code and pushes to git.
FROM node:26-bookworm-slim AS memory
WORKDIR /opt/mcp
COPY mcp/package*.json ./
RUN --mount=type=cache,target=/root/.npm npm ci --ignore-scripts --omit=dev --no-fund --no-audit

FROM node:26-bookworm-slim AS runtime

ARG DEBIAN_FRONTEND=noninteractive

# Runtime tools. Deliberately no build-essential or gnupg: they are large and
# mise can install toolchains on demand into /home/dev (see README).
# Docs/man pages and non-C locales are excluded to save space.
RUN set -eux; \
    printf '%s\n' \
      'path-exclude=/usr/share/doc/*' \
      'path-exclude=/usr/share/man/*' \
      'path-exclude=/usr/share/info/*' \
      'path-exclude=/usr/share/locale/*' \
      'path-include=/usr/share/locale/locale.alias' \
      > /etc/dpkg/dpkg.cfg.d/01-no-docs; \
    apt-get update; \
    apt-get upgrade -y --no-install-recommends; \
    apt-get install -y --no-install-recommends \
      git openssh-client curl ca-certificates tini ripgrep jq procps python3 python3-venv \
      unzip xz-utils zstd tzdata less patch file; \
    mkdir -p -m 755 /etc/apt/keyrings; \
    curl --proto '=https' --tlsv1.2 -fsSL --retry 3 --retry-delay 2 --connect-timeout 15 --max-time 60 \
      https://cli.github.com/packages/githubcli-archive-keyring.gpg \
      -o /etc/apt/keyrings/githubcli-archive-keyring.gpg; \
    chmod 0644 /etc/apt/keyrings/githubcli-archive-keyring.gpg; \
    echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/githubcli-archive-keyring.gpg] https://cli.github.com/packages stable main" \
      > /etc/apt/sources.list.d/github-cli.list; \
    apt-get update -o Dir::Etc::sourcelist="sources.list.d/github-cli.list" -o Dir::Etc::sourceparts="-" -o APT::Get::List-Cleanup="0"; \
    apt-get install -y --no-install-recommends gh; \
    rm -rf /var/lib/apt/lists/* /var/cache/apt/archives/* /tmp/* /root/.npm; \
    rm -f /var/cache/debconf/*.dat 2>/dev/null || true; \
    find /var/log -type f -delete 2>/dev/null || true; \
    find /usr/share/doc /usr/share/man /usr/share/info -mindepth 1 -delete 2>/dev/null || true; \
    find /usr/share/locale -mindepth 1 -maxdepth 1 ! -name 'locale.alias' -exec rm -rf {} + 2>/dev/null || true; \
    find / -xdev -perm /6000 -type f -exec chmod a-s {} + 2>/dev/null || true

# Verify archives against the upstream npm integrity and GitHub release digests.
# Keep downloads independent of each other and of changes to scripts/config.
FROM runtime AS cli
ARG TARGETARCH
RUN set -eu; \
    case "$TARGETARCH" in \
      arm64) arch=arm64; digest='2CZ0V0Fd5be4B1K+eh9B8UISg+LxifXlwsiOMGCCgZswYeqVrPLu7XbXA0+WYk/sAAC6sydUer8YJxoEJJwMpA==' ;; \
      amd64) arch=x64-baseline; digest='JxxfupVb7E9XwWRkvL8XMy918o0NuBDyoZnEgaBbpjrNiOG6rx4+QNyyNb+iQbFRwuNIGNLCDVzrT6sVQ68Cvg==' ;; \
      *) exit 1 ;; \
    esac; \
    curl -fsSL --retry 3 "https://registry.npmjs.org/@opencode/cli-linux-$arch/-/cli-linux-$arch-2.5.1.tgz" -o cli.tgz; \
    echo "$(node -p 'Buffer.from(process.argv[1],"base64").toString("hex")' "$digest")  cli.tgz" | sha512sum -c -; \
    tar -xzf cli.tgz package/bin/opencode

FROM runtime AS mise
ARG TARGETARCH
RUN set -eu; \
    case "$TARGETARCH" in \
      arm64) arch=arm64; digest=98442d0a565fbd25a8e1393e9a830c8f118215210713065668109bada9e507a4 ;; \
      amd64) arch=x64; digest=a2d323c21b4e5386fe556aef130f2268620ad0a2fc4c7aff664e4275868a749f ;; \
      *) exit 1 ;; \
    esac; \
    curl -fsSL --retry 3 "https://github.com/jdx/mise/releases/download/v2026.12.7/mise-v2026.12.7-linux-$arch.tar.gz" -o mise.tgz; \
    echo "$digest  mise.tgz" | sha256sum -c -; \
    tar -xzf mise.tgz mise/bin/mise

FROM runtime
RUN usermod -l dev -d /home/dev -m -s /bin/bash node \
  && groupmod -n dev node \
  && mkdir -p /workspace /home/dev/.local/bin /home/dev/.local/share/mise/shims /home/dev/.npm-global /home/dev/.cache/opencode-box \
  && install -d -m 755 /etc/bash /etc/mise /etc/opencode \
  && ln -s /tmp /home/dev/.tmp \
  && chown -Rh dev:dev /home/dev /workspace \
  && chmod 0700 /home/dev \
  && printf '\n[ -r /etc/bash/mise.sh ] && . /etc/bash/mise.sh\n' >> /etc/bash.bashrc

COPY --from=cli --chmod=755 /package/bin/opencode /usr/local/bin/opencode
COPY --from=mise --chmod=755 /mise/bin/mise /usr/local/bin/mise
COPY --from=memory /opt/mcp /opt/mcp
COPY --chmod=644 rootfs/etc/bash/mise.sh /etc/bash/mise.sh
COPY --chmod=644 rootfs/etc/profile.d/opencode-box.sh /etc/profile.d/opencode-box.sh
COPY --chmod=644 rootfs/etc/gitconfig /etc/gitconfig
COPY --chmod=644 rootfs/etc/mise/config.toml /etc/mise/config.toml
COPY --chmod=644 rootfs/etc/opencode/opencode.json /etc/opencode/opencode.json
COPY --chmod=644 rootfs/etc/opencode/memory.json /etc/opencode/memory.json
COPY --chmod=644 rootfs/etc/opencode/environment.md /etc/opencode/environment.md
COPY --chmod=755 rootfs/usr/local/bin/healthcheck.sh /usr/local/bin/healthcheck.sh
COPY --chmod=755 entrypoint.sh /usr/local/bin/entrypoint.sh

# Persistent user-space tool locations inside /home/dev (survive redeploys).
# mise shims + BASH_ENV let on-demand runtimes install and work automatically
# across interactive and non-interactive agent shells.
ENV HOME=/home/dev \
    USER=dev \
    SHELL=/bin/bash \
    LANG=C.UTF-8 \
    LC_ALL=C.UTF-8 \
    TERM=xterm-256color \
    GIT_TERMINAL_PROMPT=0 \
    NPM_CONFIG_PREFIX=/home/dev/.npm-global \
    NPM_CONFIG_UPDATE_NOTIFIER=false \
    PIP_DISABLE_PIP_VERSION_CHECK=1 \
    PYTHONUNBUFFERED=1 \
    PATH="/home/dev/.opencode/bin:/home/dev/.local/share/mise/shims:/home/dev/.local/bin:/home/dev/.npm-global/bin:${PATH}" \
    BASH_ENV=/etc/bash/mise.sh \
    TMPDIR=/home/dev/.tmp \
    BUN_RUNTIME_TRANSPILER_CACHE_PATH=0 \
    OPENCODE_DISABLE_AUTOUPDATE=1 \
    OPENCODE_PORT=4096

USER 1000:1000
WORKDIR /workspace
EXPOSE 4096

STOPSIGNAL SIGTERM
ENTRYPOINT ["/usr/bin/tini", "--", "/usr/local/bin/entrypoint.sh"]
HEALTHCHECK --interval=30s --timeout=10s --start-period=180s --retries=5 \
  CMD ["/usr/local/bin/healthcheck.sh"]

LABEL org.opencontainers.image.title="opencode-box" \
    org.opencontainers.image.description="Rootless Debian workspace running the OpenCode v2 server with persistent mise toolchains."
