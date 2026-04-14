#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD_TYPE="Release"
BUILD_DIR="${ROOT_DIR}/build_a300_my_app"
OUT_DIR="${ROOT_DIR}/out"
JOBS="$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 4)"
CLEAN=0
SKIP_DEPS=0

A300_SDK_ROOT="/home/l/workplace/X200/A300"
A300_BUILDROOT_ROOT="${A300_SDK_ROOT}/buildroot"
A300_BASE_OUTPUT="${A300_BUILDROOT_ROOT}/output/A300"
A300_GRPC_OUTPUT="${A300_BUILDROOT_ROOT}/output/A300_zlmgrpc"
A300_TOOLCHAIN_BIN="${A300_SDK_ROOT}/toolchains/gcc-arm-9.2-2019.12-x86_64-aarch64-none-linux-gnu/bin"
A300_CC="${A300_TOOLCHAIN_BIN}/aarch64-none-linux-gnu-gcc"
A300_CXX="${A300_TOOLCHAIN_BIN}/aarch64-none-linux-gnu-g++"
A300_READELF="${A300_TOOLCHAIN_BIN}/aarch64-none-linux-gnu-readelf"
A300_GRPC_HOST_BIN="${A300_GRPC_OUTPUT}/host/bin"
A300_GRPC_SYSROOT="${A300_GRPC_OUTPUT}/host/aarch64-buildroot-linux-gnu/sysroot"
A300_CARES_ARCHIVE="${A300_BUILDROOT_ROOT}/pre_dl/c-ares/c-ares-1.17.1.tar.gz"
PACKAGE_NAME="zlm_media_agent_a300_release"

usage() {
  cat <<'USAGE_EOF'
Usage:
  scripts/build_my_app_a300.sh [options]

Options:
  -j, --jobs <N>                Parallel build jobs (default: nproc)
  -b, --build-dir <dir>         CMake build directory
  -o, --out-dir <dir>           Output/package directory root
      --a300-sdk-root <path>    A300 SDK root
      --grpc-output <path>      Dedicated Buildroot output for grpc/protobuf
      --skip-deps               Skip Buildroot grpc/protobuf dependency build
  -c, --clean                   Remove CMake build dir before configure
  -h, --help                    Show this help

Outputs:
  - Binary:   release/linux/Release/zlm_media_agent
  - Package:  out/zlm_media_agent_a300_release
  - Tarball:  out/zlm_media_agent_a300_release.tar.gz
USAGE_EOF
}

log() {
  echo "[build_my_app_a300] $*"
}

warn() {
  echo "[build_my_app_a300][WARN] $*" >&2
}

die() {
  echo "[build_my_app_a300][ERROR] $*" >&2
  exit 1
}

run() {
  "$@"
}

require_cmd() {
  command -v "$1" >/dev/null 2>&1 || die "missing required command: $1"
}

parse_args() {
  while [[ $# -gt 0 ]]; do
    case "$1" in
      -j|--jobs)
        [[ $# -ge 2 ]] || die "missing value for $1"
        JOBS="$2"
        shift 2
        ;;
      -b|--build-dir)
        [[ $# -ge 2 ]] || die "missing value for $1"
        BUILD_DIR="$2"
        shift 2
        ;;
      -o|--out-dir)
        [[ $# -ge 2 ]] || die "missing value for $1"
        OUT_DIR="$2"
        shift 2
        ;;
      --a300-sdk-root)
        [[ $# -ge 2 ]] || die "missing value for $1"
        A300_SDK_ROOT="$2"
        shift 2
        ;;
      --grpc-output)
        [[ $# -ge 2 ]] || die "missing value for $1"
        A300_GRPC_OUTPUT="$2"
        shift 2
        ;;
      --skip-deps)
        SKIP_DEPS=1
        shift
        ;;
      -c|--clean)
        CLEAN=1
        shift
        ;;
      -h|--help)
        usage
        exit 0
        ;;
      *)
        die "unknown argument: $1"
        ;;
    esac
  done
}

refresh_paths() {
  A300_BUILDROOT_ROOT="${A300_SDK_ROOT}/buildroot"
  A300_BASE_OUTPUT="${A300_BUILDROOT_ROOT}/output/A300"
  A300_TOOLCHAIN_BIN="${A300_SDK_ROOT}/toolchains/gcc-arm-9.2-2019.12-x86_64-aarch64-none-linux-gnu/bin"
  A300_CC="${A300_TOOLCHAIN_BIN}/aarch64-none-linux-gnu-gcc"
  A300_CXX="${A300_TOOLCHAIN_BIN}/aarch64-none-linux-gnu-g++"
  A300_READELF="${A300_TOOLCHAIN_BIN}/aarch64-none-linux-gnu-readelf"
  A300_GRPC_HOST_BIN="${A300_GRPC_OUTPUT}/host/bin"
  A300_GRPC_SYSROOT="${A300_GRPC_OUTPUT}/host/aarch64-buildroot-linux-gnu/sysroot"
  A300_CARES_ARCHIVE="${A300_BUILDROOT_ROOT}/pre_dl/c-ares/c-ares-1.17.1.tar.gz"
}

validate_args() {
  [[ "${JOBS}" =~ ^[0-9]+$ ]] || die "--jobs must be an integer"
  [[ -d "${A300_SDK_ROOT}" ]] || die "A300 SDK root not found: ${A300_SDK_ROOT}"
  [[ -f "${A300_BASE_OUTPUT}/.config" ]] || die "base A300 Buildroot config not found: ${A300_BASE_OUTPUT}/.config"
  [[ -x "${A300_CC}" ]] || die "A300 gcc not found: ${A300_CC}"
  [[ -x "${A300_CXX}" ]] || die "A300 g++ not found: ${A300_CXX}"
  [[ -x "${A300_READELF}" ]] || die "A300 readelf not found: ${A300_READELF}"
}

write_file() {
  local path="$1"
  shift
  mkdir -p "$(dirname "${path}")"
  cat > "${path}"
}

ensure_buildroot_patches() {
  local patch_dir="${A300_BUILDROOT_ROOT}/package/libabseil-cpp"
  [[ -d "${patch_dir}" ]] || die "libabseil-cpp package dir not found: ${patch_dir}"

  write_file "${patch_dir}/0002-gcc11-add-missing-limits-header.patch" <<'PATCH_EOF'
--- a/absl/synchronization/internal/graphcycles.cc
+++ b/absl/synchronization/internal/graphcycles.cc
@@ -34,6 +34,7 @@
 #include "absl/synchronization/internal/graphcycles.h"
 
 #include <algorithm>
 #include <array>
+#include <limits>
 #include "absl/base/internal/hide_ptr.h"
 #include "absl/base/internal/raw_logging.h"
 #include "absl/base/internal/spinlock.h"
PATCH_EOF

  write_file "${patch_dir}/0003-gcc11-fix-sigstksz-max-type.patch" <<'PATCH_EOF'
--- a/absl/debugging/failure_signal_handler.cc
+++ b/absl/debugging/failure_signal_handler.cc
@@ -135,7 +135,8 @@ static bool SetupAlternateStackOnce() {
 #else
   const size_t page_mask = sysconf(_SC_PAGESIZE) - 1;
 #endif
-  size_t stack_size = (std::max(SIGSTKSZ, 65536) + page_mask) & ~page_mask;
+  size_t stack_size =
+      (std::max<size_t>(SIGSTKSZ, 65536) + page_mask) & ~page_mask;
 #if defined(ABSL_HAVE_ADDRESS_SANITIZER) || \
     defined(ABSL_HAVE_MEMORY_SANITIZER) || defined(ABSL_HAVE_THREAD_SANITIZER)
   // Account for sanitizer instrumentation requiring additional stack space.
PATCH_EOF
}

ensure_cares_archive() {
  require_cmd wget
  mkdir -p "$(dirname "${A300_CARES_ARCHIVE}")"
  if [[ -s "${A300_CARES_ARCHIVE}" ]]; then
    log "reuse cached c-ares archive: ${A300_CARES_ARCHIVE}"
    return 0
  fi
  log "download c-ares source to Buildroot pre_dl"
  run wget -O "${A300_CARES_ARCHIVE}" \
    https://github.com/c-ares/c-ares/releases/download/cares-1_17_1/c-ares-1.17.1.tar.gz
}

prepare_buildroot_output() {
  log "prepare Buildroot grpc output: ${A300_GRPC_OUTPUT}"
  mkdir -p "${A300_GRPC_OUTPUT}"
  if [[ ! -f "${A300_GRPC_OUTPUT}/.config" ]]; then
    run cp "${A300_BASE_OUTPUT}/.config" "${A300_GRPC_OUTPUT}/.config"
  fi

  run perl -0pi -e 's/^# BR2_PACKAGE_PROTOBUF is not set$/BR2_PACKAGE_PROTOBUF=y/m; s/^# BR2_PACKAGE_GRPC is not set$/BR2_PACKAGE_GRPC=y/m' \
    "${A300_GRPC_OUTPUT}/.config"

  run make -C "${A300_BUILDROOT_ROOT}" O="${A300_GRPC_OUTPUT}" olddefconfig
}

build_grpc_deps() {
  log "build A300 grpc/protobuf dependency set"
  run make -C "${A300_BUILDROOT_ROOT}" O="${A300_GRPC_OUTPUT}" grpc
}

verify_grpc_tools() {
  [[ -x "${A300_GRPC_HOST_BIN}/pkg-config" ]] || die "missing cross pkg-config: ${A300_GRPC_HOST_BIN}/pkg-config"
  [[ -x "${A300_GRPC_HOST_BIN}/protoc" ]] || die "missing host protoc: ${A300_GRPC_HOST_BIN}/protoc"
  [[ -x "${A300_GRPC_HOST_BIN}/grpc_cpp_plugin" ]] || die "missing host grpc_cpp_plugin: ${A300_GRPC_HOST_BIN}/grpc_cpp_plugin"
  [[ -d "${A300_GRPC_SYSROOT}/usr/lib" ]] || die "missing grpc sysroot lib dir: ${A300_GRPC_SYSROOT}/usr/lib"
}

configure_my_app() {
  if [[ "${CLEAN}" -eq 1 ]]; then
    run rm -rf "${BUILD_DIR}"
  fi

  log "configure CMake build: ${BUILD_DIR}"
  PATH="${A300_GRPC_HOST_BIN}:${PATH}" \
  run cmake -S "${ROOT_DIR}" -B "${BUILD_DIR}" \
    -DCMAKE_BUILD_TYPE="${BUILD_TYPE}" \
    -DCMAKE_SYSTEM_NAME=Linux \
    -DCMAKE_SYSTEM_PROCESSOR=aarch64 \
    -DCMAKE_C_COMPILER="${A300_CC}" \
    -DCMAKE_CXX_COMPILER="${A300_CXX}" \
    -DPKG_CONFIG_EXECUTABLE="${A300_GRPC_HOST_BIN}/pkg-config" \
    -DPROTOC_EXECUTABLE="${A300_GRPC_HOST_BIN}/protoc" \
    -DGRPC_CPP_PLUGIN_EXECUTABLE="${A300_GRPC_HOST_BIN}/grpc_cpp_plugin" \
    -DENABLE_API=ON \
    -DENABLE_MY_APP=ON \
    -DENABLE_OPENSSL=OFF \
    -DENABLE_SERVER=OFF \
    -DENABLE_PLAYER=OFF \
    -DENABLE_SRT=OFF \
    -DENABLE_WEBRTC=OFF \
    -DENABLE_TESTS=OFF \
    -DENABLE_FFMPEG=OFF \
    -DENABLE_HLS=OFF \
    -DENABLE_MP4=OFF \
    -DENABLE_RTPPROXY=OFF \
    -DENABLE_OBJCOPY=OFF
}

build_my_app() {
  log "build zlm_media_agent (-j ${JOBS})"
  PATH="${A300_GRPC_HOST_BIN}:${PATH}" \
  run cmake --build "${BUILD_DIR}" --target zlm_media_agent -j "${JOBS}"
}

copy_with_symlink_chain() {
  local src="$1"
  local dest_dir="$2"
  local current="${src}"

  while [[ -e "${current}" || -L "${current}" ]]; do
    local name
    name="$(basename "${current}")"
    if [[ ! -e "${dest_dir}/${name}" && ! -L "${dest_dir}/${name}" ]]; then
      run cp -a "${current}" "${dest_dir}/"
    fi
    if [[ -L "${current}" ]]; then
      local next
      next="$(readlink "${current}")"
      if [[ "${next}" != /* ]]; then
        next="$(cd "$(dirname "${current}")" && cd "$(dirname "${next}")" 2>/dev/null && pwd)/$(basename "${next}")"
      fi
      current="${next}"
      continue
    fi
    break
  done
}

copy_runtime_closure() {
  local binary="$1"
  local package_lib_dir="$2"
  local -a search_dirs=(
    "${A300_GRPC_SYSROOT}/usr/lib"
    "${A300_GRPC_SYSROOT}/lib"
    "${A300_TOOLCHAIN_BIN}/../aarch64-none-linux-gnu/lib64"
    "${A300_TOOLCHAIN_BIN}/../lib64"
  )

  mkdir -p "${package_lib_dir}"

  declare -A queued=()
  declare -A resolved_cache=()
  declare -a queue=("${binary}")
  local idx=0

  while (( idx < ${#queue[@]} )); do
    local current="${queue[$idx]}"
    idx=$((idx + 1))

    while IFS= read -r soname; do
      [[ -n "${soname}" ]] || continue
      case "${soname}" in
        linux-vdso.so.*|ld-linux-aarch64.so.1|libc.so.*|libm.so.*|libpthread.so.*|libdl.so.*|librt.so.*|libresolv.so.*|libutil.so.*)
          continue
          ;;
      esac

      if [[ -n "${queued[${soname}]:-}" ]]; then
        continue
      fi

      local resolved=""
      local dir=""
      for dir in "${search_dirs[@]}"; do
        [[ -d "${dir}" ]] || continue
        if [[ -e "${dir}/${soname}" || -L "${dir}/${soname}" ]]; then
          resolved="${dir}/${soname}"
          break
        fi
      done

      [[ -n "${resolved}" ]] || die "cannot resolve runtime dependency: ${soname}"
      queued["${soname}"]=1
      resolved_cache["${soname}"]="${resolved}"
      copy_with_symlink_chain "${resolved}" "${package_lib_dir}"
      queue+=("$(readlink -f "${resolved}")")
    done < <("${A300_READELF}" -d "${current}" 2>/dev/null | sed -n 's/.*Shared library: \[\(.*\)\]/\1/p')
  done
}

write_runner() {
  local package_dir="$1"
  write_file "${package_dir}/run_zlm_media_agent.sh" <<'RUNNER_EOF'
#!/usr/bin/env bash
set -euo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export LD_LIBRARY_PATH="${DIR}/lib${LD_LIBRARY_PATH:+:${LD_LIBRARY_PATH}}"
exec "${DIR}/zlm_media_agent" --ini "${DIR}/config.ini" --ssl "${DIR}/default.pem" "$@"
RUNNER_EOF
  run chmod +x "${package_dir}/run_zlm_media_agent.sh"
}

package_my_app() {
  local release_dir="${ROOT_DIR}/release/linux/${BUILD_TYPE}"
  local binary="${release_dir}/zlm_media_agent"
  local package_dir="${OUT_DIR}/${PACKAGE_NAME}"
  local tarball="${OUT_DIR}/${PACKAGE_NAME}.tar.gz"

  [[ -f "${binary}" ]] || die "missing built binary: ${binary}"
  [[ -f "${release_dir}/config.ini" ]] || die "missing config.ini in release dir: ${release_dir}"
  [[ -f "${release_dir}/default.pem" ]] || die "missing default.pem in release dir: ${release_dir}"

  run mkdir -p "${OUT_DIR}"
  run rm -rf "${package_dir}"
  run mkdir -p "${package_dir}/lib"

  run cp -a "${binary}" "${package_dir}/"
  run cp -a "${release_dir}/config.ini" "${package_dir}/"
  run cp -a "${release_dir}/default.pem" "${package_dir}/"
  run cp -a "${ROOT_DIR}/my_app/proto/media_agent.proto" "${package_dir}/"
  run cp -a "${ROOT_DIR}/my_app/README.md" "${package_dir}/README_my_app.md"

  copy_runtime_closure "${binary}" "${package_dir}/lib"
  write_runner "${package_dir}"

  run tar -C "${OUT_DIR}" -czf "${tarball}" "${PACKAGE_NAME}"
  log "package dir: ${package_dir}"
  log "tarball: ${tarball}"
}

main() {
  parse_args "$@"
  refresh_paths
  validate_args

  require_cmd cmake
  require_cmd make
  require_cmd perl
  require_cmd tar
  require_cmd sed

  if [[ "${SKIP_DEPS}" -eq 0 ]]; then
    ensure_buildroot_patches
    ensure_cares_archive
    prepare_buildroot_output
    build_grpc_deps
  else
    log "skip Buildroot grpc/protobuf dependency build"
  fi

  verify_grpc_tools
  configure_my_app
  build_my_app
  package_my_app
  log "done"
}

main "$@"
