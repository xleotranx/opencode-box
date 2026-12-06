# opencode-box: a rootless Debian workspace running the OpenCode v2 server.
# You talk to it from the browser or the OpenCode app; it edits code and pushes to git.
FROM node:26-bookworm-slim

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

# Non-root user "dev" (reuses the node image's uid/gid 1000, no sudo),
# pre-owned volume mountpoints, OpenCode symlink (dangling until first start
# installs into /home/dev), and interactive bash mise activation.
RUN usermod -l dev -d /home/dev -m -s /bin/bash node \
  && groupmod -n dev node \
  && mkdir -p /workspace /home/dev/.local/bin /home/dev/.local/share/mise/shims /home/dev/.npm-global /home/dev/.cache/opencode-box \
  && install -d -m 755 /etc/bash /etc/mise /etc/opencode \
  && ln -s /tmp /home/dev/.tmp \
  && chown -Rh dev:dev /home/dev /workspace \
  && chmod 0700 /home/dev \
  && ln -sf /home/dev/.opencode/bin/opencode /usr/local/bin/opencode \
  && printf '\n[ -r /etc/bash/mise.sh ] && . /etc/bash/mise.sh\n' >> /etc/bash.bashrc

COPY --chmod=644 rootfs/etc/bash/mise.sh /etc/bash/mise.sh
COPY --chmod=644 rootfs/etc/profile.d/opencode-box.sh /etc/profile.d/opencode-box.sh
COPY --chmod=644 rootfs/etc/gitconfig /etc/gitconfig
COPY --chmod=644 rootfs/etc/mise/config.toml /etc/mise/config.toml
COPY --chmod=644 rootfs/etc/opencode/opencode.json /etc/opencode/opencode.json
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
    PATH="/home/dev/.local/share/mise/shims:/home/dev/.local/bin:/home/dev/.npm-global/bin:${PATH}" \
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
