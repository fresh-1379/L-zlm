#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

TARGET="x86"
BUILD_TYPE="Release"
BUILD_DIR=""
OUT_DIR="${ROOT_DIR}/out"
JOBS="$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 4)"
CLEAN=0
PACKAGE_MINIMAL=0
DRY_RUN=0
PACKAGE_PROFILE="portable"

BOX_IP=""
IPC_RTSP=""

AX_SDK_ROOT="/home/l/workplace/AX650/SDK_V3.10.2"
AX_SRTP_PREFIX="/home/l/workplace/AX650/ax650-libsrtp2"
A300_SDK_ROOT="/home/l/workplace/X200/A300"
A300_SRTP_PREFIX="${AX_SRTP_PREFIX}"

CMAKE_EXTRA_ARGS=()

usage() {
    cat <<'USAGE_EOF'
Usage:
  scripts/build_zlm.sh [options]

Options:
  -t, --target <x86|ax650|a300>    Build target platform (default: x86)
  -b, --build-type <type>          CMake build type (default: Release)
  -d, --build-dir <dir>            Custom build directory
  -j, --jobs <N>                   Parallel build jobs (default: nproc)
  -c, --clean                      Clean build directory before configure
  -p, --package-minimal            Create minimal runtime package after build
  -o, --out-dir <dir>              Package output directory (default: ./out)
      --package-profile <name>     Minimal package profile: portable|ax240 (default: portable)
      --box-ip <ip>                Used in package helper script / rtc.externIP
      --ipc-rtsp <url>             Default IPC RTSP URL in package helper script
      --ax-sdk-root <path>         AX650 SDK root (default preset path)
      --ax-srtp-prefix <path>      AX650 libsrtp prefix (default preset path)
      --a300-sdk-root <path>       A300 SDK root (default preset path)
      --a300-srtp-prefix <path>    A300 libsrtp prefix (default: reuse AX650 aarch64 bundle)
      --cmake-extra <arg>          Extra CMake arg, repeatable
      --dry-run                    Print commands without executing
  -h, --help                       Show this help

Examples:
  scripts/build_zlm.sh --target x86 --build-type Release
  scripts/build_zlm.sh --target ax650 --package-minimal --box-ip 192.168.0.49
  scripts/build_zlm.sh --target ax650 --package-minimal --package-profile ax240 --box-ip 192.168.0.240
  scripts/build_zlm.sh --target a300 --package-minimal --box-ip 192.168.0.49
USAGE_EOF
}

log() {
    echo "[build_zlm] $*"
}

warn() {
    echo "[build_zlm][WARN] $*" >&2
}

die() {
    echo "[build_zlm][ERROR] $*" >&2
    exit 1
}

require_cmd() {
    local cmd="$1"
    command -v "${cmd}" >/dev/null 2>&1 || die "missing required command: ${cmd}"
}

run() {
    if [[ "${DRY_RUN}" -eq 1 ]]; then
        printf '[build_zlm][DRY-RUN] '
        printf '%q ' "$@"
        printf '\n'
        return 0
    fi
    "$@"
}

to_lower() {
    echo "$1" | tr '[:upper:]' '[:lower:]'
}

parse_args() {
    while [[ $# -gt 0 ]]; do
        case "$1" in
            -t|--target)
                [[ $# -ge 2 ]] || die "missing value for $1"
                TARGET="$2"
                shift 2
                ;;
            -b|--build-type)
                [[ $# -ge 2 ]] || die "missing value for $1"
                BUILD_TYPE="$2"
                shift 2
                ;;
            -d|--build-dir)
                [[ $# -ge 2 ]] || die "missing value for $1"
                BUILD_DIR="$2"
                shift 2
                ;;
            -j|--jobs)
                [[ $# -ge 2 ]] || die "missing value for $1"
                JOBS="$2"
                shift 2
                ;;
            -c|--clean)
                CLEAN=1
                shift
                ;;
            -p|--package-minimal)
                PACKAGE_MINIMAL=1
                shift
                ;;
            -o|--out-dir)
                [[ $# -ge 2 ]] || die "missing value for $1"
                OUT_DIR="$2"
                shift 2
                ;;
            --package-profile)
                [[ $# -ge 2 ]] || die "missing value for $1"
                PACKAGE_PROFILE="$2"
                shift 2
                ;;
            --box-ip)
                [[ $# -ge 2 ]] || die "missing value for $1"
                BOX_IP="$2"
                shift 2
                ;;
            --ipc-rtsp)
                [[ $# -ge 2 ]] || die "missing value for $1"
                IPC_RTSP="$2"
                shift 2
                ;;
            --ax-sdk-root)
                [[ $# -ge 2 ]] || die "missing value for $1"
                AX_SDK_ROOT="$2"
                shift 2
                ;;
            --ax-srtp-prefix)
                [[ $# -ge 2 ]] || die "missing value for $1"
                AX_SRTP_PREFIX="$2"
                shift 2
                ;;
            --a300-sdk-root)
                [[ $# -ge 2 ]] || die "missing value for $1"
                A300_SDK_ROOT="$2"
                shift 2
                ;;
            --a300-srtp-prefix)
                [[ $# -ge 2 ]] || die "missing value for $1"
                A300_SRTP_PREFIX="$2"
                shift 2
                ;;
            --cmake-extra)
                [[ $# -ge 2 ]] || die "missing value for $1"
                CMAKE_EXTRA_ARGS+=("$2")
                shift 2
                ;;
            --dry-run)
                DRY_RUN=1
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

validate_args() {
    case "${TARGET}" in
        x86|ax650|a300) ;;
        *) die "--target must be x86, ax650 or a300" ;;
    esac

    case "${BUILD_TYPE}" in
        Debug|Release|RelWithDebInfo|MinSizeRel) ;;
        *) die "--build-type must be one of Debug/Release/RelWithDebInfo/MinSizeRel" ;;
    esac

    case "${PACKAGE_PROFILE}" in
        portable|ax240) ;;
        *) die "--package-profile must be portable or ax240" ;;
    esac

    [[ "${JOBS}" =~ ^[0-9]+$ ]] || die "--jobs must be an integer"

    if [[ -z "${BUILD_DIR}" ]]; then
        BUILD_DIR="${ROOT_DIR}/build_${TARGET}_$(to_lower "${BUILD_TYPE}")"
    fi
}

first_existing_dir() {
    local path=""
    for path in "$@"; do
        [[ -d "${path}" ]] && {
            echo "${path}"
            return 0
        }
    done
    return 1
}

first_existing_file() {
    local path=""
    for path in "$@"; do
        [[ -f "${path}" ]] && {
            echo "${path}"
            return 0
        }
    done
    return 1
}

configure_and_build() {
    require_cmd cmake
    require_cmd tar

    local cmake_args=(
        -DCMAKE_BUILD_TYPE="${BUILD_TYPE}"
        -DENABLE_SERVER=ON
        -DENABLE_API=ON
        -DENABLE_WEBRTC=ON
        -DENABLE_SRT=ON
        -DENABLE_TESTS=OFF
        -DENABLE_PLAYER=OFF
        -DENABLE_FFMPEG=OFF
        -DENABLE_OBJCOPY=OFF
    )

    if [[ "${TARGET}" == "ax650" || "${TARGET}" == "a300" ]]; then
        local target_sdk_root=""
        local target_srtp_prefix=""
        local toolchain_bin=""
        local cc=""
        local cxx=""
        local openssl_root=""
        local openssl_include=""
        local openssl_ssl_library=""
        local openssl_crypto_library=""
        local srtp_hint_option=""

        case "${TARGET}" in
            ax650)
                target_sdk_root="${AX_SDK_ROOT}"
                target_srtp_prefix="${AX_SRTP_PREFIX}"
                srtp_hint_option="--ax-srtp-prefix"
                toolchain_bin="${target_sdk_root}/env/gcc-arm-9.2-2019.12-x86_64-aarch64-none-linux-gnu/bin"
                openssl_root="${target_sdk_root}/third-party/openssl"
                ;;
            a300)
                target_sdk_root="${A300_SDK_ROOT}"
                target_srtp_prefix="${A300_SRTP_PREFIX}"
                srtp_hint_option="--a300-srtp-prefix"
                toolchain_bin="${target_sdk_root}/toolchains/gcc-arm-9.2-2019.12-x86_64-aarch64-none-linux-gnu/bin"
                openssl_include="$(first_existing_dir \
                    "${target_sdk_root}/buildroot/output/A300/host/include" \
                    "${target_sdk_root}/buildroot/output/A300_recovery/host/include" || true)"
                openssl_ssl_library="$(first_existing_file \
                    "${target_sdk_root}/buildroot/output/A300/ubuntu/usr/lib/aarch64-linux-gnu/libssl.so.1.1" \
                    "${target_sdk_root}/buildroot/output/A300_recovery/target/usr/lib/libssl.so.1.1" \
                    "${target_sdk_root}/buildroot/intellif/board/edge10_a55/fs-overlay/usr/lib/libssl.so.1.1" || true)"
                openssl_crypto_library="$(first_existing_file \
                    "${target_sdk_root}/buildroot/output/A300/ubuntu/usr/lib/aarch64-linux-gnu/libcrypto.so.1.1" \
                    "${target_sdk_root}/buildroot/output/A300_recovery/target/usr/lib/libcrypto.so.1.1" \
                    "${target_sdk_root}/buildroot/intellif/board/edge10_a55/fs-overlay/usr/lib/libcrypto.so.1.1" || true)"
                ;;
        esac

        cc="${toolchain_bin}/aarch64-none-linux-gnu-gcc"
        cxx="${toolchain_bin}/aarch64-none-linux-gnu-g++"

        [[ -x "${cc}" ]] || die "${TARGET} gcc not found: ${cc}"
        [[ -x "${cxx}" ]] || die "${TARGET} g++ not found: ${cxx}"

        cmake_args+=(
            -DCMAKE_SYSTEM_NAME=Linux
            -DCMAKE_SYSTEM_PROCESSOR=aarch64
            -DCMAKE_C_COMPILER="${cc}"
            -DCMAKE_CXX_COMPILER="${cxx}"
        )

        if [[ "${TARGET}" == "ax650" ]]; then
            if [[ -d "${openssl_root}" ]]; then
                cmake_args+=(-DOPENSSL_ROOT_DIR="${openssl_root}")
            else
                warn "OpenSSL root not found for AX650: ${openssl_root}"
            fi
        elif [[ -n "${openssl_include}" && -n "${openssl_ssl_library}" && -n "${openssl_crypto_library}" ]]; then
            cmake_args+=(
                -DOPENSSL_INCLUDE_DIR="${openssl_include}"
                -DOPENSSL_SSL_LIBRARY="${openssl_ssl_library}"
                -DOPENSSL_CRYPTO_LIBRARY="${openssl_crypto_library}"
            )
        else
            warn "A300 OpenSSL files not found in expected locations under ${target_sdk_root}; use --cmake-extra to pass OPENSSL_INCLUDE_DIR/OPENSSL_SSL_LIBRARY/OPENSSL_CRYPTO_LIBRARY if needed"
        fi

        [[ -d "${target_srtp_prefix}" ]] || die "SRTP prefix not found for ${TARGET}: ${target_srtp_prefix} (set with ${srtp_hint_option})"
        [[ -f "${target_srtp_prefix}/include/srtp2/srtp.h" ]] || die "missing SRTP header: ${target_srtp_prefix}/include/srtp2/srtp.h"
        if [[ ! -f "${target_srtp_prefix}/lib/libsrtp2.a" && ! -f "${target_srtp_prefix}/lib/libsrtp2.so" ]]; then
            die "missing SRTP library: ${target_srtp_prefix}/lib/libsrtp2.a(.so)"
        fi
        cmake_args+=(-DSRTP_PREFIX="${target_srtp_prefix}")
    fi

    if [[ "${#CMAKE_EXTRA_ARGS[@]}" -gt 0 ]]; then
        cmake_args+=("${CMAKE_EXTRA_ARGS[@]}")
    fi

    if [[ "${CLEAN}" -eq 1 ]]; then
        run rm -rf "${BUILD_DIR}"
    fi
    run mkdir -p "${BUILD_DIR}"

    log "configure: target=${TARGET}, build_type=${BUILD_TYPE}, build_dir=${BUILD_DIR}"
    run cmake -S "${ROOT_DIR}" -B "${BUILD_DIR}" "${cmake_args[@]}"

    log "build: MediaServer (-j ${JOBS})"
    run cmake --build "${BUILD_DIR}" --target MediaServer -j "${JOBS}"
}

resolve_release_dir() {
    local release_dir="${ROOT_DIR}/release/linux/${BUILD_TYPE}"
    if [[ -d "${release_dir}" ]]; then
        echo "${release_dir}"
        return 0
    fi

    release_dir="$(find "${ROOT_DIR}/release" -mindepth 2 -maxdepth 2 -type d -name "${BUILD_TYPE}" | head -n 1 || true)"
    [[ -n "${release_dir}" ]] || die "cannot find release directory for build type: ${BUILD_TYPE}"
    echo "${release_dir}"
}

write_package_helpers() {
    local pkg_dir="$1"
    local http_port="$2"
    local box_default="${BOX_IP:-127.0.0.1}"
    local ipc_default="rtsp://user:pass@192.168.1.10:554/Streaming/Channels/101"
    local box_default_escaped
    local ipc_default_escaped

    if [[ -n "${IPC_RTSP}" ]]; then
        ipc_default="${IPC_RTSP}"
    fi
    printf -v box_default_escaped '%q' "${box_default}"
    printf -v ipc_default_escaped '%q' "${ipc_default}"

    cat > "${pkg_dir}/run_media_server.sh" <<'EOF_RUN'
#!/usr/bin/env bash
set -euo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
exec "${DIR}/MediaServer" -c "${DIR}/config.ini" -s "${DIR}/default.pem" "$@"
EOF_RUN
    chmod +x "${pkg_dir}/run_media_server.sh"

cat > "${pkg_dir}/quick_add_ipc_stream.sh" <<EOF_HELPER
#!/usr/bin/env bash
set -euo pipefail

DIR="\$(cd "\$(dirname "\${BASH_SOURCE[0]}")" && pwd)"
API_IP="\${BOX_IP:-127.0.0.1}"
PUBLIC_IP="\${PUBLIC_IP:-${box_default_escaped}}"
DEFAULT_BOX_PORT="${http_port}"
BOX_PORT="\${BOX_PORT:-}"
IPC_RTSP="\${1:-\${IPC_RTSP:-${ipc_default_escaped}}}"
APP="\${APP:-live}"
STREAM="\${STREAM:-ipc001}"
VHOST="\${VHOST:-__defaultVhost__}"
SECRET="\$(sed -n 's/^secret=//p' "\${DIR}/config.ini" | head -n 1 | tr -d '\r\n')"

detect_http_port() {
  local port
  port="\$(awk 'BEGIN{sec=""} /^\\[/{sec=\$0} sec=="[http]" && /^port=/{sub(/^[^=]*=/,""); gsub(/\\r/,""); print; exit}' "\${DIR}/config.ini")"
  if [[ -n "\${port}" ]]; then
    echo "\${port}"
  else
    echo "\${DEFAULT_BOX_PORT}"
  fi
}

if [[ -z "\${BOX_PORT}" ]]; then
  BOX_PORT="\$(detect_http_port)"
fi

if [[ -z "\${SECRET}" ]]; then
  echo "secret is empty in \${DIR}/config.ini" >&2
  exit 1
fi

wait_api_ready() {
  local url="http://\${API_IP}:\${BOX_PORT}/index/api/version"
  local i
  for i in \$(seq 1 40); do
    if curl --noproxy '*' -fsS "\${url}" >/dev/null 2>&1; then
      return 0
    fi
    sleep 0.25
  done
  return 1
}

if ! wait_api_ready; then
  echo "MediaServer API not ready: http://\${API_IP}:\${BOX_PORT}" >&2
  echo "Run './run_media_server.sh' and check logs first." >&2
  exit 1
fi

echo "Adding stream proxy..."
curl --noproxy '*' -fsS -X POST "http://\${API_IP}:\${BOX_PORT}/index/api/addStreamProxy" \
  --data-urlencode "secret=\${SECRET}" \
  --data-urlencode "vhost=\${VHOST}" \
  --data-urlencode "app=\${APP}" \
  --data-urlencode "stream=\${STREAM}" \
  --data-urlencode "url=\${IPC_RTSP}"
echo
echo "WebRTC URL: webrtc://\${PUBLIC_IP}/\${APP}/\${STREAM}"
echo "Web page:   http://\${PUBLIC_IP}:\${BOX_PORT}/webrtc/index.html"
echo "Tip: open page and set URL to the WebRTC URL above, then click play."
EOF_HELPER
    chmod +x "${pkg_dir}/quick_add_ipc_stream.sh"

    cat > "${pkg_dir}/QUICK_START.md" <<EOF_QUICK
# ZLMediaKit WebRTC Quick Start

1. Start MediaServer

\`\`\`bash
./run_media_server.sh
\`\`\`

2. Add IPC RTSP stream proxy (default stream: live/ipc001)

\`\`\`bash
./quick_add_ipc_stream.sh
\`\`\`

Or pass RTSP URL manually:

\`\`\`bash
./quick_add_ipc_stream.sh "rtsp://user:pass@ipc-ip:554/xxx"
\`\`\`

3. Open WebRTC page in browser

- http://${box_default}:${http_port}/webrtc/index.html
- URL: \`webrtc://${box_default}/live/ipc001\`
- Type: play

4. After MediaServer restart

- \`addStreamProxy\` is runtime state and is not persisted by default.
- Run \`./quick_add_ipc_stream.sh\` again (or automate this in your startup script).

> If the box is behind NAT, set \`[rtc] externIP\` in \`config.ini\` to a reachable public IP.
EOF_QUICK
}

create_minimal_package() {
    local release_dir="$1"
    local package_name="zlmediakit_${TARGET}_$(to_lower "${BUILD_TYPE}")_minimal"
    local package_dir="${OUT_DIR}/${package_name}"
    local tarball="${OUT_DIR}/${package_name}.tar.gz"
    local package_http_port="8080"

    if [[ "${DRY_RUN}" -eq 1 ]]; then
        log "dry-run mode: skip package generation"
        return 0
    fi

    mkdir -p "${OUT_DIR}"
    rm -rf "${package_dir}"
    mkdir -p "${package_dir}"

    [[ -f "${release_dir}/MediaServer" ]] || die "missing ${release_dir}/MediaServer"
    [[ -f "${release_dir}/config.ini" ]] || die "missing ${release_dir}/config.ini"
    [[ -f "${release_dir}/default.pem" ]] || die "missing ${release_dir}/default.pem"
    [[ -d "${release_dir}/www" ]] || die "missing ${release_dir}/www"

    cp -a "${release_dir}/MediaServer" "${package_dir}/"
    cp -a "${release_dir}/config.ini" "${package_dir}/"
    cp -a "${release_dir}/default.pem" "${package_dir}/"
    cp -a "${release_dir}/www" "${package_dir}/"
    # Keep the package deterministic and minimal:
    # drop runtime-generated media/cache directories and VCS metadata.
    rm -rf \
      "${package_dir}/www/live" \
      "${package_dir}/www/snap" \
      "${package_dir}/www/record" \
      "${package_dir}/www/ffmpeg"
    find "${package_dir}/www" -type d -name .git -prune -exec rm -rf {} +
    find "${package_dir}/www" -type f -name .git -delete
    # Normalize runtime config for non-root deployment and WebRTC playback.
    # Keep it deterministic so x86 and ax650 minimal packages behave the same.
    sed -i 's/\r$//' "${package_dir}/config.ini"
    if [[ "${PACKAGE_PROFILE}" == "ax240" ]]; then
        package_http_port="5172"
        awk '
BEGIN{sec=""}
/^\[/{sec=$0}
sec=="[api]" && /^listen_ip=/{sub(/=.*/,"=::")}
sec=="[http]" && /^port=/{sub(/=.*/,"=5172")}
sec=="[http]" && /^sslport=/{sub(/=.*/,"=8443")}
sec=="[rtsp]" && /^port=/{sub(/=.*/,"=554")}
sec=="[rtsp]" && /^sslport=/{sub(/=.*/,"=0")}
sec=="[rtsp]" && /^directProxy=/{sub(/=.*/,"=1")}
sec=="[rtmp]" && /^directProxy=/{sub(/=.*/,"=1")}
sec=="[shell]" && /^port=/{sub(/=.*/,"=0")}
sec=="[rtc]" && /^externIP=/{sub(/=.*/,"=")}
sec=="[rtc]" && /^port=/{sub(/=.*/,"=8000")}
sec=="[rtc]" && /^tcpPort=/{sub(/=.*/,"=8000")}
sec=="[rtc]" && /^preferred_tcp=/{sub(/=.*/,"=0")}
sec=="[rtc]" && /^signalingPort=/{sub(/=.*/,"=13000")}
sec=="[rtc]" && /^signalingSslPort=/{sub(/=.*/,"=13001")}
{print}
' "${package_dir}/config.ini" > "${package_dir}/config.ini.new"
    else
        package_http_port="8080"
        awk -v box_ip="${BOX_IP}" '
BEGIN{sec=""}
/^\[/{sec=$0}
sec=="[http]" && /^port=/{sub(/=.*/,"=8080")}
sec=="[http]" && /^sslport=/{sub(/=.*/,"=0")}
sec=="[rtsp]" && /^port=/{sub(/=.*/,"=8554")}
sec=="[rtsp]" && /^sslport=/{sub(/=.*/,"=0")}
sec=="[rtsp]" && /^directProxy=/{sub(/=.*/,"=0")}
sec=="[shell]" && /^port=/{sub(/=.*/,"=0")}
sec=="[rtc]" && /^externIP=/ && box_ip!=""{sub(/=.*/,"=" box_ip)}
{print}
' "${package_dir}/config.ini" > "${package_dir}/config.ini.new"
    fi
    mv "${package_dir}/config.ini.new" "${package_dir}/config.ini"

    write_package_helpers "${package_dir}" "${package_http_port}"

    log "runtime config summary:"
    rg -n "^\[http\]|^\[rtsp\]|^\[rtc\]|^\[shell\]|^port=|^sslport=|^externIP=|^directProxy=|^signalingPort=|^signalingSslPort=" \
      "${package_dir}/config.ini" | head -n 40
    log "package profile: ${PACKAGE_PROFILE}"

    tar -C "${OUT_DIR}" -czf "${tarball}" "${package_name}"
    log "minimal package: ${package_dir}"
    log "tarball: ${tarball}"
}

main() {
    parse_args "$@"
    validate_args

    log "root=${ROOT_DIR}"
    configure_and_build

    if [[ "${DRY_RUN}" -eq 1 ]]; then
        log "dry-run mode: skip artifact inspection"
        if [[ "${PACKAGE_MINIMAL}" -eq 1 ]]; then
            log "dry-run mode: skip package generation"
        fi
        log "done"
        return 0
    fi

    local release_dir
    release_dir="$(resolve_release_dir)"
    local media_server="${release_dir}/MediaServer"
    [[ -f "${media_server}" ]] || die "build finished but MediaServer not found: ${media_server}"

    if command -v file >/dev/null 2>&1; then
        log "$(file "${media_server}")"
    fi

    if [[ -f "${BUILD_DIR}/CMakeCache.txt" ]]; then
        if grep -q "MK_COMPILE_DEFINITIONS:INTERNAL=.*ENABLE_WEBRTC" "${BUILD_DIR}/CMakeCache.txt"; then
            log "WebRTC compile definition: ENABLED"
        else
            warn "WebRTC compile definition not found (check SRTP/OPENSSL settings)"
        fi
    fi

    if [[ "${PACKAGE_MINIMAL}" -eq 1 ]]; then
        create_minimal_package "${release_dir}"
    fi

    log "done"
}

main "$@"
