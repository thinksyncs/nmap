#!/usr/bin/env bash
set -euo pipefail
umask 022
stage=$1 inputs=$2
case "$stage" in
prepare)
    . /etc/os-release
    test "$ID:$VERSION_ID:$(dpkg --print-architecture)" = debian:13:amd64
    cat > /usr/sbin/policy-rc.d <<'POLICY'
#!/bin/sh
exit 101
POLICY
    chmod 755 /usr/sbin/policy-rc.d
    export DEBIAN_FRONTEND=noninteractive
    apt_cfg=(-o Acquire::Retries=1 -o Acquire::http::Timeout=12 -o APT::Update::Error-Mode=any)
    timeout -k 2s 70s apt-get "${apt_cfg[@]}" update >/tmp/qa-apt.log 2>&1 || { tail -15 /tmp/qa-apt.log; exit 1; }
    timeout -k 2s 150s apt-get "${apt_cfg[@]}" -y --no-install-recommends install \
        python3 python3-venv gcc make libc6-dev unzip curl ca-certificates haproxy openssl \
        perl passwd libssh2-1-dev openssh-client "$inputs/package.deb" >/tmp/qa-install.log 2>&1 || { tail -18 /tmp/qa-install.log; exit 1; }
    install -d -m 755 -o nobody -g nogroup /tmp/split
    echo "::notice title=WSL runtime packages::$PRETTY_NAME; $(dpkg-query -W service-camouflage); $(dpkg-query -W python3); $(getconf GNU_LIBC_VERSION)"
    ;;
extract)
    # Debinaries/ZIP and QA originate from checked inputs. Keep the guest independent from host file I/O while services run.
    cd "$inputs"
    sha256sum -c SHA256SUMS >/dev/null
    install -d -m 755 /tmp/split/input /tmp/split/input/wheels
    cp -a wheels/. /tmp/split/input/wheels
    cp -- *.py *.sh *.tsv /tmp/split/input/
    if compgen -G '*.c' >/dev/null; then cp -- *.c /tmp/split/input/; fi
    cp -- basehttp-demo.zip install.sh /tmp/split/input/
    tar --no-same-owner -xzf demo.tar.gz -C /tmp/split
    test -f /tmp/split/demo/camouflage/reference_app.py
    chmod -R a+rX /tmp/split/demo /tmp/split/input
    printf '::notice title=WSL release inputs::ZIP and wheelhouse hashes checked; '
    sha256sum /tmp/split/demo/liblua/lua
    ;;
runtime)
    /tmp/split/demo/liblua/lua -E -v
    timeout -k 1s 10s /usr/bin/python3 -I -B -c 'import os,socket,sys; sock=socket.socket(); sock.bind(("127.0.0.1",0)); print("::notice title=WSL interpreter::",sys.version.split()[0],sock.getsockname()[0],os.uname().release); sock.close()'
    ;;
readme)
    cd /tmp/split/input
    # Same release installer, cached dependencies (no resolver/network access).
    # HOME is a private disposable directory so package tools do not consult personal state.
    homedir=/tmp/split/installer-home
    install -d -m700 -o nobody -g nogroup "$homedir"
    runuser -u nobody -- env HOME="$homedir" PIP_NO_INDEX=1 PIP_FIND_LINKS=/tmp/split/input/wheels PIP_NO_CACHE_DIR=1 \
        PIP_ONLY_BINARY=:all: PIP_DISABLE_PIP_VERSION_CHECK=1 PIP_CONFIG_FILE=/dev/null PIP_NO_INPUT=1 MAKEFLAGS=-j1 \
        timeout -k 3s 95s bash ./install.sh --with-ssh /tmp/split/readme-installed >/tmp/split-install.log 2>&1 || { tail -15 /tmp/split-install.log; exit 1; }
    test -x /tmp/split/readme-installed/liblua/lua
    /tmp/split/readme-installed/.ssh-venv/bin/python -I -c 'import asyncssh; print("::notice title=WSL published installer::completed, installed AsyncSSH",asyncssh.__version__)'
    ;;
*) exit 2 ;;
esac
