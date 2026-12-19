# Docker installation

This repository contains the Docker setup for [chatmail relay](https://github.com/chatmail/relay).

> **Note**
> - Docker support is experimental, CI builds and tests the image automatically, but please report bugs.
> - The image runs [cmrelay](https://github.com/chatmail/cmrelay) in a Debian systemd container with r/w access to `/sys/fs`.
> - It is built for amd64 and arm64; CI tests amd64 only.

### Pre-built image

Pre-built images are available from GitHub Container Registry. CI pushes the `main` branch
and tags each image with the cmrelay version it contains:

```bash
docker pull ghcr.io/chatmail/docker:main            # latest main branch
docker pull ghcr.io/chatmail/docker:cmrelay-1.2.3   # cmrelay release
```

Install instructions follow for use with Docker Compose.

## Prerequisites

### 1. Install Docker and Docker Compose v2

Check your version with:
```bash
docker compose version
```

Install on:
- **Debian 12** via [official install instructions](https://docs.docker.com/engine/install/debian/#install-using-the-repository)
- **Debian 13+** with `apt install docker docker-compose`

### 2. Configure kernel parameters

These must be set on the host, as they cannot be set from the container:

```bash
echo "fs.inotify.max_user_instances=65536" | sudo tee -a /etc/sysctl.d/99-inotify.conf
echo "fs.inotify.max_user_watches=65536" | sudo tee -a /etc/sysctl.d/99-inotify.conf
sudo sysctl --system
```

### 3. Setup DNS records

The following is an example in BIND zone file format with a TTL of 1 hour (3600 seconds).
Substitute `chat.example.org` with your domain and update IP addresses:

```
chat.example.org. 3600 IN A 198.51.100.5
chat.example.org. 3600 IN AAAA 2001:db8::5
www.chat.example.org. 3600 IN CNAME chat.example.org.
mta-sts.chat.example.org. 3600 IN CNAME chat.example.org.
```

## Installation

### Create service directory

Choose one approach:

**Option A: Download compose files directly**

```bash
mkdir -p /srv/chatmail-relay && cd /srv/chatmail-relay
wget https://raw.githubusercontent.com/chatmail/docker/main/docker-compose.yaml
wget https://raw.githubusercontent.com/chatmail/docker/main/docker-compose.override.yaml.example -O docker-compose.override.yaml
```

**Option B: Clone the docker repo**

```bash
git clone https://github.com/chatmail/docker
cd docker
```

### Configure and start

1. Set the fully qualified domain name (use `chat.example.org` or your own domain):

   ```bash
   echo 'MAIL_DOMAIN=chat.example.org' > .env
   ```

   Optionally add a contact address for Let's Encrypt renewal notices:

   ```bash
   echo 'ACME_EMAIL=admin@example.org' >> .env
   ```

   The container generates a `chatmail.ini` with defaults from `MAIL_DOMAIN` on first start.
   To customize chatmail settings, mount your own `chatmail.ini` instead
   (see [Custom chatmail.ini](#custom-chatmailiini) below).

2. Configure local customizations in `docker-compose.override.yaml`:

   By default, all data is stored in docker volumes. You'll likely want to:
   - Create and configure the mail storage location
   - Configure external TLS certificates (if not using auto-generated certs)
   - Customize the website

   See the [Customization](#customization) section for examples.

3. Start the container:

   ```bash
   docker compose up -d
   docker compose logs -f chatmail   # view logs, Ctrl+C to exit
   ```

4. After installation is complete, open `https://chat.example.org` in your browser.

## Testing and finishing

### Test the installation

```bash
pip install cmping
cmping chat.example.org
# alternatively, if you use https://docs.astral.sh/uv/
uvx cmping chat.example.org
```

### Check and extend DNS records

Compare the published DNS records with the ones the relay needs:

```bash
docker exec chatmail cmrelay dns
```

### Check server status

```bash
docker exec chatmail cmrelay status
```

### View logs

```bash
docker exec chatmail journalctl -fu postfix@-
```

## Customization

### Website

Customize the chatmail landing page by mounting a directory with your own website source.

1. Create a directory with your custom website source:

   ```bash
   mkdir -p ./data/www/src
   nano ./data/www/src/index.md
   ```

2. Add the volume mount in `docker-compose.override.yaml`:

   ```yaml
   services:
     chatmail:
       volumes:
         - ./data/www:/opt/chatmail-www
   ```

3. Restart the service:

   ```bash
   docker compose down
   docker compose up -d
   ```

### Custom chatmail.ini

For full control over chatmail settings beyond just `MAIL_DOMAIN`:

1. Extract the generated config from a running container:

   ```bash
   docker cp chatmail:/etc/chatmail/chatmail.ini ./chatmail.ini
   ```

2. Edit `chatmail.ini` as needed.

3. Add the volume mount in `docker-compose.override.yaml`:

   ```yaml
   services:
     chatmail:
       volumes:
         - ./chatmail.ini:/etc/chatmail/chatmail.ini
   ```

4. Restart the container:

   ```bash
   docker compose down && docker compose up -d
   ```

### What survives a restart

On every start, the container runs `cmrelay deploy`, which renders `/etc/postfix`,
`/etc/dovecot` and `/etc/nginx` from `chatmail.ini` again,
so changes made inside the container, for example with `postconf`, are lost.
Only the volumes keep their content.
Thus, put lasting changes into `chatmail.ini`.

### External TLS certificates

If TLS certificates are managed outside the container (e.g., by certbot, acmetool, or Traefik
on the host), mount them into the container and set `TLS_EXTERNAL_CERT_AND_KEY`
in `docker-compose.override.yaml`.

Changed certificates are picked up automatically via inotify. See the examples in
`docker-compose.override.yaml.example` for details.

## Running with Podman

The image also runs under [Podman](https://podman.io/) as a systemd service,
described by a [quadlet](https://docs.podman.io/en/latest/markdown/podman-systemd.unit.5.html) file (Debian >= 13).
Docker and Docker Compose are NOT needed then; the kernel parameters and DNS records above still apply.

1. Install Podman:

   ```bash
   apt install podman
   ```

2. Download the quadlet file and set your domain:

   ```bash
   cd /etc/containers/systemd
   wget https://raw.githubusercontent.com/chatmail/docker/main/chatmail.container
   echo 'MAIL_DOMAIN=chat.example.org' > chatmail.env
   ```

   Optionally add a contact address for Let's Encrypt renewal notices:

   ```bash
   echo 'ACME_EMAIL=admin@example.org' >> chatmail.env
   ```

   Named volumes, such as `chatmail-mail`, keep their data across image updates.
   To keep data in host directories instead, edit `chatmail.container` and use a path as the source, e.g., as `Volume=/srv/chatmail/mail:/home/vmail`.
   Podman does not create host directories, so they must exist before the start.

3. Load the unit and start it:

   ```bash
   systemctl daemon-reload
   systemctl start chatmail
   journalctl -fu chatmail   # view logs
   ```

   Quadlet generates `chatmail.service` from the file, and the `[Install]` section starts it on boot.

Replace `docker` with `podman` in the commands of [Testing and finishing](#testing-and-finishing),
such as `podman exec chatmail cmrelay status`.

`AutoUpdate=registry` lets `podman-auto-update.timer` pull a newer image daily and restart the service.
When the restarted service fails, Podman rolls back to the previous image.
Enable the timer with `systemctl enable --now podman-auto-update.timer`,
and check for updates without applying them with `podman auto-update --dry-run`.

## Migrating from a bare-metal install

If you have an existing bare-metal chatmail installation and want to switch to Docker:

1. Stop all existing services:

   ```bash
   systemctl stop postfix dovecot doveauth nginx opendkim unbound \
     acmetool-redirector filtermail filtermail-incoming chatmail-turn \
     iroh-relay chatmail-metadata lastlogin mtail
   systemctl disable postfix dovecot doveauth nginx opendkim unbound \
     acmetool-redirector filtermail filtermail-incoming chatmail-turn \
     iroh-relay chatmail-metadata lastlogin mtail
   ```

2. Copy your existing `chatmail.ini` and mount it into the container
   (see [Custom chatmail.ini](#custom-chatmailiini) above):

   ```bash
   cp /usr/local/lib/chatmaild/chatmail.ini ./chatmail.ini
   ```

3. Copy persistent data into the `./data/` subdirectories:

   ```bash
   mkdir -p data/dkim data/certs data/mail
   
   # DKIM keys
   cp -a /etc/dkimkeys/* data/dkim/
   
   # TLS certificates
   rsync -a /var/lib/acme/ data/certs/
   ```

   Note that ownership of dkim and acme is adjusted on container start.

   For the mail store and queue directories:

   ```bash
   rsync -a /home/vmail/ data/mail/
   rsync -a /var/spool/postfix/ data/postfix-spool
   ```

   Alternatively, mount them directly by changing the volume
   in `docker-compose.override.yaml`:

   ```yaml
   services:
     chatmail:
       volumes:
         - /home/vmail:/home/vmail
         - /var/spool/postfix:/var/spool/postfix
   ```

   The `./data/` subdirectories for dkim, certs and mail cover all persistent state.
   The postfix queue has its own volume, so queued mail survives
   `docker compose up --force-recreate` and image updates.
   Everything else is regenerated by `cmrelay deploy` on container start.

## Switching from the cmdeploy image

Earlier `main` images ran cmdeploy. The cmrelay image uses the same volumes, user IDs
and `chatmail.ini` mount, so the next pull switches without further steps.
Two things change:

- Changes made inside the container no longer survive a restart,
  see [What survives a restart](#what-survives-a-restart).
- `cmdeploy` commands become `cmrelay` commands, see [Testing and finishing](#testing-and-finishing).

A `CHATMAIL_IMAGE=ghcr.io/chatmail/docker:cmrelay` line in `.env` is no longer needed.

## Development / Contributing

Clone this repository and build the image:

```bash
git clone https://github.com/chatmail/docker
cd docker
docker compose build
```

To move to a new cmrelay release, follow the steps at the top of the `Dockerfile`.
