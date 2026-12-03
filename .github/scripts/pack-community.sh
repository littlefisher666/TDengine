#!/bin/bash
# Assemble the binaries produced by build-core.sh and build-go.sh and generate the
# community tar.xz installers.
#
# Runs on the bare runner: pack_community_tar.sh only needs a Linux host with
# bash/tar/sed, and the binaries are already built (and glibc-checked) elsewhere.
#
# Usage: bash .github/scripts/pack-community.sh -n <version> [-c <compile_dir>] [-V stable|beta|preRelease]
#
# Expects <compile_dir>/build to contain:
#   bin/{taosd,taos,taosadapter,taosmqtt,taoskeeper,...}
#   lib/{libtaos.so,libtaosnative.so}
# Output: release/TDengine-{server,client}-<version>-Linux-<arch>.tar.xz

set -euo pipefail

version=""
compile_dir="debug"
verType="stable"

while getopts "c:n:V:h" arg; do
  case $arg in
    c) compile_dir="$OPTARG" ;;
    n) version="$OPTARG" ;;
    V) verType="$OPTARG" ;;
    h)
      echo "Usage: $(basename "$0") -n <version> [-c <compile_dir>] [-V stable|beta|preRelease]"
      exit 0
      ;;
    ?)
      echo "Unknown argument. Use -h for help." >&2
      exit 1
      ;;
  esac
done

if [ -z "${version}" ]; then
  echo "ERROR: version number (-n) is required" >&2
  exit 1
fi

TD_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
build_dir="${compile_dir}"
[[ "${build_dir}" = /* ]] || build_dir="${TD_ROOT}/${build_dir}"

if [ ! -d "${build_dir}/build/bin" ] || [ ! -d "${build_dir}/build/lib" ]; then
  echo "ERROR: missing prebuilt artifacts under ${build_dir}/build; run build-core.sh and build-go.sh first" >&2
  exit 1
fi

# Artifact upload/download does not preserve the executable bit.
chmod +x "${build_dir}/build/bin/"*

"${TD_ROOT}/packaging/pack_community_tar.sh" -c "${compile_dir}" -n "${version}" -V "${verType}"

echo ">>> Done:"
ls -lh "${TD_ROOT}/release/"*.tar.xz
