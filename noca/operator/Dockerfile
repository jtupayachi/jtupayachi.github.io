FROM ubuntu:24.04

ENV DEBIAN_FRONTEND=noninteractive

RUN apt-get update && apt-get install -y --no-install-recommends \
    docker.io \
    e2fsprogs \
    iptables \
    kmod \
    ca-certificates \
    curl \
    tar \
    gzip \
    lsof \
    jq \
    git \
    openssh-client \
    sudo \
    python3 \
    python3-secretstorage \
    python3-cryptography \
    dbus-x11 \
    gnome-keyring \
    libsecret-1-0 \
    libsecret-tools \
    procps \
    iproute2 \
    netcat-openbsd \
    && rm -rf /var/lib/apt/lists/*

# Install Cosign v3 (for NOCA container signature verification)
RUN curl -fsSL -o /usr/local/bin/cosign \
      "https://github.com/sigstore/cosign/releases/download/v3.1.7/cosign-linux-amd64" \
    && chmod +x /usr/local/bin/cosign \
    && /usr/local/bin/cosign version

# Install official NVIDIA NOCA CLI v0.0.2
ARG NOCA_TAG=v0.0.2
RUN curl -fsSL "https://github.com/NVIDIA/NOCA/releases/download/${NOCA_TAG}/noca_0.0.2_linux_amd64.tar.gz" \
    | tar -xz -C /usr/local/bin noca \
    && chmod +x /usr/local/bin/noca \
    && /usr/local/bin/noca version

# Configure built-in ubuntu user (uid=1000) as NOCA non-root operator
RUN usermod -aG docker,sudo ubuntu \
    && echo "ubuntu ALL=(ALL) NOPASSWD:ALL" > /etc/sudoers.d/90-ubuntu-nopasswd \
    && chmod 0440 /etc/sudoers.d/90-ubuntu-nopasswd

COPY entrypoint.sh /usr/local/bin/entrypoint.sh
COPY noca-ctl /usr/local/bin/noca-ctl
COPY systemctl-shim.py /usr/local/bin/systemctl
RUN chmod +x /usr/local/bin/entrypoint.sh /usr/local/bin/noca-ctl /usr/local/bin/systemctl

ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
