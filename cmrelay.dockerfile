# syntax=docker/dockerfile:1

# Chatmail relay from a signed cmrelay release; build context is this repository.
# To bump: set the version, both sha256 values, and RELAY_COMMIT and MTAIL_VERSION from the
# release's pins.json, after checking both files with the release's signature check.
ARG CMRELAY_VERSION=0.9.0
ARG MTAIL_VERSION=3.4.9

FROM scratch AS installer-amd64
ARG CMRELAY_VERSION
ADD --checksum=sha256:229bab82948106e60ae92cf61f5eed5bd12575384ad92b2e80a5621c13613229 \
    https://github.com/chatmail/cmrelay/releases/download/v${CMRELAY_VERSION}/cmrelay-installer-${CMRELAY_VERSION}-x86_64-linux.run /cmrelay.run

FROM scratch AS installer-arm64
ARG CMRELAY_VERSION
ADD --checksum=sha256:46fc26e0c5aa8dd8a5b586685a749b9b9a65e73beedd975ff9ce7a5f0be77c0b \
    https://github.com/chatmail/cmrelay/releases/download/v${CMRELAY_VERSION}/cmrelay-installer-${CMRELAY_VERSION}-aarch64-linux.run /cmrelay.run

FROM installer-${TARGETARCH} AS installer

# Checked against the sha256 in the release's pins.json after unpacking.
FROM scratch AS mtail
ARG TARGETARCH
ARG MTAIL_VERSION
ADD https://github.com/jaqx0r/mtail/releases/download/v${MTAIL_VERSION}/mtail_${MTAIL_VERSION}_linux_${TARGETARCH}.tar.gz /mtail.tgz

FROM debian:13-slim

ENV LANG=C.UTF-8
ENV TZ=:/etc/localtime
ENV DEBIAN_FRONTEND=noninteractive

# UIDs and GIDs of the cmdeploy image, so its volumes need no chown; created before systemd claims IDs from 999 down.
RUN groupadd -g 996 vmail    && useradd -r -u 996 -g 996 -d /home/vmail vmail \
 && groupadd -g 993 postfix  && useradd -r -u 994 -g 993 -d /home/postfix postfix \
 && groupadd -g 995 iroh     && useradd -r -u 995 -g 995 -d /home/iroh iroh \
 && groupadd -g 102 unbound  && useradd -r -u 101 -g 102 -d /var/lib/unbound -s /usr/sbin/nologin unbound \
 && groupadd -g 104 dovecot  && useradd -r -u 102 -g 104 -d /usr/lib/dovecot -s /usr/sbin/nologin dovecot \
 && groupadd -g 105 dovenull && useradd -r -u 103 -g 105 -d /nonexistent -s /usr/sbin/nologin dovenull \
 && groupadd -g 106 postdrop

# cmrelay uses the host's CA bundle for acmetool and postfix's outgoing TLS.
RUN apt-get update \
    && apt-get install -y --no-install-recommends systemd systemd-sysv ca-certificates \
    && apt-get clean \
    && rm -rf /var/lib/apt/lists/* /tmp/* /var/tmp/*

RUN cd /lib/systemd/system/sysinit.target.wants/ \
    && rm $(ls | grep -v systemd-tmpfiles-setup)

RUN rm -f /lib/systemd/system/multi-user.target.wants/* \
    /etc/systemd/system/*.wants/* \
    /lib/systemd/system/local-fs.target.wants/* \
    /lib/systemd/system/sockets.target.wants/*udev* \
    /lib/systemd/system/sockets.target.wants/*initctl* \
    /lib/systemd/system/basic.target.wants/* \
    /lib/systemd/system/plymouth* \
    /lib/systemd/system/systemd-update-utmp*

# Forward journald to console so `docker compose logs` works
RUN mkdir -p /etc/systemd/journald.conf.d \
    && printf '[Journal]\nForwardToConsole=yes\n' > /etc/systemd/journald.conf.d/95-docker-console.conf

VOLUME [ "/sys/fs/cgroup" ]

RUN --mount=type=bind,from=installer,source=/cmrelay.run,target=/tmp/cmrelay.run \
    sh /tmp/cmrelay.run

# The compose files mount and generate the ini at the cmdeploy image's path.
RUN mkdir -p /etc/chatmail && ln -s /etc/chatmail/chatmail.ini /opt/cmrelay/chatmail.ini

ARG CMRELAY_VERSION
ARG RELAY_COMMIT=30c0b82c40e909829495b105e694cc30360d7778
# The release's pins.json must agree with RELAY_COMMIT and holds the sha256 of the mtail binary.
RUN --mount=type=bind,from=mtail,source=/mtail.tgz,target=/tmp/mtail.tgz \
    python=$(sed -n '1s/^#!//p' /opt/cmrelay/lib/bin/cmrelay) \
    && sha256=$("$python" -c 'import glob, json, platform, sys; \
        pins = json.load(open(glob.glob("/opt/cmrelay/lib/store/*-cmrelay-closure/cmrelay/*/pins.json")[0])); \
        assert pins["RELAY_COMMIT"] == sys.argv[1], "RELAY_COMMIT is not " + pins["RELAY_COMMIT"]; \
        print(pins["MTAIL_ARTIFACTS"][platform.machine()][1])' "$RELAY_COMMIT") \
    && tar -xzOf /tmp/mtail.tgz mtail > /usr/local/bin/mtail \
    && echo "$sha256  /usr/local/bin/mtail" | sha256sum -c \
    && chmod 755 /usr/local/bin/mtail

LABEL org.opencontainers.image.title="chatmail-relay"
LABEL org.opencontainers.image.description="Chatmail Relay Server (cmrelay)"
LABEL org.opencontainers.image.licenses="MIT"
LABEL org.opencontainers.image.version=$CMRELAY_VERSION
LABEL org.opencontainers.image.revision=$RELAY_COMMIT
LABEL org.opencontainers.image.source="https://github.com/chatmail/relay"
LABEL com.chatmail.cmrelay.version=$CMRELAY_VERSION

COPY scripts/cmrelay-init.service /lib/systemd/system/chatmail-init.service
RUN ln -s /lib/systemd/system/chatmail-init.service /etc/systemd/system/multi-user.target.wants/

COPY --chmod=555 scripts/cmrelay-init.sh /chatmail-init.sh
COPY --chmod=555 scripts/cmrelay-healthcheck.sh /healthcheck.sh
COPY --chmod=555 scripts/get_service_logs.sh /usr/local/sbin/get-service-logs

HEALTHCHECK --interval=10s --start-period=180s --timeout=10s --retries=3 \
  CMD /healthcheck.sh

STOPSIGNAL SIGRTMIN+3

ENTRYPOINT ["/lib/systemd/systemd"]

CMD [   "--default-standard-output=journal+console", \
        "--default-standard-error=journal+console" ]
