# The Rails app on the Ruby version it pins, used as the reference the Blood port is checked
# against (`bin/dx rails`, `bin/dx oracle`). The source tree is mounted, not copied.
# (.devcontainer/Dockerfile is not reused: its Debian bullseye base no longer installs.)
ARG RUBY_VERSION=3.4.13
FROM ruby:${RUBY_VERSION}-slim-bookworm

RUN apt-get update \
  && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
     build-essential curl git libpq-dev libyaml-dev libvips postgresql-client \
  && rm -rf /var/lib/apt/lists/*

ENV BUNDLE_PATH=/bundle
WORKDIR /workspace
