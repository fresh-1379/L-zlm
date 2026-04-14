
1. pb.cc/pb.h grpc.pb.cc/grpc.pb.h等代码建议在x86主机上生成，使用scripts/gen_cc.sh，
因为依赖protoc 编译器和语言特定的代码生成插件（如 protoc-gen-go、protoc-gen-java、protoc-gen-cpp等，一般嵌入式板子缺少这些工具

2.protoc生成cpp代码后，移到板子上编译（因为本机交叉编译工具不齐全）

3.libmk_api.so编译
cmake -S . -B build_ax650_release   \
    -DCMAKE_BUILD_TYPE=Release  \
    -DENABLE_SERVER=ON  \
    -DENABLE_API=ON  \
    -DENABLE_WEBRTC=ON  \
    -DENABLE_SRT=ON  \
    -DENABLE_TESTS=OFF \
    -DENABLE_PLAYER=OFF \
    -DENABLE_FFMPEG=OFF \
    -DENABLE_OBJCOPY=OFF \
    -DCMAKE_SYSTEM_NAME=Linux \
    -DCMAKE_SYSTEM_PROCESSOR=aarch64 \
    -DCMAKE_C_COMPILER=/home/l/workplace/AX650/SDK_V3.10.2/env/gcc-arm-9.2-2019.12-x86_64-aarch64-none-linux-gnu/bin/aarch64-none-linux-gnu-gcc  \
    -DCMAKE_CXX_COMPILER=/home/l/workplace/AX650/SDK_V3.10.2/env/gcc-arm-9.2-2019.12-x86_64-aarch64-none-linux-gnu/bin/aarch64-none-linux-gnu-g++ \
    -DOPENSSL_ROOT_DIR=/home/l/workplace/AX650/SDK_V3.10.2/third-party/openssl  \
    -DSRTP_PREFIX=/home/l/workplace/AX650/ax650-libsrtp2_pic  #带IPIC的libsrtp2

cmake --build build_ax650_release --target mk_api -j$(nproc) #编译目标为mk_api(c++ api ),build_zlm.sh脚本编译的是MediaServer

4. mk_api与MediaServer区别
mk_api:
MediaServer:

5.tcp/uds
/home/l/workplace/ZLMediaKit/my_app/scripts/run_server.sh --grpc_mode=tcp --grpc_listen=0.0.0.0:50051
/home/l/workplace/ZLMediaKit/my_app/scripts/run_server.sh --grpc_mode=uds --grpc_uds_path=/tmp/zlm_media_agent.sock


