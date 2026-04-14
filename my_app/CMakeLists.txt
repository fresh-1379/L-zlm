cmake_minimum_required(VERSION 3.16)
project(zlm_media_agent LANGUAGES C CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)

set(MY_APP_NAME zlm_media_agent)
set(MY_APP_PROTO ${CMAKE_CURRENT_SOURCE_DIR}/proto/media_agent.proto)
set(MY_APP_GENERATED_DIR ${CMAKE_CURRENT_BINARY_DIR}/generated)

find_package(PkgConfig REQUIRED)
find_package(Threads REQUIRED)

pkg_check_modules(PROTOBUF REQUIRED protobuf)
pkg_check_modules(GRPC REQUIRED grpc++)

find_program(PROTOC_EXECUTABLE protoc REQUIRED)
find_program(GRPC_CPP_PLUGIN_EXECUTABLE grpc_cpp_plugin REQUIRED)

file(MAKE_DIRECTORY ${MY_APP_GENERATED_DIR})

set(MY_APP_PROTO_SRCS
  ${MY_APP_GENERATED_DIR}/media_agent.pb.cc
  ${MY_APP_GENERATED_DIR}/media_agent.grpc.pb.cc)

set(MY_APP_PROTO_HDRS
  ${MY_APP_GENERATED_DIR}/media_agent.pb.h
  ${MY_APP_GENERATED_DIR}/media_agent.grpc.pb.h)

add_custom_command(
  OUTPUT ${MY_APP_PROTO_SRCS} ${MY_APP_PROTO_HDRS}
  COMMAND ${PROTOC_EXECUTABLE}
  ARGS
    --proto_path=${CMAKE_CURRENT_SOURCE_DIR}/proto
    --cpp_out=${MY_APP_GENERATED_DIR}
    --grpc_out=${MY_APP_GENERATED_DIR}
    --plugin=protoc-gen-grpc=${GRPC_CPP_PLUGIN_EXECUTABLE}
    ${MY_APP_PROTO}
  DEPENDS ${MY_APP_PROTO}
  COMMENT "Generating gRPC sources for media_agent.proto"
  VERBATIM
)

add_executable(${MY_APP_NAME}
  ${CMAKE_CURRENT_SOURCE_DIR}/src/media_agent_main.cpp
  ${MY_APP_PROTO_SRCS}
  ${MY_APP_PROTO_HDRS}
)

target_include_directories(${MY_APP_NAME}
  PRIVATE
    ${CMAKE_CURRENT_SOURCE_DIR}/include
    ${MY_APP_GENERATED_DIR}
    ${PROTOBUF_INCLUDE_DIRS}
    ${GRPC_INCLUDE_DIRS}
)

target_compile_definitions(${MY_APP_NAME}
  PRIVATE
    MY_APP_DEFAULT_INI_PATH="${CMAKE_CURRENT_SOURCE_DIR}/conf/config.ini"
    MY_APP_DEFAULT_SSL_PATH="${CMAKE_CURRENT_SOURCE_DIR}/conf/default.pem"
)

target_compile_options(${MY_APP_NAME}
  PRIVATE
    ${PROTOBUF_CFLAGS_OTHER}
    ${GRPC_CFLAGS_OTHER}
)

target_link_directories(${MY_APP_NAME}
  PRIVATE
    ${CMAKE_CURRENT_SOURCE_DIR}/lib
    ${PROTOBUF_LIBRARY_DIRS}
    ${GRPC_LIBRARY_DIRS}
)

target_link_libraries(${MY_APP_NAME}
  PRIVATE
    mk_api
    ${PROTOBUF_LIBRARIES}
    ${GRPC_LIBRARIES}
    Threads::Threads
)

set_target_properties(${MY_APP_NAME} PROPERTIES
  BUILD_RPATH "\$ORIGIN/lib;\$ORIGIN"
  INSTALL_RPATH "\$ORIGIN/lib;\$ORIGIN"
)