#!/bin/bash

set -euo pipefail
# /opt/cmrelay/chatmail.ini links here, and a mount on either path lands here.
CHATMAIL_INI=/etc/chatmail/chatmail.ini

if [ -z "${MAIL_DOMAIN:-}" ]; then
    echo "[ERROR] Environment variable 'MAIL_DOMAIN' must be set!" >&2
    exit 1
fi

# cmrelay seeds its own pages when www-src is missing, so link only a mounted source.
if [ -d /opt/chatmail-www/src ]; then
    ln -sfn /opt/chatmail-www/src /opt/cmrelay/www-src
fi

if [ ! -f "$CHATMAIL_INI" ]; then
    cmrelay init "$MAIL_DOMAIN"
fi

# Auto-detect IPv6: if the host has no IPv6 connectivity, set disable_ipv6
# in the ini so dovecot/postfix/nginx bind to IPv4 only.
# Uses network_mode:host so /proc/net/if_inet6 reflects the host's stack.
if [ ! -e /proc/net/if_inet6 ]; then
    if grep -q '^disable_ipv6 = False' "$CHATMAIL_INI"; then
        sed -i 's/^disable_ipv6 = False/disable_ipv6 = True/' "$CHATMAIL_INI"
        echo "[INFO] IPv6 not available, set disable_ipv6 = True"
    fi
fi

# Inject external TLS paths from env var unless defined in chatmail.ini
if [ -n "${TLS_EXTERNAL_CERT_AND_KEY:-}" ]; then
    if ! grep -q '^tls_external_cert_and_key' "$CHATMAIL_INI"; then
        echo "tls_external_cert_and_key = $TLS_EXTERNAL_CERT_AND_KEY" >> "$CHATMAIL_INI"
    fi
fi

# Inject ACME contact email from env var unless defined in chatmail.ini.
if [ -n "${ACME_EMAIL:-}" ]; then
    if ! grep -q '^acme_email' "$CHATMAIL_INI"; then
        echo "acme_email = $ACME_EMAIL" >> "$CHATMAIL_INI"
    fi
fi

# Data from a bare-metal host carries its own UIDs; the image pins those of the cmdeploy image.
# Only recurse when the top-level dir is mis-owned, can be slow on large mailstores.
for owned in /home/vmail:vmail /etc/dkimkeys:opendkim; do
    dir=${owned%%:*} user=${owned##*:}
    if [ -d "$dir" ] && [ "$(stat -c %U "$dir")" != "$user" ]; then
        echo "[INFO] Fixing $dir ownership"
        chown -R "$user:$user" "$dir"
    fi
done

# Skip DNS check for IP addresses and underscore domains (cmlxc local domains)
SKIP_DNS=""
if [[ "$MAIL_DOMAIN" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]] \
    || [[ "$MAIL_DOMAIN" =~ : ]] \
    || [[ "$MAIL_DOMAIN" =~ _ ]]; then
    SKIP_DNS="--skip-dns-check"
fi

# Docker/Podman bind-mounts resolv.conf, so cmrelay's rename onto it fails with EBUSY. 
# Workaround: Writing the content in place makes cmrelay leave the file alone.
printf 'nameserver 127.0.0.1\nnameserver 9.9.9.9\n' > /etc/resolv.conf

cmrelay deploy -y $SKIP_DNS

# Signal success to Docker healthcheck
touch /run/chatmail-init.done
