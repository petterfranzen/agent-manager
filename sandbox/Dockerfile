# Where agent commands run (Hermes connects over SSH). Holds git, gh, gitleaks,
# mise for per-project toolchains, Node with Playwright and a headless Chromium
# (`shoot`), the Impeccable CLI, and the pinned Ponytail, Impeccable and
# frontend-visual-qa skills under /opt/skills (`visual-qa` runs the last).
# No model keys ever live here.
# Everything is pinned; bump versions only once a release is 24 h old.
FROM ubuntu:26.04@sha256:c098726dd9b9733f3e885f8de0ef375206a311b0a317eadc40d347b1115fb944

ARG GITLEAKS_VERSION=8.30.1
ARG MISE_VERSION=2026.10.19
ARG NODE_VERSION=24.22.2
ARG NODE_SHA256=48cc0e21e048790e54c0cf5749c2725005313d652651c40b7a21feb9697aaf75
# Playwright comes from playwright/package-lock.json (npm ci, integrity-checked); the build
# checks the lockfile installs this version (sca-watch reads it here). Bump both together.
ARG PLAYWRIGHT_VERSION=1.64.1
# Its headless Chromium shell: the revision playwright-core 1.64.1 names, and the binary's sha256.
ARG CHROMIUM_SHELL_REVISION=1248
ARG CHROMIUM_SHELL_SHA256=4fa61f0ba0b4f89b7bec242c32ca16d3bccf69dbfef0651924a9ba8fede5f9d6
# Every apt package (ours and Playwright's browser libraries) comes from this dated
# snapshot of the Ubuntu archive. Bump it with the base image, to a date at least 24 h old.
ARG UBUNTU_SNAPSHOT=20261130T000000Z
# Ponytail v5.3.3; the build checks the tag still points at this commit.
ARG PONYTAIL_TAG=v5.3.3
ARG PONYTAIL_COMMIT=7801d061243d7b753bad0e0b3c057cd250b11755
# Impeccable: the CLI comes from impeccable/package-lock.json (npm ci, integrity-checked,
# its engine included) and the build checks it installs this version. Its skill files
# come from the same release's tag, checked against this commit. Bump all three together.
ARG IMPECCABLE_VERSION=4.13.0
ARG IMPECCABLE_TAG=skill-v4.13.0
ARG IMPECCABLE_COMMIT=ffa209d130a8f7dd46f63b461d26c7d3f0a32911
# frontend-visual-qa (daymade/claude-code-skills, MIT): the same commit as the copy in
# .claude/skills/frontend-visual-qa (its VENDORED.md has the review). Re-review before a bump.
ARG FVQA_COMMIT=2a10ed03cc923d7a1fb1249fdc2ffbedb6b1092b

# The snapshot is served over HTTPS, so the CA bundle comes first, from the release
# pocket (fixed since release; apt checks it against the archive's signing key). Then
# the snapshot stays configured for every later apt call, Playwright's included.
RUN set -eu; export DEBIAN_FRONTEND=noninteractive \
 && apt-get update \
 && apt-get install -y --no-install-recommends -t "$(. /etc/os-release && echo "$VERSION_CODENAME")" ca-certificates \
 && printf 'APT::Snapshot "%s";\n' "${UBUNTU_SNAPSHOT}" > /etc/apt/apt.conf.d/50section9-snapshot \
 && apt-get update \
 && apt-get upgrade -y \
 && apt-get install -y --no-install-recommends \
      openssh-server ca-certificates curl git gh build-essential pkg-config \
      python3 python3-venv unzip xz-utils jq util-linux \
 && rm -rf /var/lib/apt/lists/*

# gitleaks and mise: release binaries, checksum-verified.
RUN set -eu; cd /tmp \
 && curl -fsSLO "https://github.com/gitleaks/gitleaks/releases/download/v${GITLEAKS_VERSION}/gitleaks_${GITLEAKS_VERSION}_linux_x64.tar.gz" \
 && curl -fsSLO "https://github.com/gitleaks/gitleaks/releases/download/v${GITLEAKS_VERSION}/gitleaks_${GITLEAKS_VERSION}_checksums.txt" \
 && grep " gitleaks_${GITLEAKS_VERSION}_linux_x64.tar.gz\$" "gitleaks_${GITLEAKS_VERSION}_checksums.txt" | sha256sum -c - \
 && tar -xzf "gitleaks_${GITLEAKS_VERSION}_linux_x64.tar.gz" -C /usr/local/bin gitleaks \
 && curl -fsSLO "https://github.com/jdx/mise/releases/download/v${MISE_VERSION}/mise-v${MISE_VERSION}-linux-x64" \
 && curl -fsSLO "https://github.com/jdx/mise/releases/download/v${MISE_VERSION}/SHASUMS256.txt" \
 && grep " \./mise-v${MISE_VERSION}-linux-x64\$\| mise-v${MISE_VERSION}-linux-x64\$" SHASUMS256.txt | sed 's# \./# #' | sha256sum -c - \
 && install -m 0755 "mise-v${MISE_VERSION}-linux-x64" /usr/local/bin/mise \
 && rm -f /tmp/gitleaks_* /tmp/mise-* /tmp/SHASUMS256.txt

# Node (LTS, checksum-verified), Playwright with only the headless Chromium
# shell (smaller and lighter than full Chromium) and its system libraries.
# `shoot` wraps them; see that file. Playwright is installed with `npm ci` from the
# committed lockfile, and linked where `npm install -g` used to put it (NODE_PATH).
ENV PLAYWRIGHT_BROWSERS_PATH=/opt/ms-playwright NODE_PATH=/usr/local/lib/node_modules \
    DO_NOT_TRACK=1
COPY playwright/package.json playwright/package-lock.json /opt/playwright/
RUN set -eu; cd /tmp \
 && curl -fsSLO "https://nodejs.org/dist/v${NODE_VERSION}/node-v${NODE_VERSION}-linux-x64.tar.xz" \
 && echo "${NODE_SHA256}  node-v${NODE_VERSION}-linux-x64.tar.xz" | sha256sum -c - \
 && tar -xJf "node-v${NODE_VERSION}-linux-x64.tar.xz" -C /usr/local --strip-components=1 \
      --exclude='*/doc' --exclude='*/include' --exclude='*/share' --exclude='*/CHANGELOG.md' --exclude='*/README.md' \
 && rm -f "node-v${NODE_VERSION}-linux-x64.tar.xz" \
 && (cd /opt/playwright && npm ci --omit=dev --ignore-scripts --no-fund --no-audit --no-update-notifier) \
 && [ "$(node -p 'require("/opt/playwright/node_modules/playwright/package.json").version')" = "${PLAYWRIGHT_VERSION}" ] \
 && ln -s /opt/playwright/node_modules/playwright /usr/local/lib/node_modules/playwright \
 && ln -s /opt/playwright/node_modules/playwright-core /usr/local/lib/node_modules/playwright-core \
 && ln -s /opt/playwright/node_modules/playwright/cli.js /usr/local/bin/playwright \
 && grep -q '"revision": "'"${CHROMIUM_SHELL_REVISION}"'"' /opt/playwright/node_modules/playwright-core/browsers.json \
 && apt-get update \
 && DEBIAN_FRONTEND=noninteractive playwright install --with-deps --only-shell chromium \
 && echo "${CHROMIUM_SHELL_SHA256}  /opt/ms-playwright/chromium_headless_shell-${CHROMIUM_SHELL_REVISION}/chrome-headless-shell-linux64/chrome-headless-shell" | sha256sum -c - \
 && rm -rf /var/lib/apt/lists/* /root/.npm /tmp/* \
 # For tools that start the browser themselves: the container has no
 # user namespaces for Chromium's own sandbox, and /dev/shm is only 64 MB.
 && printf '#!/bin/sh\nexec %s --no-sandbox --disable-dev-shm-usage --disable-gpu "$@"\n' \
      "$(find /opt/ms-playwright -type f -name chrome-headless-shell | head -1)" > /usr/local/bin/chromium-headless-shell \
 && chmod 0755 /usr/local/bin/chromium-headless-shell \
 && chromium-headless-shell --version \
 # SSH sessions don't get the image's ENV; pam_env gives them these.
 && printf '%s\n' "PLAYWRIGHT_BROWSERS_PATH=/opt/ms-playwright" "NODE_PATH=/usr/local/lib/node_modules" \
      "DO_NOT_TRACK=1" >> /etc/environment
COPY --chmod=0755 shoot /usr/local/bin/shoot
COPY --chmod=0755 shoot.cjs /usr/local/lib/shoot/

# Ponytail's skills (MIT), read-only, at a pinned commit. Only the skill files:
# its Hermes plugin would inject its rules into every agent's every turn, and
# its mode switch is gateway-wide (Ishikawa, SEC-19).
RUN set -eu; git clone -q --depth 1 --branch "${PONYTAIL_TAG}" https://github.com/DietrichGebert/ponytail /tmp/ponytail \
 && [ "$(git -C /tmp/ponytail rev-parse HEAD)" = "${PONYTAIL_COMMIT}" ] \
 && mkdir -p /opt/skills \
 && cp -r /tmp/ponytail/skills /opt/skills/ponytail && cp /tmp/ponytail/LICENSE /opt/skills/ponytail/ \
 && echo "ponytail ${PONYTAIL_TAG} ${PONYTAIL_COMMIT}" > /opt/skills/ponytail/VERSION \
 && rm -rf /tmp/ponytail

# Impeccable (Apache-2.0), for UI audit and critique: the CLI and its skill files,
# read-only, next to Ponytail. Never under ~/.hermes: Hermes's SSH file sync pushes
# that tree and pulls it back, and Impeccable's root-owned skill there made every
# sync fail and resend it (1 Nov, section9-hq #35). We never run `impeccable install`,
# so no hooks are written. Telemetry and update checks are off; the browser is the
# wrapper above, and SSH sessions get these through pam_env.
ENV IMPECCABLE_NO_TELEMETRY=1 IMPECCABLE_NO_UPDATE_CHECK=1 \
    IMPECCABLE_BROWSER=/usr/local/bin/chromium-headless-shell IMPECCABLE_SKILL_DIR=/opt/skills/impeccable
COPY impeccable/package.json impeccable/package-lock.json /opt/impeccable/
RUN set -eu; (cd /opt/impeccable && npm ci --omit=dev --ignore-scripts --no-fund --no-audit --no-update-notifier) \
 && [ "$(node -p 'require("/opt/impeccable/node_modules/impeccable/package.json").version')" = "${IMPECCABLE_VERSION}" ] \
 && ln -s /opt/impeccable/node_modules/impeccable/cli/bin/cli.js /usr/local/bin/impeccable \
 && git clone -q --depth 1 --branch "${IMPECCABLE_TAG}" https://github.com/pbakaus/impeccable /tmp/impeccable \
 && [ "$(git -C /tmp/impeccable rev-parse HEAD)" = "${IMPECCABLE_COMMIT}" ] \
 && cp -r /tmp/impeccable/.hermes/skills/impeccable /opt/skills/impeccable \
 && cp /tmp/impeccable/LICENSE /opt/skills/impeccable/ \
 && echo "impeccable ${IMPECCABLE_TAG} ${IMPECCABLE_COMMIT}" > /opt/skills/impeccable/VERSION \
 && rm -rf /tmp/impeccable /root/.npm \
 && printf '%s\n' "IMPECCABLE_NO_TELEMETRY=1" "IMPECCABLE_NO_UPDATE_CHECK=1" \
      "IMPECCABLE_BROWSER=/usr/local/bin/chromium-headless-shell" \
      "IMPECCABLE_SKILL_DIR=/opt/skills/impeccable" >> /etc/environment

# frontend-visual-qa (MIT), for visual QA of every UI change (Petter, 7 Dec): only
# SKILL.md, scripts/ and references/, read-only, at the pinned commit. Its scripts import
# Playwright from next to themselves, so node_modules links to the sandbox's install.
# `visual-qa` runs its layout sweep under the browser lock.
RUN set -eu; git init -q /tmp/fvqa \
 && git -C /tmp/fvqa fetch -q --depth 1 https://github.com/daymade/claude-code-skills "${FVQA_COMMIT}" \
 && git -C /tmp/fvqa checkout -q FETCH_HEAD \
 && [ "$(git -C /tmp/fvqa rev-parse HEAD)" = "${FVQA_COMMIT}" ] \
 && mkdir -p /opt/skills/frontend-visual-qa \
 && cp -r /tmp/fvqa/frontend-visual-qa/SKILL.md /tmp/fvqa/frontend-visual-qa/scripts \
      /tmp/fvqa/frontend-visual-qa/references /opt/skills/frontend-visual-qa/ \
 && cp /tmp/fvqa/LICENSE /opt/skills/frontend-visual-qa/ \
 && echo "frontend-visual-qa ${FVQA_COMMIT}" > /opt/skills/frontend-visual-qa/VERSION \
 && ln -s /opt/playwright/node_modules /opt/skills/frontend-visual-qa/node_modules \
 && rm -rf /tmp/fvqa
COPY --chmod=0755 visual-qa /usr/local/bin/visual-qa

# Non-root agent user, no sudo. Key-only SSH, no root login, no forwarding.
RUN useradd -m -u 10001 -s /bin/bash agent \
 # '*' = no password but not locked; sshd may refuse key logins to locked ('!') accounts.
 && usermod -p '*' agent \
 && mkdir -p /run/sshd /etc/ssh/authorized_keys \
 && printf '%s\n' \
      'PasswordAuthentication no' 'KbdInteractiveAuthentication no' 'PermitRootLogin no' \
      'AuthorizedKeysFile /etc/ssh/authorized_keys/%u' 'AllowUsers agent' \
      'AllowTcpForwarding no' 'X11Forwarding no' 'PermitTunnel no' \
      'HostKey /etc/ssh/hostkeys/ssh_host_ed25519_key' \
      > /etc/ssh/sshd_config.d/agent.conf

# Git identity, credential helper and the pre-push hook live in root-owned system
# config (/etc/gitconfig, /etc/git-hooks), so the agent user cannot edit them.
# An address on Petter's own domain with no GitHub account behind it, so no
# stranger's account is credited (a ...@users.noreply.github.com address is).
RUN git config --system user.name "Section 9 agent" \
 && git config --system user.email "agents@sectionnine.dev" \
 && git config --system credential.helper store \
 && git config --system core.hooksPath /etc/git-hooks \
 && chmod 0644 /etc/gitconfig
COPY --chmod=0755 pre-push /etc/git-hooks/pre-push

USER agent
RUN echo 'eval "$(mise activate bash)"' >> ~/.bashrc \
 && mkdir -p ~/work ~/.config/gh
# No skills under ~/.hermes: Hermes's SSH file sync owns that tree. Impeccable's
# root-owned 22 MB skill there made every sync fail and resend it (1 Nov); the
# agents' skills live under /opt/skills instead.
USER root

COPY --chmod=0755 entrypoint.sh /usr/local/bin/entrypoint.sh
# Agents report on their own section9-hq issues with it (uses the GitHub token).
COPY --chmod=0755 s9-task /usr/local/bin/s9-task
EXPOSE 22
ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
