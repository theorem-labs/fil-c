#!/bin/bash
# OSSV-1385: rehearse the build jobs of .github/workflows/ossv-toolchain-layer.yaml on this machine, in the runner's
# distribution: build the layer of a commit twice, each time in a new container of an Ubuntu 24.04 image at the
# runner's paths, then compare the two layers with ossv/compare-toolchain-layers.sh, as the job compare does.
#
#   ossv-1385/ci_rehearsal.sh <git repository> <commit> <out dir>
#
# <git repository> holds <commit> (a full SHA); the containers read it, mounted read-only. <out dir> must not exist; it
# gets a/ and b/, each with the artifact of its build (filc-layer.tar.gz, filc-layer.tar.gz.sha256, host.txt), the
# build's output (build.log) and /usr/bin/time -v's (time.txt). Each container, as the job build does:
#   - installs the tools of the runner image that the build uses (build-essential, clang, cmake, python3, ruby, git)
#     and the packages of the job's apt step, read from the workflow file;
#   - as the user runner (uid 1001), fetches the commit with a depth of 1 and --filter=blob:none, checks out the
#     directories of the job's sparse-checkout (read from the workflow file) in
#     /home/runner/work/fil-c/fil-c, and sets origin to
#     https://github.com/theorem-labs/fil-c, as actions/checkout does;
#   - runs ossv/ci-build-layer.sh /home/runner/work/_temp/layer as runner.
# Environment: REHEARSAL_IMAGE (default: Ubuntu 24.04.5 by digest), REHEARSAL_CPUS (the containers' cpuset, default
# 0-55: nproc, and so make's -j, follow it), REHEARSAL_COPIES (default "a b"; with one copy there is no comparison).
# The checkout, the build and the layer (/home/runner, about 4.5 GB), TMPDIR (/home/runner/tmp) and apt's cache and
# lists are bind mounts of <out dir>/<copy>/mnt on the disk of <out dir>: only the installed packages (about 1 GB) go
# to the container's writable layer, on the disk of docker's root, which --rm removes. At the end the container
# gives the mounted files to the caller (chown) and removes the checkout, the build and apt's files.
set -euo pipefail

[ $# -eq 3 ] || { echo "usage: ossv-1385/ci_rehearsal.sh <git repository> <commit> <out dir>" >&2; exit 2; }
repo=$(cd "$1" && pwd)
commit=$2
out=$3
[[ "$commit" =~ ^[0-9a-f]{40}$ ]] || { echo "ci_rehearsal.sh: the commit must be 40 hex digits" >&2; exit 2; }
[ ! -e "$out" ] || { echo "ci_rehearsal.sh: $out exists already" >&2; exit 2; }
image=${REHEARSAL_IMAGE:-ubuntu@sha256:fe81560990fae86dc4743202b2cb4d3df98d0bcf949173cecef15ce1127ef852}
cpus=${REHEARSAL_CPUS:-0-55}
here=$(cd "$(dirname "$0")/.." && pwd)
workflow=$here/.github/workflows/ossv-toolchain-layer.yaml

git -C "$repo" cat-file -e "$commit^{commit}"
# The sparse-checkout of the job build's checkout step, and the packages of its apt-get install.
read_workflow() {
    python3 -I - "$workflow" "$1" <<'EOF'
import sys
import yaml
with open(sys.argv[1]) as fh:
    steps = yaml.safe_load(fh)["jobs"]["build"]["steps"]
if sys.argv[2] == "dirs":
    found = [s["with"]["sparse-checkout"] for s in steps if s.get("uses", "").startswith("actions/checkout@")]
else:
    key = "apt-get install -y -q --no-install-recommends "
    found = [s["run"].split(key, 1)[1] for s in steps if key in s.get("run", "")]
assert len(found) == 1, "the job build has one step of " + sys.argv[2]
print(" ".join(w for w in found[0].split() if w != "\\"))
EOF
}
dirs=$(read_workflow dirs)
packages=$(read_workflow packages)
echo "ci_rehearsal.sh: $commit in $image, cpuset $cpus"
echo "ci_rehearsal.sh: the sparse directories: $dirs"
echo "ci_rehearsal.sh: the packages of the apt step: $packages"

mkdir -p "$out"
out=$(cd "$out" && pwd)
cat > "$out/container.sh" <<'EOF'
set -euo pipefail
# /home/runner, /var/cache/apt/archives and /var/lib/apt/lists are bind mounts: empty them at the end, and give
# what is left under /mnt/out to the caller.
cleanup() {
    rm -rf /home/runner/work /home/runner/tmp /var/cache/apt/archives/* /var/lib/apt/lists/*
    chown -R "$OWNER" /mnt/out /home/runner /var/cache/apt/archives /var/lib/apt/lists
}
trap cleanup EXIT
export DEBIAN_FRONTEND=noninteractive
apt-get update -q > /dev/null
# shellcheck disable=SC2086
apt-get install -y -q --no-install-recommends build-essential clang cmake python3 ruby git ca-certificates time \
    $PACKAGES > /dev/null
useradd -M -d /home/runner -u 1001 runner
mkdir -p /home/runner/work/fil-c/fil-c /home/runner/work/_temp /home/runner/tmp
chown -R runner:runner /home/runner
runuser -u runner -- env HOME=/home/runner TMPDIR=/home/runner/tmp bash -euo pipefail -c '
    git config --global --add safe.directory "*"
    git config --global uploadpack.allowFilter true
    git config --global uploadpack.allowAnySHA1InWant true
    cd /home/runner/work/fil-c/fil-c
    git init -q .
    git remote add origin file:///mnt/repo
    git sparse-checkout set --cone $DIRS
    git fetch -q --no-tags --depth=1 --filter=blob:none origin "$COMMIT"
    git checkout -q --detach "$COMMIT"
    git remote set-url origin https://github.com/theorem-labs/fil-c
    /usr/bin/time -v -o /home/runner/work/_temp/time.txt ossv/ci-build-layer.sh /home/runner/work/_temp/layer
' > /mnt/out/build.log 2>&1 || { echo "the build failed: /mnt/out/build.log"; tail -n 30 /mnt/out/build.log; exit 1; }
cp /home/runner/work/_temp/time.txt /home/runner/work/_temp/layer/filc-layer.tar.gz \
    /home/runner/work/_temp/layer/filc-layer.tar.gz.sha256 /home/runner/work/_temp/layer/host.txt /mnt/out/
EOF

copies=${REHEARSAL_COPIES:-a b}
for copy in $copies; do
    mkdir -p "$out/$copy/mnt/home" "$out/$copy/mnt/apt-archives" "$out/$copy/mnt/apt-lists"
    echo "ci_rehearsal.sh: build ($copy) started $(date -u +%FT%TZ)"
    docker run --rm --cpuset-cpus="$cpus" \
        -v "$repo:/mnt/repo:ro" -v "$out/$copy:/mnt/out" -v "$out/container.sh:/mnt/container.sh:ro" \
        -v "$out/$copy/mnt/home:/home/runner" -v "$out/$copy/mnt/apt-archives:/var/cache/apt/archives" \
        -v "$out/$copy/mnt/apt-lists:/var/lib/apt/lists" \
        -e COMMIT="$commit" -e DIRS="$dirs" -e PACKAGES="$packages" -e OWNER="$(id -u):$(id -g)" \
        "$image" bash /mnt/container.sh
    echo "ci_rehearsal.sh: build ($copy) ended $(date -u +%FT%TZ): $(cat "$out/$copy/filc-layer.tar.gz.sha256")"
    grep -E '^ci-build-layer.sh:|s real, ' "$out/$copy/build.log" || true
    grep -E 'Maximum resident|Elapsed' "$out/$copy/time.txt" || true
done

if [ "$copies" = "a b" ]; then
    TMPDIR=$out "$here/ossv/compare-toolchain-layers.sh" "$out/a/filc-layer.tar.gz" "$out/b/filc-layer.tar.gz"
fi
