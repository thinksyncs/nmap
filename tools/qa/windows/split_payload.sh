#!/usr/bin/env bash
# Produce the shared CI input for Debian 13 amd64 WSL1 protocol workers.
set -euo pipefail
if [[ $# != 1 || -z $1 ]]; then
  echo "Usage: bash split_payload.sh NEW_OR_EMPTY_OUTPUT_DIRECTORY" >&2
  exit 2
fi
mkdir -p -- "$1"
out=$(realpath -- "$1")
[[ -z $(find "$out" -mindepth 1 -maxdepth 1 -print -quit) ]] || { echo "Output directory must be empty" >&2; exit 2; }
work=$(mktemp -d)
container=''
cleanup() {
  if [[ -n $container ]]; then docker rm -f "$container" >/dev/null || true; fi
  rm -rf -- "$work"
}
trap cleanup EXIT
mkdir "$work"/{input,result} "$work/input/wheels"
cd "$work/input"
rev=d56847387682fdf250f397caf9f34843cf462ae6
release="https://raw.githubusercontent.com/thinksyncs/nmap/$rev/camouflage/downloads"
fetch() { curl -qfsSL --proto '=https' --proto-redir '=https' --retry 3 --connect-timeout 15 --max-time 120 "$1" -o "$2"; }
echo "Fetching published HTTP/SSH demo from thinksyncs/nmap commit $rev"
fetch "$release/basehttp-demo.zip" basehttp-demo.zip
fetch "$release/install.sh" install.sh
sha256sum -c <<'SUMS'
0f41793cae7cfe59e945eca0320905fc58b706fe3eb070661cfd8a0966ec65fb  basehttp-demo.zip
ac48154834b6539838b97ec827fba240a80745d30f4306acebbe8794834ba6a7  install.sh
SUMS

# Exact PyPI wheel names+digests for CPython 3.13, glibc x86_64. pip itself is
# included so a worker may bootstrap even a venv created with --without-pip.
while read -r package version wheel hash; do
  fetch "https://pypi.org/pypi/$package/$version/json" "$work/pypi.json"
  url=$(jq -er --arg name "$wheel" --arg sha "$hash" '
    [.urls[] | select(.filename == $name and .digests.sha256 == $sha) | .url]
    | if length == 1 then .[0] else error("wheel does not match pinned PyPI metadata") end
    | select(startswith("https://files.pythonhosted.org/"))' "$work/pypi.json")
  fetch "$url" "wheels/$wheel"
  printf '%s  wheels/%s\n' "$hash" "$wheel" | sha256sum -c
done <<'WHEELS'
asyncssh 2.24.2 asyncssh-2.24.2-py3-none-any.whl 2e580c8a03a39f1d0e02b29b9cfd0a26ef8f0fd1c262dc5305ecd0e9a80d7db8
cryptography 48.0.1 cryptography-48.0.1-cp311-abi3-manylinux_2_34_x86_64.whl 0ee6ea481db1ab889cba043ec1eda17bb9c1ea79db6722f779c3667f9f70322f
cffi 2.0.0 cffi-2.0.0-cp313-cp313-manylinux2014_x86_64.manylinux_2_17_x86_64.whl c8d3b5532fc71b7a77c09192b4a5a200ea992702734a2e9279a37f2478236f26
typing-extensions 4.15.0 typing_extensions-4.15.0-py3-none-any.whl f0fa19c6845758ab08074a0cfa8b7aecb71c999ca73d62883bc25cc018c4e548
pycparser 2.23 pycparser-2.23-py3-none-any.whl e5c6e8d3fbad53479cab09ac03729e0a9faf2bee3db8208a550daf5af81a5934
pip 25.1.1 pip-25.1.1-py3-none-any.whl 2913a38a2abf4ea6b64ab507bd9e967f3b53dc1ede74b01b0931e1ce548751af
WHEELS

cat > inside.sh <<'INSIDE'
#!/usr/bin/env bash
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive
apt-get -o APT::Update::Error-Mode=any -o Acquire::Retries=3 update -qq
apt-get -o Acquire::Retries=3 install -y --no-install-recommends gcc make libc6-dev unzip python3 python3-venv
source /etc/os-release
[[ $VERSION_ID == 13 && $(dpkg --print-architecture) == amd64 ]]
python3 -c 'import sys; assert sys.version_info[:2] == (3, 13); print(sys.version)'
dpkg-query -W gcc make libc6 python3
mkdir /payload-output /fixture
cd /payload-input
# Installer builds the bundled Lua and runs the published Lua profile tests.
bash install.sh /fixture/demo
[[ $(cat /fixture/demo/camouflage/requirements-ssh.txt) == 'asyncssh==2.24.2' ]]
/fixture/demo/liblua/lua -v
tar --sort=name --mtime=@0 --owner=0 --group=0 --numeric-owner -C /fixture -cf - demo | gzip -n > /payload-output/demo.tar.gz
cp -r wheels /payload-output/
export PIP_NO_INDEX=1 PIP_DISABLE_PIP_VERSION_CHECK=1 PIP_CONFIG_FILE=/dev/null
python3 -m venv --without-pip /fixture/validation
PYTHONPATH=/payload-input/wheels/pip-25.1.1-py3-none-any.whl /fixture/validation/bin/python -m pip install --ignore-installed --no-cache-dir --no-index --find-links=/payload-input/wheels pip==25.1.1 -r /fixture/demo/camouflage/requirements-ssh.txt
/fixture/validation/bin/python -m pip check
/fixture/validation/bin/python -m pip freeze --all
/fixture/validation/bin/python -B /fixture/demo/camouflage/ssh_service.py --help >/dev/null
cd /payload-output
sha256sum demo.tar.gz wheels/*.whl > SHA256SUMS
sha256sum -c SHA256SUMS
INSIDE

image=debian:trixie-slim
docker pull --platform linux/amd64 "$image"
image_id=$(docker image inspect --format '{{.Id}}' "$image")
docker image inspect --format 'Builder {{.Id}} {{json .RepoDigests}}' "$image"
container=$(docker create --platform linux/amd64 "$image_id" /bin/bash /payload-input/inside.sh)
docker cp "$work/input" "$container:/payload-input"
docker start -a "$container"
[[ $(docker inspect -f '{{.State.ExitCode}}' "$container") == 0 ]]
docker cp "$container:/payload-output/." "$work/result/"
(cd "$work/result" && sha256sum --check SHA256SUMS)
cp -r "$work/result/." "$out/"
printf 'Verified portable CI payload in %s\n' "$out"
