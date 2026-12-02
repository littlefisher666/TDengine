#!/bin/bash
# Build TDengine for CentOS 7.9 (glibc 2.17) and produce the official tar.gz installers.
#
# Intended usage (any x86_64 Linux host, e.g. a GitHub Actions runner):
#   docker run --rm -v "$PWD":/src -w /src quay.io/pypa/manylinux2014_x86_64:latest \
#     bash /src/.github/scripts/build-centos7.sh
#
# The manylinux2014 image is CentOS 7 based (glibc 2.17) and ships devtoolset GCC,
# perl, git and make out of the box; only CMake is pinned explicitly to the same
# version the official release workflow uses.
#
# Env:
#   TD_VERSION  version string embedded via BUILD_VER_NUMBER and the package name (default 3.4.2.2)
#   VER_TYPE    stable | beta | preRelease (default stable)

set -euxo pipefail

TD_VERSION="${TD_VERSION:-3.4.2.2}"
VER_TYPE="${VER_TYPE:-stable}"

echo ">>> Toolchain"
git config --global --add safe.directory /src
gcc --version | head -1
# PEP 599: manylinux images keep several CPythons under /opt/python and expose no default python3
PIP="$(ls /opt/python/cp3*/bin/pip 2>/dev/null | sort -V | tail -1 || true)"
if [ -z "${PIP}" ]; then
  echo "ERROR: no pip found under /opt/python" >&2
  exit 1
fi
"${PIP}" install -q "cmake==3.31.6"
ln -sf "$(dirname "${PIP}")/cmake" /usr/local/bin/cmake
cmake --version | head -1

echo ">>> Provision perl IPC::Cmd (required by OpenSSL 3.x Configure)"
# The image's perl is CentOS 7's 5.16, which predates IPC::Cmd entering the
# core. OpenSSL's Configure hard-requires it, and neither CentOS 7 base nor
# EPEL 7 ships it. Install the CPAN tarball into /usr/local/share/perl5,
# which is already on perl's @INC in this image.
if ! perl -MIPC::Cmd -e1 2>/dev/null; then
  ipc_dir=$(mktemp -d /tmp/ipc-cmd.XXXXXX)
  curl -fsSL https://www.cpan.org/authors/id/B/BI/BINGOS/IPC-Cmd-1.04.tar.gz \
    | tar xz -C "${ipc_dir}" --strip-components=1
  cp -a "${ipc_dir}/lib/." /usr/local/share/perl5/
  rm -rf "${ipc_dir}"
fi
perl -MIPC::Cmd=can_run -e 'can_run("gcc") or die "IPC::Cmd/can_run is broken\n"'

echo ">>> Configure (Release)"
cmake -B debug -DCMAKE_BUILD_TYPE=Release \
  -DBUILD_TOOLS=true \
  -DBUILD_CONTRIB=ON \
  -DBUILD_ROCKSDB=ON \
  -DBUILD_TEST=false \
  -DBUILD_DEPENDENCY_TESTS=false \
  -DWEBSOCKET=true \
  -DBUILD_HTTP=false \
  -DBUILD_VER_NUMBER:STRING="${TD_VERSION}"

echo ">>> Build ($(nproc) jobs)"
cmake --build debug -j"$(nproc)"

echo ">>> Smoke test binaries (container glibc: $(ldd --version | head -1 | awk '{print $NF}'))"
timeout 15 debug/build/bin/taosd -V
timeout 15 debug/build/bin/taos -V

echo ">>> Verify CentOS 7.9 symbol compatibility (GLIBC<=2.17, GLIBCXX<=3.4.19, CXXABI<=1.3.7)"
check_symbol_versions() {
  local f="$1" kind="$2" major="$3" max_minor="$4" bad
  bad=$(objdump -T "$f" \
        | grep -oE "${kind}_${major}\.[0-9]+" \
        | sort -u -t. -k2,2n \
        | awk -F. -v m="${max_minor}" '$2+0>m {print}' || true)
  if [ -n "$bad" ]; then
    echo "ERROR: $f requires ${kind} $bad, newer than CentOS 7.9 provides (${kind}_${major}.${max_minor})"
    exit 1
  fi
  echo "OK: $f ${kind} <= ${major}.${max_minor}"
}

for f in debug/build/bin/taosd debug/build/bin/taos \
         debug/build/lib/libtaos.so debug/build/lib/libtaosnative.so \
         debug/build/lib/libtaosws.so; do
  [ -f "$f" ] || continue
  check_symbol_versions "$f" GLIBC   2 17
  check_symbol_versions "$f" GLIBCXX 3 19
  check_symbol_versions "$f" CXXABI  1 7
done

echo ">>> Pack tar.gz installers"
./packaging/pack_community_tar.sh -c debug -n "${TD_VERSION}" -V "${VER_TYPE}"

echo ">>> Done:"
ls -lh release/*.tar.gz
