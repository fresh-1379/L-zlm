#!/bin/bash
set -e

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="${SCRIPT_DIR}/.."
PROTO_DIR="${ROOT_DIR}/proto"
OUTPUT_DIR="${ROOT_DIR}/generated/cpp"
GRPC_CPP_PLUGIN="$(command -v grpc_cpp_plugin || true)"

echo "Generating C++ code from proto files..."
echo "Proto dir: ${PROTO_DIR}"
echo "Output dir: ${OUTPUT_DIR}"

mkdir -p "${OUTPUT_DIR}"
rm -f "${OUTPUT_DIR}"/*.pb.cc "${OUTPUT_DIR}"/*.pb.h "${OUTPUT_DIR}"/*.grpc.pb.cc "${OUTPUT_DIR}"/*.grpc.pb.h

if ! command -v protoc &> /dev/null; then
    echo "Error: protoc is not installed"
    exit 1
fi

if [[ -z "${GRPC_CPP_PLUGIN}" ]]; then
    echo "Error: grpc_cpp_plugin is not installed"
    echo "Install with: apt install grpc++"
    exit 1
fi

protoc --cpp_out="${OUTPUT_DIR}" --grpc_out="${OUTPUT_DIR}" --plugin=protoc-gen-grpc="${GRPC_CPP_PLUGIN}" -I "${PROTO_DIR}" "${PROTO_DIR}/media_agent.proto" 

echo "C++ code generation complete!"