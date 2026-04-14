# my_app

`my_app` 是一版最小可用的 `media-agent`。它把“ZLMediaKit 拉流、维护流生命周期、生成内部 RTSP 地址”通过 gRPC 暴露给 Go，同时在同一进程里保留最小可用的 WebRTC HTTP 接口 `/index/api/webrtc` 给浏览器或其他 WebRTC 使用者。

这版的目标是单进程：

1. Go 后端通过 gRPC 管理流的创建、查询、关闭
2. `media-agent` 内部用 ZLMediaKit C API 创建 `mk_proxy_player`
3. ZLM 拉取外部 `RTSP/RTMP/HLS` 源并在同一进程里注册流
4. 前端或其他 WebRTC 使用者继续走 HTTP `/index/api/webrtc` 做 offer/answer 交换
5. 不需要再额外跑一个 standalone `mediaserver` 去承接同一批流

这版明确不做的事情：

- 不做算法/解码
- 不把 WebRTC 信令再封装成 gRPC
- 不提供 standalone ZLM 全量 Web API，只保留最小兼容的 `/index/api/webrtc`
- 不处理鉴权、租户隔离、持久化

## 目录结构

- proto: [proto/media_agent.proto](./proto/media_agent.proto)
- 主程序: [src/media_agent_main.cpp](./src/media_agent_main.cpp)
- 构建脚本: [scripts/build_cc.sh](./scripts/build_cc.sh)
- 代码生成脚本: [scripts/gen_cc.sh](./scripts/gen_cc.sh)
- 运行脚本: [scripts/run_server.sh](./scripts/run_server.sh)
- 运行配置: [conf/config.ini](./conf/config.ini)

## 架构边界

当前设计是：`embedded ZLM runtime by C API + C++ media-agent + gRPC to Go + HTTP /index/api/webrtc to browser`。

职责划分：

- `media-agent`
  负责启动 ZLM 运行时、拉流、维护流注册表、返回内部 RTSP 地址，并暴露兼容 ZLM 的 `/index/api/webrtc`
- Go 后端
  负责业务编排、持有流生命周期、决定何时开流、关流、轮询状态
- 浏览器或其他 WebRTC 使用者
  继续按 HTTP 方式调用 `/index/api/webrtc` 做 WebRTC offer/answer 交换
- 其他内部消费者
  直接消费 `media-agent` 返回的内部 RTSP 地址

重要边界：

- gRPC 和 HTTP/WebRTC 是两条独立通道
- gRPC 可以走 TCP，也可以走 UDS
- WebRTC 仍然走 HTTP/HTTPS，不走 UDS
- UDS 只影响 Go 到 `media-agent` 的 gRPC 管理链路，不影响前端的 WebRTC URL

## 当前实现的能力

当前 gRPC 服务：

- `OpenStream`
- `CloseStream`
- `GetStream`
- `ListStreams`

当前 ZLM 侧能力：

- 启动 RTSP server
- 启动 HTTP/HTTPS server，并暴露 `/index/api/webrtc`
- 启动 WebRTC media/signaling/ICE listener
- 通过 `mk_proxy_player_create4` 拉外部流
- 默认只开启 RTSP 输出，不额外开启 HLS/MP4/RTMP/TS/fMP4 输出

也就是说，这一版对 Go 的核心产物仍然是“内部 RTSP 地址”；浏览器播放则走独立的 HTTP WebRTC 接口。

## 代码生成与构建

### 1. 先在 x86 主机生成 protobuf/grpc C++ 代码

建议在 x86 主机执行：

```bash
cd /home/l/workplace/ZLMediaKit/my_app
./scripts/gen_cc.sh
```

原因：

- 依赖 `protoc`
- 依赖 `grpc_cpp_plugin`
- 板子侧往往缺少这些代码生成工具

如果目标环境是嵌入式板子，推荐做法是：

1. 在 x86 主机生成 `generated/cpp/*.pb.cc`、`*.pb.h`、`*.grpc.pb.cc`、`*.grpc.pb.h`
2. 把生成结果带到目标编译环境
3. 在目标编译环境里只做 C++ 编译和链接

### 2. 构建 `my_app`

```bash
cd /home/l/workplace/ZLMediaKit/my_app
./scripts/build_cc.sh
```

默认产物：

```text
/home/l/workplace/ZLMediaKit/my_app/build/zlm_media_agent
```

如果你不是直接用仓库里现成的 `libmk_api.so`，而是自己编 `mk_api`，需要确保底层库至少打开：

- `ENABLE_API=ON`
- `ENABLE_WEBRTC=ON`

环境或板级构建细节不再写在这个 README 里；如果你需要这些现场备注，请看 [readme.txt](./readme.txt)。

## 启动

### 用脚本启动

`run_server.sh` 会自动：

- 设置 `LD_LIBRARY_PATH=./lib`
- 使用 `./conf/config.ini`
- 使用 `./conf/default.pem`
- 默认传入 `--grpc_listen=0.0.0.0:50051`
- 默认传入 `--rtsp_port=18554`
- 默认传入 `--public_host=127.0.0.1`
- 透传你追加的参数

TCP 模式：

```bash
cd /home/l/workplace/ZLMediaKit/my_app
./scripts/run_server.sh \
  --grpc_mode=tcp \
  --grpc_listen=0.0.0.0:50051
```

UDS 模式：

```bash
cd /home/l/workplace/ZLMediaKit/my_app
./scripts/run_server.sh \
  --grpc_mode=uds \
  --grpc_uds_path=/tmp/zlm_media_agent.sock
```

### 直接启动二进制

```bash
cd /home/l/workplace/ZLMediaKit/my_app
LD_LIBRARY_PATH=./lib ./build/zlm_media_agent \
  --ini=./conf/config.ini \
  --ssl=./conf/default.pem \
  --grpc_mode=tcp \
  --grpc_listen=0.0.0.0:50051 \
  --public_host=127.0.0.1 \
  --rtsp_port=18554
```

### 当前默认端口

以下端口来自 [conf/config.ini](./conf/config.ini) 当前内容：

- HTTP: `18090`
- HTTPS: `18443`
- WebRTC signaling: `13000`
- WebRTC signaling TLS: `13001`
- WebRTC media: `18000`
- ICE: `3478`
- RTSP: `18554`
- gRPC TCP 示例: `50051`

说明：

- gRPC 用 UDS 时，HTTP/HTTPS 和 WebRTC 端口不变
- 前端仍然访问 `http://<host>:18090/index/api/webrtc?...`
- 当前嵌入式 C API 启动 RTC/ICE 时按单个请求端口起服务；如果 `rtc.port` 和 `rtc.tcpPort`、或者 `rtc.icePort` 和 `rtc.iceTcpPort` 配成不同值，程序会优先使用前者并打印 warning

### 默认配置文件查找规则

如果直接启动二进制，配置查找顺序是：

1. 如果传了 `--ini` / `--ssl`，优先使用显式参数
2. 否则优先使用仓库内默认文件
3. 如果仓库默认文件不存在，才回退到“可执行文件同目录”

当前仓库内默认文件：

- `config.ini`: `/home/l/workplace/ZLMediaKit/my_app/conf/config.ini`
- `default.pem`: `/home/l/workplace/ZLMediaKit/my_app/conf/default.pem`

## proto 与核心概念

gRPC 定义见 [proto/media_agent.proto](./proto/media_agent.proto)。

服务：

```proto
service MediaAgent {
  rpc OpenStream(OpenStreamRequest) returns (OpenStreamResponse);
  rpc CloseStream(CloseStreamRequest) returns (CloseStreamResponse);
  rpc GetStream(GetStreamRequest) returns (GetStreamResponse);
  rpc ListStreams(ListStreamsRequest) returns (ListStreamsResponse);
}
```

枚举：

- `RTP_TYPE_TCP = 0`
- `RTP_TYPE_UDP = 1`
- `RTP_TYPE_MULTICAST = 2`

状态：

- `STREAM_STATE_OPENING`
- `STREAM_STATE_ONLINE`
- `STREAM_STATE_OFFLINE`
- `STREAM_STATE_ERROR`
- `STREAM_STATE_CLOSING`

流唯一键：

```text
<vhost>/<app>/<stream>
```

例如：

```text
__defaultVhost__/live/cam01
```

返回给 Go 的内部 RTSP 地址格式：

```text
rtsp://<public_host>:<rtsp_port>/<app>/<stream>
```

如果 `vhost != __defaultVhost__`，则追加：

```text
?vhost=<vhost>
```

例如：

```text
rtsp://127.0.0.1:18554/live/cam01
rtsp://10.10.0.12:18554/live/cam01?vhost=my_vhost
```

`public_host` 不是自动推断值，而是显式回传地址。
如果消费者不在本机，就不要继续用 `127.0.0.1`。

## gRPC API 说明

### `OpenStream`

作用：

- 创建一路代理拉流
- 在同一进程内注册一路 ZLM 流
- 返回内部 RTSP 地址和当前状态

关键字段：

- `source_url`: 外部源地址
- `vhost`: 空字符串时内部会转成 `__defaultVhost__`
- `app`
- `stream`
- `rtp_type`: 拉 RTSP 源时的 RTP 传输模式，通常用 `RTP_TYPE_TCP`
- `retry_count`: 当前实现中传 `0` 会转成 `-1`，即无限重试
- `timeout_sec`: 等待首次 play result 的秒数

行为约束：

- 同一个 `vhost/app/stream` 如果绑定不同 `source_url`，返回 `ALREADY_EXISTS`
- 同一个 `vhost/app/stream` 且 `source_url` 相同，会复用现有记录，`created=false`
- `state=OPENING` 不等于失败，只表示流还没 ready，后续继续调 `GetStream`

### `GetStream`

作用：

- 查询某一路流当前状态
- 用于 `OpenStream` 之后轮询 `ONLINE`
- 用于获取最新 `last_error`

### `ListStreams`

作用：

- 列出当前由 `media-agent` 管理的全部流

注意：

- 这里只返回 agent 自己维护的注册表
- 不是扫描 ZLM 全量 MediaSource

### `CloseStream`

作用：

- 按 `vhost/app/stream` 关闭并释放代理拉流对象
- 成功后会把这一路从 agent 注册表里移除

## grpcurl 用法

### 共同说明

这版没有打开 gRPC reflection，所以调 `grpcurl` 时不要假设裸 `grpcurl list` 能工作。
推荐始终带上：

- `-import-path /home/l/workplace/ZLMediaKit/my_app/proto`
- `-proto media_agent.proto`

### TCP 用例

#### `OpenStream`

```bash
grpcurl -plaintext \
  -import-path /home/l/workplace/ZLMediaKit/my_app/proto \
  -proto media_agent.proto \
  -d '{
    "sourceUrl": "rtsp://admin:admin@192.168.1.10:554/Streaming/Channels/101",
    "vhost": "__defaultVhost__",
    "app": "live",
    "stream": "cam01",
    "rtpType": "RTP_TYPE_TCP",
    "retryCount": -1,
    "timeoutSec": 10
  }' \
  127.0.0.1:50051 \
  zlmediakit.my_app.v1.MediaAgent/OpenStream
```

#### `GetStream`

```bash
grpcurl -plaintext \
  -import-path /home/l/workplace/ZLMediaKit/my_app/proto \
  -proto media_agent.proto \
  -d '{
    "vhost": "__defaultVhost__",
    "app": "live",
    "stream": "cam01"
  }' \
  127.0.0.1:50051 \
  zlmediakit.my_app.v1.MediaAgent/GetStream
```

#### `ListStreams`

```bash
grpcurl -plaintext \
  -import-path /home/l/workplace/ZLMediaKit/my_app/proto \
  -proto media_agent.proto \
  -d '{}' \
  127.0.0.1:50051 \
  zlmediakit.my_app.v1.MediaAgent/ListStreams
```

#### `CloseStream`

```bash
grpcurl -plaintext \
  -import-path /home/l/workplace/ZLMediaKit/my_app/proto \
  -proto media_agent.proto \
  -d '{
    "vhost": "__defaultVhost__",
    "app": "live",
    "stream": "cam01"
  }' \
  127.0.0.1:50051 \
  zlmediakit.my_app.v1.MediaAgent/CloseStream
```

### UDS 用例

`-unix` 模式下的顺序要注意：

1. 先写所有 flags
2. 再写 UDS 路径
3. 最后写 `list`、`describe` 或 RPC 方法名

不要把 `/tmp/zlm_media_agent.sock` 提前放到 flags 前面。

#### 查看服务描述

```bash
grpcurl -plaintext -unix \
  -import-path /home/l/workplace/ZLMediaKit/my_app/proto \
  -proto media_agent.proto \
  /tmp/zlm_media_agent.sock \
  describe zlmediakit.my_app.v1.MediaAgent
```

#### `OpenStream`

```bash
grpcurl -plaintext -unix \
  -import-path /home/l/workplace/ZLMediaKit/my_app/proto \
  -proto media_agent.proto \
  -d '{
    "sourceUrl": "rtsp://admin:admin@192.168.1.10:554/Streaming/Channels/101",
    "vhost": "__defaultVhost__",
    "app": "live",
    "stream": "cam01",
    "rtpType": "RTP_TYPE_TCP",
    "retryCount": -1,
    "timeoutSec": 10
  }' \
  /tmp/zlm_media_agent.sock \
  zlmediakit.my_app.v1.MediaAgent/OpenStream
```

#### `GetStream`

```bash
grpcurl -plaintext -unix \
  -import-path /home/l/workplace/ZLMediaKit/my_app/proto \
  -proto media_agent.proto \
  -d '{
    "vhost": "__defaultVhost__",
    "app": "live",
    "stream": "cam01"
  }' \
  /tmp/zlm_media_agent.sock \
  zlmediakit.my_app.v1.MediaAgent/GetStream
```

#### `ListStreams`

```bash
grpcurl -plaintext -unix \
  -import-path /home/l/workplace/ZLMediaKit/my_app/proto \
  -proto media_agent.proto \
  -d '{}' \
  /tmp/zlm_media_agent.sock \
  zlmediakit.my_app.v1.MediaAgent/ListStreams
```

#### `CloseStream`

```bash
grpcurl -plaintext -unix \
  -import-path /home/l/workplace/ZLMediaKit/my_app/proto \
  -proto media_agent.proto \
  -d '{
    "vhost": "__defaultVhost__",
    "app": "live",
    "stream": "cam01"
  }' \
  /tmp/zlm_media_agent.sock \
  zlmediakit.my_app.v1.MediaAgent/CloseStream
```

## 推荐调用时序

推荐的时序是：

1. Go 调 `OpenStream`
2. 如果返回 `OPENING`，继续调 `GetStream`
3. 等到 `state == ONLINE && registered == true`
4. 内部模块可以消费返回的 `rtsp_url`
5. 浏览器或其他 WebRTC 使用者再用同一个 `app/stream` 调 `/index/api/webrtc`
6. 流不再使用时，由 Go 调 `CloseStream`

典型伪流程：

```text
Go -> OpenStream
Go <- created=true, state=OPENING, rtsp_url=rtsp://127.0.0.1:18554/live/cam01
Go -> GetStream
Go <- state=ONLINE, registered=true
Browser -> POST /index/api/webrtc?app=live&stream=cam01&type=play
Browser <- answer sdp json
Go -> CloseStream
```

## WebRTC 用法

### 先决条件

在用 `/index/api/webrtc` 之前，必须先保证这一路流已经由同一个 `my_app` 进程注册成功。
也就是说，通常要先经过 gRPC：

1. `OpenStream`
2. `GetStream` 轮询到 `ONLINE`
3. `registered == true`
4. 再发起 WebRTC 协商

如果你把同一个 `app/stream` 拿到另一个 standalone `mediaserver` 进程去调 `/index/api/webrtc`，它不会自动共享这一路流。

### HTTP 接口

播放场景的接口形式：

```text
POST http://<host>:<http.port>/index/api/webrtc?app=<app>&stream=<stream>&type=play
```

如果启用 HTTPS，也可以：

```text
POST https://<host>:<https.port>/index/api/webrtc?app=<app>&stream=<stream>&type=play
```

字段说明：

- `app`: 必须和前面 gRPC `OpenStream` 时使用的 `app` 一致
- `stream`: 必须和前面 gRPC `OpenStream` 时使用的 `stream` 一致
- `type`: 当前底层支持 `play`、`push`、`echo`，前端播放通常用 `play`
- HTTP body: 原始 offer SDP 字符串

成功返回示例：

```json
{
  "sdp": "v=0\r\n...",
  "type": "answer",
  "code": 0
}
```

失败返回示例：

```json
{
  "msg": "stream not found",
  "code": -1
}
```

重要说明：

- WebRTC 仍然走 HTTP/HTTPS
- 就算 gRPC 改成了 UDS，这个 URL 也不变
- 浏览器不会直接访问 UDS socket

### curl 用例

这个用例适合其他非浏览器 WebRTC 使用者，或者你已经手里有一份 `offer.sdp`：

```bash
curl -sS \
  -X POST \
  'http://127.0.0.1:18090/index/api/webrtc?app=live&stream=cam01&type=play' \
  -H 'Content-Type: application/sdp' \
  --data-binary @offer.sdp
```

### 浏览器前端用例

最小播放示例：

```html
<video id="video" autoplay playsinline controls></video>
<script>
async function startPlay() {
  const pc = new RTCPeerConnection();
  const video = document.getElementById("video");

  pc.ontrack = (event) => {
    if (!video.srcObject) {
      video.srcObject = event.streams[0];
    }
  };

  pc.addTransceiver("audio", { direction: "recvonly" });
  pc.addTransceiver("video", { direction: "recvonly" });

  const offer = await pc.createOffer();
  await pc.setLocalDescription(offer);

  const response = await fetch(
    "http://127.0.0.1:18090/index/api/webrtc?app=live&stream=cam01&type=play",
    {
      method: "POST",
      headers: {
        "Content-Type": "application/sdp"
      },
      body: offer.sdp
    }
  );

  const answer = await response.json();
  if (answer.code !== 0) {
    throw new Error(answer.msg || "webrtc negotiate failed");
  }

  await pc.setRemoteDescription({
    type: "answer",
    sdp: answer.sdp
  });
}

startPlay().catch((err) => {
  console.error(err);
});
</script>
```

如果页面本身需要摄像头、麦克风或部署在浏览器安全上下文要求更严格的场景，请优先走 HTTPS 页面和 HTTPS `/index/api/webrtc`。

## 当前限制和注意事项

### 1. gRPC 仍只回传内部 RTSP，不直接回传 WebRTC answer

这版已经有 `/index/api/webrtc`，但 WebRTC 协商仍然走 HTTP，不走 gRPC。

这意味着：

- Go 继续用 `OpenStream` / `GetStream` / `CloseStream` 管理流生命周期
- 前端继续按 HTTP 方式调 `/index/api/webrtc`
- 不需要额外维护一个 standalone `mediaserver` 去服务同一批流

### 2. 当前只实现最小 WebRTC HTTP 入口

当前只保证：

- `/index/api/webrtc` 可用
- HTTP/HTTPS、RTSP、RTC、signaling、ICE 会随 `my_app` 一起启动

当前没有完整搬运 standalone `mediaserver` 的这些能力：

- 全量 Web API
- `webassist`
- 其他运维页面
- 更多附加 WebRTC 管理接口

### 3. `on_close` 后会释放 `mk_proxy_player`

当前实现遵循 ZLMediaKit C API 的使用方式：

- 一旦底层流关闭并触发 `on_close`
- 当前实现会把 `player` 释放掉
- 该条记录会变成离线状态
- 如果需要重新拉起，应由 Go 重新调用 `OpenStream`

### 4. gRPC reflection 没开

所以调试时推荐：

- `grpcurl -import-path -proto ...`
- 或者直接用 Go/C++ stub

### 5. 当前无鉴权

目前：

- gRPC 无额外鉴权层
- `/index/api/webrtc` 也无额外鉴权层
- CORS 当前允许 `*`

如果后面要上线到多租户或公网环境，这一块必须补上。

## 建议的下一步

如果后面继续往下做，比较顺的顺序是：

1. 在 Go 侧封装 `OpenAndWaitReady`
2. 增加最小集成测试：Open -> Get -> WebRTC -> Close
3. 视需要再补更多 Web API，而不是先把 WebRTC 收进 gRPC
4. 如果需要板级或交叉编译现场说明，另外维护 [readme.txt](./readme.txt) 这样的环境备注文件
