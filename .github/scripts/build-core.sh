#!/bin/bash
# Build TDengine's C/C++ core and the taosAdapter gateway for CentOS 7.9 (glibc 2.17).
#
# taosAdapter is built here (not in build-go.sh) because it cgo-links against the
# libtaos/taos.h produced by this build.
#
# Intended usage (any x86_64 Linux host, e.g. a GitHub Actions runner):
#   docker run --rm -e TD_VERSION=3.4.4.2 -v "$PWD":/src -w /src \
#     quay.io/pypa/manylinux2014_x86_64:latest \
#     bash /src/.github/scripts/build-core.sh
#
# The manylinux2014 image is CentOS 7 based (glibc 2.17) and ships devtoolset GCC,
# perl, git and make out of the box; only CMake is pinned explicitly to the same
# version the official release workflow uses.
#
# Output (relative to the repo root), consumed by .github/scripts/pack-community.sh:
#   debug/build/bin/{taosd,taos,taosmqtt,taosadapter,taosBenchmark,taosdump,taosudf}
#   debug/build/lib/{libtaos.so,libtaosnative.so,libtaosws.so}
#
# Env:
#   TD_VERSION       version string embedded via BUILD_VER_NUMBER and the package
#                    name (default: numeric prefix of BUILD_VER_NUMBER in
#                    cmake/version.cmake)
#   GO_VERSION       Go toolchain used to build taosAdapter (default 1.26.11; must
#                    satisfy taosAdapter's go.mod)
#   TAOSADAPTER_REF  taosAdapter git tag to build (default: latest ver-<major.minor>.*)

set -euxo pipefail

TD_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
if [ -z "${TD_VERSION}" ]; then
  # Keep in sync with the source of truth instead of hardcoding it here, so the
  # packaged version cannot drift from main.  "3.4.4.2.alpha" -> "3.4.4.2".
  TD_VERSION="$(sed -n 's/.*BUILD_VER_NUMBER "\([0-9][0-9]*\.[0-9][0-9]*\.[0-9][0-9]*\.[0-9][0-9]*\)[^"]*".*/\1/p' \
    "${TD_ROOT}/cmake/version.cmake" | head -1)"
fi
if [ -z "${TD_VERSION}" ]; then
  echo "ERROR: cannot determine version; pass TD_VERSION or set BUILD_VER_NUMBER in cmake/version.cmake" >&2
  exit 1
fi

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
# The image's perl is CentOS 7's 5.16, which ships neither IPC::Cmd nor some of
# the modules it depends on (Params::Check, Module::Load::Conditional, ...).
# Try the distro package first, then let cpanm resolve the full dependency chain
# from CPAN into the default site dirs (/usr/local/share/perl5 is on @INC).
if ! perl -MIPC::Cmd -e1 2>/dev/null; then
  yum install -y perl-IPC-Cmd >/dev/null 2>&1 || true
fi
if ! perl -MIPC::Cmd -e1 2>/dev/null; then
  curl -fsSL https://cpanmin.us -o /tmp/cpanm
  perl /tmp/cpanm --notest --quiet IPC::Cmd
fi
perl -MIPC::Cmd=can_run -e 'can_run("gcc") or die "IPC::Cmd/can_run is broken\n"'

echo ">>> Provision autotools (ext_gsasl regenerates aclocal.m4 with aclocal-1.16)"
# ext_gsasl is the only autotools project in this build.  When make decides its
# aclocal.m4 is stale (it is, after CMake extracts the tree) it re-runs
# aclocal-1.16, which CentOS 7's automake 1.13 does not provide; the failure
# then surfaces late and only as "gmake: *** [all] Error 2".
# Install m4/autoconf/libtool/texinfo/xz from the distro, and automake 1.16 from
# GNU sources (no distro package exists for it).  GNU sources are also the
# fallback for m4/autoconf should the CentOS vault repos be unreachable.
build_gnu_tool() {
  local name="$1" url="$2" dir
  dir=$(mktemp -d "/tmp/${name}.XXXXXX")
  echo "    building ${name} from source (${url})"
  curl -fsSL "${url}" | tar xz -C "${dir}" --strip-components=1
  (
    cd "${dir}"
    ./configure --prefix=/usr/local
    make -j"$(nproc)" >/dev/null
    make install >/dev/null
  )
  rm -rf "${dir}"
}

yum install -y m4 autoconf libtool texinfo xz >/dev/null 2>&1 || true
if ! command -v m4 >/dev/null 2>&1; then
  build_gnu_tool m4 https://ftp.gnu.org/gnu/m4/m4-1.4.19.tar.gz
fi
if ! command -v autoconf >/dev/null 2>&1; then
  build_gnu_tool autoconf https://ftp.gnu.org/gnu/autoconf/autoconf-2.71.tar.gz
fi
if ! command -v aclocal-1.16 >/dev/null 2>&1; then
  build_gnu_tool automake-1.16 https://ftp.gnu.org/gnu/automake/automake-1.16.5.tar.gz
fi
autoconf --version | head -1
aclocal-1.16 --version | head -1

echo ">>> Configure (Release)"
# devtoolset-10 (GCC 10) reports flexible-array/tail-padding memcpy patterns
# (e.g. include/libs/function/taosudf.h) that the project's global -Werror turns
# fatal; the official release build uses Ubuntu's GCC 11 and never sees them.
# Demote only these GCC-10 static-analysis classes to warnings.
_NO_ERROR_FLAGS="-Wno-error=stringop-overflow -Wno-error=stringop-truncation \
-Wno-error=array-bounds -Wno-error=maybe-uninitialized \
-Wno-error=restrict -Wno-error=nonnull -Wno-error=zero-length-bounds"
cmake -B debug -DCMAKE_BUILD_TYPE=Release \
  -DBUILD_TOOLS=true \
  -DBUILD_CONTRIB=ON \
  -DBUILD_ROCKSDB=ON \
  -DBUILD_TEST=false \
  -DBUILD_DEPENDENCY_TESTS=false \
  -DWEBSOCKET=true \
  -DCMAKE_C_FLAGS="${_NO_ERROR_FLAGS}" \
  -DCMAKE_CXX_FLAGS="${_NO_ERROR_FLAGS}" \
  -DBUILD_VER_NUMBER:STRING="${TD_VERSION}"

echo ">>> Build ($(nproc) jobs)"
cmake --build debug -j"$(nproc)"

echo ">>> Smoke test binaries (container glibc: $(ldd --version | head -1 | awk '{print $NF}'))"
timeout 15 debug/build/bin/taosd -V
timeout 15 debug/build/bin/taos -V
timeout 15 debug/build/bin/taosmqtt -V

echo ">>> Install Go toolchain (taosAdapter is a Go program)"
# 1.26.x is required by taosAdapter's go.mod.
GO_VERSION="${GO_VERSION:-1.26.11}"
case "$(uname -m)" in
  x86_64)        go_arch="amd64" ;;
  aarch64|arm64) go_arch="arm64" ;;
  *) echo "ERROR: no Go toolchain mapping for $(uname -m)" >&2; exit 1 ;;
esac
if ! command -v go >/dev/null 2>&1; then
  curl -fsSL "https://go.dev/dl/go${GO_VERSION}.linux-${go_arch}.tar.gz" -o /tmp/go.tar.gz
  rm -rf /usr/local/go
  tar -C /usr/local -xzf /tmp/go.tar.gz
  ln -sf /usr/local/go/bin/go /usr/local/bin/go
fi
go version

echo ">>> Build taosAdapter (REST/WebSocket gateway, 6041)"
# taosAdapter publishes source tags but no binary assets, so build it here
# against the libtaos/taos.h produced above (cgo).
# Link the dispatcher libtaos.so, not libtaosnative.so: taosnative.ver hides
# every public C API name from the driver (the dispatcher owns them), so linking
# -ltaosnative alone leaves taos_*/tmq_* undefined.  taosAdapter's own cgo LDFLAGS
# still add -ltaosnative, which is harmless; libtaos dlopen()s it at runtime.
if [ -z "${TAOSADAPTER_REF:-}" ]; then
  tb_minor="$(echo "${TD_VERSION}" | cut -d. -f1,2)"
  TAOSADAPTER_REF="$(git ls-remote --tags --refs https://github.com/taosdata/taosadapter "ver-${tb_minor}.*" \
    | awk -F/ '{print $NF}' | sort -V | tail -1)"
  if [ -z "${TAOSADAPTER_REF}" ]; then
    echo "ERROR: no taosAdapter tag matching ver-${tb_minor}.*; set TAOSADAPTER_REF explicitly" >&2
    exit 1
  fi
fi
if [ "${TAOSADAPTER_REF}" != "ver-${TD_VERSION}" ]; then
  echo "    WARNING: taosAdapter tag ver-${TD_VERSION} not used; building ${TAOSADAPTER_REF} instead"
fi
rm -rf /tmp/taosadapter
git clone --depth 1 --branch "${TAOSADAPTER_REF}" https://github.com/taosdata/taosadapter /tmp/taosadapter
(
  cd /tmp/taosadapter
  CGO_ENABLED=1 \
    CGO_CFLAGS="-I${TD_ROOT}/include/client" \
    CGO_LDFLAGS="-L${TD_ROOT}/debug/build/lib -ltaos" \
    go build -trimpath -buildvcs=false -o "${TD_ROOT}/debug/build/bin/taosadapter" .
)

echo ">>> Smoke test taosAdapter"
LD_LIBRARY_PATH="${TD_ROOT}/debug/build/lib" timeout 15 debug/build/bin/taosadapter -V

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

for f in debug/build/bin/taosd debug/build/bin/taos debug/build/bin/taosadapter \
         debug/build/lib/libtaos.so debug/build/lib/libtaosnative.so \
         debug/build/lib/libtaosws.so; do
  [ -f "$f" ] || continue
  check_symbol_versions "$f" GLIBC   2 17
  check_symbol_versions "$f" GLIBCXX 3 19
  check_symbol_versions "$f" CXXABI  1 7
done

echo ">>> Done (core + taosAdapter):"
ls -lh debug/build/bin/taosd debug/build/bin/taos debug/build/bin/taosmqtt debug/build/bin/taosadapter
ls -lh debug/build/lib/libtaos.so debug/build/lib/libtaosnative.so
if [ -f debug/build/lib/libtaosws.so ]; then ls -lh debug/build/lib/libtaosws.so; fi
