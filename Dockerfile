# Copyright (c) 2020 Fluent Networks Inc & AUTHORS All rights reserved.
# Use of this source code is governed by a BSD-style
# license that can be found in the LICENSE file.

############################################################################
#
# WARNING: Tailscale is not yet officially supported in Docker,
# Kubernetes, etc.
#
# It might work, but we don't regularly test it, and it's not as polished as
# our currently supported platforms. This is provided for people who know
# how Tailscale works and what they're doing.
#
# Our tracking bug for officially support container use cases is:
#    https://github.com/tailscale/tailscale/issues/504
#
# Also, see the various bugs tagged "containers":
#    https://github.com/tailscale/tailscale/labels/containers
#
############################################################################

FROM golang:1.26-alpine AS build-env

WORKDIR /go/src/tailscale

# Copy only what's needed for dependency resolution first
COPY tailscale/go.mod tailscale/go.sum ./
RUN go mod download

# UPX removed: compressed binaries fail to exec in RouterOS container (exit 255)

# Skip pre-building dependencies to reduce build time and layer size
# Copy the source code
COPY tailscale/. .

# Build arguments for versioning
ARG VERSION_LONG=""
ENV VERSION_LONG=$VERSION_LONG
ARG VERSION_SHORT=""
ENV VERSION_SHORT=$VERSION_SHORT
ARG VERSION_GIT_HASH=""
ENV VERSION_GIT_HASH=$VERSION_GIT_HASH
ARG TARGETARCH

# Build tailscale binaries with optimized flags and strip all symbols
# Use -trimpath to remove file system paths from the resulting binary
# Build a single combined binary: tailscaled with the CLI linked in via the
# ts_include_cli build tag. The `tailscale` CLI is provided by a symlink in the
# runtime stage (tailscaled dispatches to the CLI when argv[0] basename is
# "tailscale"). Halves the on-flash footprint vs shipping two binaries.
# NOTE: current Tailscale renamed the version stamp symbols to
# version.longStamp / version.shortStamp. Using the old Long/Short/GitCommit
# names makes the -X flags no-ops and the binary reports "-ERR-BuildInfo".
RUN GOARCH=$TARGETARCH CGO_ENABLED=0 go install -tags ts_include_cli -trimpath -ldflags="-w -s \
      -X tailscale.com/version.longStamp=$VERSION_LONG \
      -X tailscale.com/version.shortStamp=$VERSION_SHORT" \
      -v ./cmd/tailscaled

# UPX compression removed for RouterOS container compatibility

# Create a minimal Alpine image for the final stage
FROM alpine:3.20 AS runtime

# Add labels for better identification
LABEL org.opencontainers.image.title="Tailscale for MikroTik"
LABEL org.opencontainers.image.description="Lightweight Tailscale container for MikroTik routers (~60MB, UPX-free for RouterOS compatibility)"
LABEL org.opencontainers.image.source="https://github.com/fluent-networks/tailscale-mikrotik"
LABEL org.opencontainers.image.vendor="Fluent Networks"

# Install only the absolute minimum required packages in a single layer
RUN apk add --no-cache \
    ca-certificates \
    iptables \
    ip6tables \
    iproute2-minimal \
    && mkdir -p /dev/net \
    && mknod /dev/net/tun c 10 200 \
    && chmod 600 /dev/net/tun \
    # Remove unnecessary files to reduce size
    && rm -rf /usr/share/man /usr/share/doc /tmp/* /var/tmp/* /var/cache/apk/* \
    && rm -rf /etc/init.d /etc/conf.d /etc/logrotate.d /etc/udhcpd \
    && rm -rf /lib/firmware /lib/modules /media /mnt /opt /srv \
    && rm -rf /usr/lib/modules-load.d /usr/lib/systemd /usr/lib/udev \
    # Strip binaries to reduce size
    && find /sbin /usr/sbin /bin /usr/bin -type f -exec strip --strip-all {} \; 2>/dev/null || true

# Copy only the necessary binaries from the build stage
COPY --from=build-env /go/bin/tailscaled /usr/local/bin/
# tailscale CLI is the same binary; dispatched by argv[0] basename
RUN ln -sf tailscaled /usr/local/bin/tailscale
COPY tailscale.sh /usr/local/bin/

# Set proper permissions
RUN chmod +x /usr/local/bin/tailscale.sh

# Create necessary directories with minimal permissions
RUN mkdir -p /var/run/tailscale /var/cache/tailscale /var/lib/tailscale

# Set up the runtime environment
ENV PATH="/usr/local/bin:/usr/bin:/bin:/sbin:/usr/sbin"

# Expose the tailscale port
EXPOSE 41641/udp

# Set the entrypoint
ENTRYPOINT ["/usr/local/bin/tailscale.sh"]
