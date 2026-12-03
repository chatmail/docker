# syntax=docker/dockerfile:1

# Chatmail relay from a signed cmrelay release; build context is this repository.
# To bump: set the version, both sha256 values, and RELAY_COMMIT and MTAIL_VERSION from the
# release's pins.json, after checking both files with the release's signature check.
ARG CMRELAY_VERSION=0.6.0
ARG MTAIL_VERSION=3.4.9

FROM scratch AS installer-amd64
ARG CMRELAY_VERSION
ADD --checksum=sha256:3fd6af97d534145223d5992f809d6d84b21cf517f744e83a9a7d605061ba2622 \
    https://github.com/hpk42/cmrelay/releases/download/v${CMRELAY_VERSION}/cmrelay-installer-${CMRELAY_VERSION}-x86_64-linux.run /cmrelay.run

FROM scratch AS installer-arm64
ARG CMRELAY_VERSION
ADD --checksum=sha256:eea862e8d1feab0bfa4eccc9ecde598ff4261e8721987db1398dbc92b068b810 \
    https://github.com/hpk42/cmrelay/releases/download/v${CMRELAY_VERSION}/cmrelay-installer-${CMRELAY_VERSION}-aarch64-linux.run /cmrelay.run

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
 && groupadd -g 994 opendkim && useradd -r -u 999 -g 994 -d /home/opendkim opendkim \
 && groupadd -g 993 postfix  && useradd -r -u 994 -g 993 -G opendkim -d /home/postfix postfix \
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
ARG RELAY_COMMIT=8a7dcba595b397473b6db7637876f1b79fd22bb5
ARG BUILD_DATE=""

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
LABEL org.opencontainers.image.created=$BUILD_DATE
LABEL com.chatmail.cmrelay.version=$CMRELAY_VERSION

ARG CHATMAIL_INIT_SERVICE_PATH=/lib/systemd/system/chatmail-init.service
COPY scripts/chatmail-init.service "$CHATMAIL_INIT_SERVICE_PATH"
RUN ln -sf "$CHATMAIL_INIT_SERVICE_PATH" "/etc/systemd/system/multi-user.target.wants/chatmail-init.service"

COPY --chmod=555 scripts/cmrelay-init.sh /chatmail-init.sh
COPY --chmod=555 scripts/entrypoint.sh /entrypoint.sh
COPY --chmod=555 scripts/cmrelay-healthcheck.sh /healthcheck.sh
COPY --chmod=555 scripts/get_service_logs.sh /usr/local/sbin/get-service-logs

HEALTHCHECK --interval=10s --start-period=180s --timeout=10s --retries=3 \
  CMD /healthcheck.sh

STOPSIGNAL SIGRTMIN+3

ENTRYPOINT ["/entrypoint.sh"]

CMD [   "--default-standard-output=journal+console", \
        "--default-standard-error=journal+console" ]
