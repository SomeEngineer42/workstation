# Standard command-line tools for a machine that has only Docker.
# common/bin/tools builds and runs this; .devcontainer/ uses it for VS Code.
#
# Nothing is pinned, on purpose: `tools --update` rebuilds with --pull and
# --no-cache, so every tool moves to its current release. To add a tool, add
# it here, and to the version list in common/bin/tools.
FROM public.ecr.aws/aws-cli/aws-cli:latest AS aws
FROM docker:cli AS docker

FROM node:24-trixie-slim

# AWS CLI v2 and the Docker CLI come from their official images, which cover
# amd64 and arm64. Debian's awscli is too old for `aws login` (needs 2.32).
COPY --from=aws /usr/local/aws-cli /usr/local/aws-cli
RUN ln -s /usr/local/aws-cli/v2/current/bin/aws /usr/local/bin/aws \
 && ln -s /usr/local/aws-cli/v2/current/bin/aws_completer /usr/local/bin/aws_completer
COPY --from=docker /usr/local/bin/docker /usr/local/bin/docker
COPY --from=docker /usr/local/libexec/docker/cli-plugins /usr/local/libexec/docker/cli-plugins

# gh comes from GitHub's own apt repo; Debian's lags.
ADD --chmod=644 https://cli.github.com/packages/githubcli-archive-keyring.gpg /etc/apt/keyrings/githubcli.gpg
RUN apt-get update \
 && apt-get install -y --no-install-recommends ca-certificates \
 && echo "deb [signed-by=/etc/apt/keyrings/githubcli.gpg] https://cli.github.com/packages stable main" \
      > /etc/apt/sources.list.d/github-cli.list \
 && apt-get update \
 && apt-get install -y --no-install-recommends \
      bash-completion bind9-dnsutils curl file gh git git-lfs iputils-ping jq less \
      openssh-client procps python3 python3-venv ripgrep rsync shellcheck \
      unzip vim-tiny xz-utils zip \
 && rm -rf /var/lib/apt/lists/*

# Drives a repo's own devcontainer without VS Code (`tools --docker devcontainer up ...`).
RUN npm install --global @devcontainers/cli && npm cache clean --force

COPY --chmod=755 entrypoint.sh /usr/local/bin/tools-entrypoint
ENV EDITOR=vi PAGER=less
ENTRYPOINT ["tools-entrypoint"]
CMD ["bash"]
