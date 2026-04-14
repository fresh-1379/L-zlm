#include <cerrno>
#include <chrono>
#include <condition_variable>
#include <cstdint>
#include <cstdlib>
#include <cstring>
#include <fstream>
#include <iostream>
#include <memory>
#include <mutex>
#include <sstream>
#include <string>
#include <sys/stat.h>
#include <unistd.h>
#include <unordered_map>
#include <utility>
#include <vector>

#include <grpcpp/grpcpp.h>

#include "media_agent.grpc.pb.h"
#include "mk_mediakit.h"

namespace pb = zlmediakit::my_app::v1;

namespace {

constexpr const char *kDefaultVhost = "__defaultVhost__";

#ifndef MY_APP_DEFAULT_INI_PATH
#define MY_APP_DEFAULT_INI_PATH ""
#endif

#ifndef MY_APP_DEFAULT_SSL_PATH
#define MY_APP_DEFAULT_SSL_PATH ""
#endif

struct AppOptions {
    std::string grpc_mode = "tcp";
    std::string grpc_listen = "0.0.0.0:50051";
    std::string grpc_uds_path;
    std::string public_host = "127.0.0.1";
    std::string ini_path;
    std::string ssl_path;
    uint16_t rtsp_port = 8554;
    int log_level = 0;
    int log_mask = LOG_CONSOLE;
    int thread_num = 0;
};

struct StreamEntry {
    std::string key;
    std::string vhost;
    std::string app;
    std::string stream;
    std::string source_url;
    std::string rtsp_url;
    std::string last_error;
    pb::StreamState state = pb::STREAM_STATE_OPENING;
    bool registered = false;
    bool play_result_received = false;
    bool play_success = false;
    mk_proxy_player player = nullptr;
    int64_t created_unix_ms = 0;
};

struct CallbackContext {
    std::string key;
};

void free_callback_context(void *ptr) {
    delete static_cast<CallbackContext *>(ptr);
}

int64_t now_unix_ms() {
    using namespace std::chrono;
    return duration_cast<milliseconds>(system_clock::now().time_since_epoch()).count();
}

std::string make_key(const std::string &vhost, const std::string &app, const std::string &stream) {
    return vhost + "/" + app + "/" + stream;
}

bool file_exists(const std::string &path) {
    return !path.empty() && std::ifstream(path.c_str()).good();
}

std::string make_errno_message(const std::string &prefix, int err) {
    std::ostringstream oss;
    oss << prefix << ": " << std::strerror(err);
    return oss.str();
}

std::string parent_dir(const std::string &path) {
    const auto pos = path.find_last_of('/');
    if (pos == std::string::npos) {
        return ".";
    }
    if (pos == 0) {
        return "/";
    }
    return path.substr(0, pos);
}

bool use_grpc_uds(const AppOptions &options) {
    return options.grpc_mode == "uds";
}

std::string grpc_bind_target(const AppOptions &options) {
    if (!use_grpc_uds(options)) {
        return options.grpc_listen;
    }
    if (!options.grpc_uds_path.empty() && options.grpc_uds_path.front() == '/') {
        return "unix://" + options.grpc_uds_path;
    }
    return "unix:" + options.grpc_uds_path;
}

bool validate_grpc_options(const AppOptions &options, std::string *error) {
    if (options.grpc_mode != "tcp" && options.grpc_mode != "uds") {
        *error = "unsupported --grpc_mode, expected tcp or uds";
        return false;
    }
    if (!use_grpc_uds(options)) {
        if (options.grpc_listen.empty()) {
            *error = "--grpc_listen is required when --grpc_mode=tcp";
            return false;
        }
        return true;
    }
    if (options.grpc_uds_path.empty()) {
        *error = "--grpc_uds_path is required when --grpc_mode=uds";
        return false;
    }

    struct stat st;
    std::memset(&st, 0, sizeof(st));
    const auto dir = parent_dir(options.grpc_uds_path);
    if (::stat(dir.c_str(), &st) != 0) {
        *error = make_errno_message("failed to stat grpc_uds_path parent " + dir, errno);
        return false;
    }
    if (!S_ISDIR(st.st_mode)) {
        *error = "grpc_uds_path parent is not a directory: " + dir;
        return false;
    }
    return true;
}

bool remove_stale_grpc_uds_socket(const AppOptions &options, std::string *error) {
    if (!use_grpc_uds(options)) {
        return true;
    }

    struct stat st;
    std::memset(&st, 0, sizeof(st));
    if (::lstat(options.grpc_uds_path.c_str(), &st) != 0) {
        if (errno == ENOENT) {
            return true;
        }
        *error = make_errno_message("failed to inspect grpc_uds_path " + options.grpc_uds_path, errno);
        return false;
    }
    if (!S_ISSOCK(st.st_mode)) {
        *error = "grpc_uds_path already exists and is not a socket: " + options.grpc_uds_path;
        return false;
    }
    if (::unlink(options.grpc_uds_path.c_str()) != 0) {
        *error = make_errno_message("failed to remove stale grpc_uds_path " + options.grpc_uds_path, errno);
        return false;
    }
    return true;
}

class ScopedGrpcUdsCleanup {
public:
    explicit ScopedGrpcUdsCleanup(std::string path)
        : path_(std::move(path)) {}

    ~ScopedGrpcUdsCleanup() {
        if (path_.empty()) {
            return;
        }
        if (::unlink(path_.c_str()) != 0 && errno != ENOENT) {
            std::cerr << make_errno_message("failed to remove grpc_uds_path " + path_, errno) << std::endl;
        }
    }

private:
    std::string path_;
};

const char *safe_cstr(const char *value) {
    return value ? value : "";
}

uint16_t parse_port_value(const char *value) {
    if (!value || !*value) {
        return 0;
    }
    errno = 0;
    char *end = nullptr;
    const unsigned long parsed = std::strtoul(value, &end, 10);
    if (errno != 0 || end == value || *end != 0 || parsed > 65535UL) {
        return 0;
    }
    return static_cast<uint16_t>(parsed);
}

uint16_t get_option_port(const char *key) {
    return parse_port_value(mk_get_option(key));
}

void log_started_server(const char *name, uint16_t port) {
    std::cout << "media-agent " << name << " listening on " << port << std::endl;
}

void warn_single_port_config(const char *label, const char *primary_key, const char *secondary_key, uint16_t primary, uint16_t secondary) {
    if (primary && secondary && primary != secondary) {
        std::cerr << "warning: " << label << " C API uses a single port; ignoring "
                  << secondary_key << "=" << secondary << " and using "
                  << primary_key << "=" << primary << std::endl;
    }
}

std::string json_escape(const char *input) {
    std::ostringstream oss;
    for (unsigned char ch : std::string(safe_cstr(input))) {
        switch (ch) {
        case 0x22:
            oss << "\\\"";
            break;
        case 0x5C:
            oss << "\\\\";
            break;
        case 0x08:
            oss << "\\b";
            break;
        case 0x0C:
            oss << "\\f";
            break;
        case 0x0A:
            oss << "\\n";
            break;
        case 0x0D:
            oss << "\\r";
            break;
        case 0x09:
            oss << "\\t";
            break;
        default:
            if (ch < 0x20) {
                static const char *hex = "0123456789abcdef";
                oss << "\\u00" << hex[(ch >> 4) & 0x0F] << hex[ch & 0x0F];
            } else {
                oss << static_cast<char>(ch);
            }
            break;
        }
    }
    return oss.str();
}

void send_json_response(const mk_http_response_invoker invoker, int response_code, const std::string &body) {
    const char *response_header[] = {
        "Content-Type", "application/json",
        "Access-Control-Allow-Origin", "*",
        "Access-Control-Allow-Methods", "GET, POST, OPTIONS",
        "Access-Control-Allow-Headers", "Content-Type, Authorization, X-Requested-With",
        nullptr
    };
    mk_http_response_invoker_do_string(invoker, response_code, response_header, body.c_str());
}

void send_empty_response(const mk_http_response_invoker invoker, int response_code) {
    const char *response_header[] = {
        "Access-Control-Allow-Origin", "*",
        "Access-Control-Allow-Methods", "GET, POST, OPTIONS",
        "Access-Control-Allow-Headers", "Content-Type, Authorization, X-Requested-With",
        nullptr
    };
    mk_http_response_invoker_do_string(invoker, response_code, response_header, "");
}

void send_error_response(const mk_http_response_invoker invoker, int response_code, const char *message) {
    std::ostringstream oss;
    oss << "{\"code\":-1,\"msg\":\"" << json_escape(message) << "\"}";
    send_json_response(invoker, response_code, oss.str());
}

std::string make_webrtc_rtc_url(const mk_parser parser) {
    const char *host_header = mk_parser_get_header(parser, "Host");
    const std::string host = *safe_cstr(host_header) ? safe_cstr(host_header) : "127.0.0.1";
    const std::string app = safe_cstr(mk_parser_get_url_param(parser, "app"));
    const std::string stream = safe_cstr(mk_parser_get_url_param(parser, "stream"));
    std::string rtc_url = "rtc://" + host + "/" + app + "/" + stream;
    const std::string params = safe_cstr(mk_parser_get_url_params(parser));
    if (!params.empty()) {
        rtc_url += "?";
        rtc_url += params;
    }
    return rtc_url;
}

void API_CALL on_webrtc_answer_sdp(void *user_data, const char *answer, const char *err) {
    auto invoker = static_cast<mk_http_response_invoker>(user_data);
    std::ostringstream oss;
    if (answer) {
        oss << "{\"sdp\":\"" << json_escape(answer) << "\",\"type\":\"answer\",\"code\":0}";
    } else {
        oss << "{\"msg\":\"" << json_escape(err) << "\",\"code\":-1}";
    }
    send_json_response(invoker, 200, oss.str());
    mk_http_response_invoker_clone_release(invoker);
}

void API_CALL on_http_request(const mk_parser parser,
                              const mk_http_response_invoker invoker,
                              int *consumed,
                              const mk_sock_info) {
    const char *url = mk_parser_get_url(parser);
    if (!url || std::strcmp(url, "/index/api/webrtc") != 0) {
        *consumed = 0;
        return;
    }

    *consumed = 1;
    const std::string method = safe_cstr(mk_parser_get_method(parser));
    if (method == "OPTIONS") {
        send_empty_response(invoker, 200);
        return;
    }
    if (method != "POST") {
        send_error_response(invoker, 405, "method not allowed");
        return;
    }

    const char *app = mk_parser_get_url_param(parser, "app");
    const char *stream = mk_parser_get_url_param(parser, "stream");
    const char *type = mk_parser_get_url_param(parser, "type");
    const char *offer = mk_parser_get_content(parser, nullptr);
    if (!app || !*app) {
        send_error_response(invoker, 400, "app is required");
        return;
    }
    if (!stream || !*stream) {
        send_error_response(invoker, 400, "stream is required");
        return;
    }
    if (!type || !*type) {
        send_error_response(invoker, 400, "type is required");
        return;
    }
    if (!offer || !*offer) {
        send_error_response(invoker, 400, "http body(webrtc offer sdp) is empty");
        return;
    }

    const auto rtc_url = make_webrtc_rtc_url(parser);
    mk_webrtc_get_answer_sdp(mk_http_response_invoker_clone(invoker), on_webrtc_answer_sdp, type, offer, rtc_url.c_str());
}

std::string parse_flag_value(const std::string &arg, const std::string &name) {
    const auto prefix = "--" + name + "=";
    if (arg.compare(0, prefix.size(), prefix) == 0) {
        return arg.substr(prefix.size());
    }
    return std::string();
}

void apply_flag(const std::string &arg, AppOptions &options) {
    std::string value;

    value = parse_flag_value(arg, "grpc_mode");
    if (!value.empty()) {
        options.grpc_mode = value;
        return;
    }

    value = parse_flag_value(arg, "grpc_listen");
    if (!value.empty()) {
        options.grpc_listen = value;
        return;
    }

    value = parse_flag_value(arg, "grpc_uds_path");
    if (!value.empty()) {
        options.grpc_uds_path = value;
        return;
    }

    value = parse_flag_value(arg, "public_host");
    if (!value.empty()) {
        options.public_host = value;
        return;
    }

    value = parse_flag_value(arg, "ini");
    if (!value.empty()) {
        options.ini_path = value;
        return;
    }

    value = parse_flag_value(arg, "ssl");
    if (!value.empty()) {
        options.ssl_path = value;
        return;
    }

    value = parse_flag_value(arg, "rtsp_port");
    if (!value.empty()) {
        options.rtsp_port = static_cast<uint16_t>(std::stoi(value));
        return;
    }

    value = parse_flag_value(arg, "log_level");
    if (!value.empty()) {
        options.log_level = std::stoi(value);
        return;
    }

    value = parse_flag_value(arg, "thread_num");
    if (!value.empty()) {
        options.thread_num = std::stoi(value);
        return;
    }
}

AppOptions parse_args(int argc, char **argv) {
    AppOptions options;
    for (int i = 1; i < argc; ++i) {
        apply_flag(argv[i], options);
    }
    return options;
}

void set_stream_info(const StreamEntry &entry, pb::StreamInfo *out) {
    out->set_key(entry.key);
    out->set_vhost(entry.vhost);
    out->set_app(entry.app);
    out->set_stream(entry.stream);
    out->set_source_url(entry.source_url);
    out->set_rtsp_url(entry.rtsp_url);
    out->set_state(entry.state);
    out->set_registered(entry.registered);
    out->set_last_error(entry.last_error);
    out->set_created_unix_ms(entry.created_unix_ms);
    if (entry.player) {
        out->set_reader_count(mk_proxy_player_total_reader_count(entry.player));
    } else {
        out->set_reader_count(0);
    }
}

class MediaAgentManager;
MediaAgentManager *g_manager = nullptr;

class MediaAgentManager {
public:
    explicit MediaAgentManager(AppOptions options)
        : options_(std::move(options)) {}

    ~MediaAgentManager() {
        stop();
    }

    bool start() {
        if (started_) {
            return true;
        }

        const std::string repo_ini = file_exists(MY_APP_DEFAULT_INI_PATH) ? MY_APP_DEFAULT_INI_PATH : "";
        const std::string repo_ssl = file_exists(MY_APP_DEFAULT_SSL_PATH) ? MY_APP_DEFAULT_SSL_PATH : "";

        char *exe_ini = nullptr;
        char *exe_ssl = nullptr;
        if (options_.ini_path.empty() && repo_ini.empty()) {
            exe_ini = mk_util_get_exe_dir("config.ini");
        }
        if (options_.ssl_path.empty() && repo_ssl.empty()) {
            exe_ssl = mk_util_get_exe_dir("default.pem");
        }

        const std::string ini_path = options_.ini_path.empty()
                                         ? (repo_ini.empty() ? (exe_ini ? exe_ini : "") : repo_ini)
                                         : options_.ini_path;
        const std::string ssl_path = options_.ssl_path.empty()
                                         ? (repo_ssl.empty() ? (exe_ssl ? exe_ssl : "") : repo_ssl)
                                         : options_.ssl_path;
        if (ini_path.empty()) {
            if (exe_ini) {
                mk_free(exe_ini);
            }
            if (exe_ssl) {
                mk_free(exe_ssl);
            }
            std::cerr << "failed to resolve config.ini; pass --ini=/path/to/config.ini" << std::endl;
            return false;
        }

        mk_config config;
        std::memset(&config, 0, sizeof(config));
        config.thread_num = options_.thread_num;
        config.log_level = options_.log_level;
        config.log_mask = options_.log_mask;
        config.log_file_path = nullptr;
        config.log_file_days = 0;
        config.ini_is_path = 1;
        config.ini = ini_path.c_str();
        config.ssl_is_path = 1;
        config.ssl = ssl_path.empty() ? nullptr : ssl_path.c_str();
        config.ssl_pwd = nullptr;

        mk_env_init(&config);

        if (exe_ini) {
            mk_free(exe_ini);
        }
        if (exe_ssl) {
            mk_free(exe_ssl);
        }

        const auto http_port = get_option_port("http.port");
        if (http_port) {
            const auto actual_http_port = mk_http_server_start(http_port, 0);
            if (!actual_http_port) {
                std::cerr << "failed to start ZLM HTTP server on port " << http_port << std::endl;
                mk_stop_all_server();
                return false;
            }
            log_started_server("HTTP", actual_http_port);
        }

        const auto https_port = get_option_port("http.sslport");
        if (https_port) {
            const auto actual_https_port = mk_http_server_start(https_port, 1);
            if (!actual_https_port) {
                std::cerr << "failed to start ZLM HTTPS server on port " << https_port << std::endl;
                mk_stop_all_server();
                return false;
            }
            log_started_server("HTTPS", actual_https_port);
        }

        const auto signaling_port = get_option_port("rtc.signalingPort");
        if (signaling_port) {
            const auto actual_signaling_port = mk_signaling_server_start(signaling_port, 0);
            if (!actual_signaling_port) {
                std::cerr << "failed to start ZLM WebRTC signaling server on port " << signaling_port << std::endl;
                mk_stop_all_server();
                return false;
            }
            log_started_server("WebRTC signaling", actual_signaling_port);
        }

        const auto signaling_ssl_port = get_option_port("rtc.signalingSslPort");
        if (signaling_ssl_port) {
            const auto actual_signaling_ssl_port = mk_signaling_server_start(signaling_ssl_port, 1);
            if (!actual_signaling_ssl_port) {
                std::cerr << "failed to start ZLM WebRTC signaling TLS server on port " << signaling_ssl_port << std::endl;
                mk_stop_all_server();
                return false;
            }
            log_started_server("WebRTC signaling TLS", actual_signaling_ssl_port);
        }

        const auto rtc_port = get_option_port("rtc.port");
        const auto rtc_tcp_port = get_option_port("rtc.tcpPort");
        warn_single_port_config("rtc", "rtc.port", "rtc.tcpPort", rtc_port, rtc_tcp_port);
        const auto requested_rtc_port = rtc_port ? rtc_port : rtc_tcp_port;
        if (requested_rtc_port) {
            const auto actual_rtc_port = mk_rtc_server_start(requested_rtc_port);
            if (!actual_rtc_port) {
                std::cerr << "failed to start ZLM WebRTC media server on port " << requested_rtc_port << std::endl;
                mk_stop_all_server();
                return false;
            }
            log_started_server("WebRTC media", actual_rtc_port);
        }

        const auto actual_rtsp_port = mk_rtsp_server_start(options_.rtsp_port, 0);
        if (!actual_rtsp_port) {
            std::cerr << "failed to start ZLM RTSP server on port " << options_.rtsp_port << std::endl;
            mk_stop_all_server();
            return false;
        }
        options_.rtsp_port = actual_rtsp_port;
        log_started_server("RTSP", actual_rtsp_port);

        const auto ice_port = get_option_port("rtc.icePort");
        const auto ice_tcp_port = get_option_port("rtc.iceTcpPort");
        warn_single_port_config("ice", "rtc.icePort", "rtc.iceTcpPort", ice_port, ice_tcp_port);
        const auto requested_ice_port = ice_port ? ice_port : ice_tcp_port;
        if (requested_ice_port) {
            mk_ice_server_start(requested_ice_port);
            std::cout << "media-agent requested WebRTC ICE on " << requested_ice_port << std::endl;
        }

        mk_events events;
        std::memset(&events, 0, sizeof(events));
        events.on_mk_media_changed = &MediaAgentManager::on_media_changed;
        events.on_mk_http_request = &on_http_request;
        mk_events_listen(&events);

        g_manager = this;
        started_ = true;
        return true;
    }

    void stop() {
        std::vector<mk_proxy_player> players;
        {
            std::lock_guard<std::mutex> lock(mutex_);
            if (!started_) {
                return;
            }
            for (const auto &item : streams_) {
                if (item.second->player) {
                    players.push_back(item.second->player);
                    item.second->player = nullptr;
                }
            }
            streams_.clear();
        }

        for (auto player : players) {
            mk_proxy_player_release(player);
        }

        g_manager = nullptr;
        mk_stop_all_server();
        started_ = false;
    }

    grpc::Status open_stream(const pb::OpenStreamRequest &request, pb::OpenStreamResponse *response) {
        const auto vhost = request.vhost().empty() ? std::string(kDefaultVhost) : request.vhost();
        if (request.source_url().empty()) {
            return grpc::Status(grpc::StatusCode::INVALID_ARGUMENT, "source_url is required");
        }
        if (request.app().empty()) {
            return grpc::Status(grpc::StatusCode::INVALID_ARGUMENT, "app is required");
        }
        if (request.stream().empty()) {
            return grpc::Status(grpc::StatusCode::INVALID_ARGUMENT, "stream is required");
        }

        const auto key = make_key(vhost, request.app(), request.stream());
        {
            std::lock_guard<std::mutex> lock(mutex_);
            auto it = streams_.find(key);
            if (it != streams_.end()) {
                if (it->second->source_url != request.source_url()) {
                    return grpc::Status(grpc::StatusCode::ALREADY_EXISTS, "stream key already exists with a different source_url");
                }
                if (it->second->player) {
                    response->set_created(false);
                    set_stream_info(*it->second, response->mutable_stream());
                    return grpc::Status::OK;
                }
                streams_.erase(it);
            }
        }

        mk_ini option = mk_ini_create();
        mk_ini_set_option_int(option, "enable_rtsp", 1);
        mk_ini_set_option_int(option, "enable_hls", 0);
        mk_ini_set_option_int(option, "enable_mp4", 0);
        mk_ini_set_option_int(option, "enable_rtmp", 0);
        mk_ini_set_option_int(option, "enable_ts", 0);
        mk_ini_set_option_int(option, "enable_fmp4", 0);
        mk_ini_set_option_int(option, "enable_audio", 1);

        int retry_count = request.retry_count();
        if (retry_count == 0) {
            retry_count = -1;
        }
        mk_proxy_player player = mk_proxy_player_create4(vhost.c_str(), request.app().c_str(), request.stream().c_str(), option, retry_count);
        mk_ini_release(option);

        if (!player) {
            return grpc::Status(grpc::StatusCode::INTERNAL, "failed to create mk_proxy_player");
        }

        auto entry = std::make_shared<StreamEntry>();
        entry->key = key;
        entry->vhost = vhost;
        entry->app = request.app();
        entry->stream = request.stream();
        entry->source_url = request.source_url();
        entry->rtsp_url = make_rtsp_url(vhost, request.app(), request.stream());
        entry->state = pb::STREAM_STATE_OPENING;
        entry->created_unix_ms = now_unix_ms();
        entry->player = player;

        auto *play_ctx = new CallbackContext{key};
        auto *close_ctx = new CallbackContext{key};
        mk_proxy_player_set_on_play_result(player, &MediaAgentManager::on_proxy_play_result, play_ctx, &free_callback_context);
        mk_proxy_player_set_on_close2(player, &MediaAgentManager::on_proxy_close, close_ctx, &free_callback_context);

        const auto rtp_type = std::to_string(static_cast<int>(request.rtp_type()));
        mk_proxy_player_set_option(player, "rtp_type", rtp_type.c_str());

        const int timeout_sec = request.timeout_sec() > 0 ? request.timeout_sec() : 15;
        const auto timeout_ms = std::to_string(timeout_sec * 1000);
        mk_proxy_player_set_option(player, "protocol_timeout_ms", timeout_ms.c_str());
        mk_proxy_player_set_option(player, "media_timeout_ms", timeout_ms.c_str());

        {
            std::lock_guard<std::mutex> lock(mutex_);
            streams_[key] = entry;
        }

        mk_proxy_player_play(player, request.source_url().c_str());

        {
            std::unique_lock<std::mutex> lock(mutex_);
            cv_.wait_for(lock, std::chrono::seconds(timeout_sec), [&]() {
                auto it = streams_.find(key);
                return it == streams_.end() || it->second->play_result_received;
            });

            auto it = streams_.find(key);
            if (it == streams_.end()) {
                return grpc::Status(grpc::StatusCode::INTERNAL, "stream disappeared while opening");
            }
            set_stream_info(*it->second, response->mutable_stream());
        }

        response->set_created(true);
        return grpc::Status::OK;
    }

    grpc::Status close_stream(const pb::CloseStreamRequest &request, pb::CloseStreamResponse *response) {
        const auto vhost = request.vhost().empty() ? std::string(kDefaultVhost) : request.vhost();
        if (request.app().empty()) {
            return grpc::Status(grpc::StatusCode::INVALID_ARGUMENT, "app is required");
        }
        if (request.stream().empty()) {
            return grpc::Status(grpc::StatusCode::INVALID_ARGUMENT, "stream is required");
        }

        const auto key = make_key(vhost, request.app(), request.stream());
        mk_proxy_player player = nullptr;
        {
            std::lock_guard<std::mutex> lock(mutex_);
            auto it = streams_.find(key);
            if (it == streams_.end()) {
                return grpc::Status(grpc::StatusCode::NOT_FOUND, "stream not found");
            }
            it->second->state = pb::STREAM_STATE_CLOSING;
            player = it->second->player;
            it->second->player = nullptr;
            streams_.erase(it);
        }

        if (player) {
            mk_proxy_player_release(player);
        }

        response->set_closed(true);
        response->set_key(key);
        cv_.notify_all();
        return grpc::Status::OK;
    }

    grpc::Status get_stream(const pb::GetStreamRequest &request, pb::GetStreamResponse *response) {
        const auto vhost = request.vhost().empty() ? std::string(kDefaultVhost) : request.vhost();
        if (request.app().empty()) {
            return grpc::Status(grpc::StatusCode::INVALID_ARGUMENT, "app is required");
        }
        if (request.stream().empty()) {
            return grpc::Status(grpc::StatusCode::INVALID_ARGUMENT, "stream is required");
        }

        const auto key = make_key(vhost, request.app(), request.stream());
        std::lock_guard<std::mutex> lock(mutex_);
        auto it = streams_.find(key);
        if (it == streams_.end()) {
            return grpc::Status(grpc::StatusCode::NOT_FOUND, "stream not found");
        }
        set_stream_info(*it->second, response->mutable_stream());
        return grpc::Status::OK;
    }

    void list_streams(pb::ListStreamsResponse *response) {
        std::vector<std::shared_ptr<StreamEntry>> snapshot;
        {
            std::lock_guard<std::mutex> lock(mutex_);
            snapshot.reserve(streams_.size());
            for (const auto &item : streams_) {
                snapshot.push_back(item.second);
            }
        }

        for (const auto &entry : snapshot) {
            set_stream_info(*entry, response->add_streams());
        }
    }

private:
    static void API_CALL on_media_changed(int regist, const mk_media_source sender) {
        if (g_manager) {
            g_manager->handle_media_changed(regist, sender);
        }
    }

    static void API_CALL on_proxy_play_result(void *user_data, int err, const char *what, int /*sys_err*/) {
        if (g_manager) {
            auto *ctx = static_cast<CallbackContext *>(user_data);
            g_manager->handle_play_result(ctx->key, err, what ? what : "");
        }
    }

    static void API_CALL on_proxy_close(void *user_data, int err, const char *what, int /*sys_err*/) {
        if (g_manager) {
            auto *ctx = static_cast<CallbackContext *>(user_data);
            g_manager->handle_proxy_close(ctx->key, err, what ? what : "");
        }
    }

    void handle_media_changed(int regist, const mk_media_source sender) {
        if (std::string(mk_media_source_get_schema(sender)) != "rtsp") {
            return;
        }

        const auto key = make_key(mk_media_source_get_vhost(sender), mk_media_source_get_app(sender), mk_media_source_get_stream(sender));
        std::lock_guard<std::mutex> lock(mutex_);
        auto it = streams_.find(key);
        if (it == streams_.end()) {
            return;
        }

        it->second->registered = regist != 0;
        if (regist) {
            it->second->state = pb::STREAM_STATE_ONLINE;
        } else if (it->second->state != pb::STREAM_STATE_CLOSING) {
            it->second->state = pb::STREAM_STATE_OFFLINE;
        }
        cv_.notify_all();
    }

    void handle_play_result(const std::string &key, int err, const std::string &what) {
        std::lock_guard<std::mutex> lock(mutex_);
        auto it = streams_.find(key);
        if (it == streams_.end()) {
            return;
        }

        it->second->play_result_received = true;
        it->second->play_success = (err == 0);
        if (err == 0) {
            it->second->state = pb::STREAM_STATE_ONLINE;
            it->second->last_error.clear();
        } else {
            it->second->state = pb::STREAM_STATE_ERROR;
            it->second->last_error = what;
        }
        cv_.notify_all();
    }

    void handle_proxy_close(const std::string &key, int err, const std::string &what) {
        mk_proxy_player player = nullptr;
        {
            std::lock_guard<std::mutex> lock(mutex_);
            auto it = streams_.find(key);
            if (it == streams_.end()) {
                return;
            }

            player = it->second->player;
            it->second->player = nullptr;
            it->second->registered = false;
            if (it->second->state != pb::STREAM_STATE_CLOSING) {
                it->second->state = pb::STREAM_STATE_OFFLINE;
            }
            if (err != 0 && !what.empty()) {
                it->second->last_error = what;
            }
        }

        if (player) {
            mk_proxy_player_release(player);
        }
        cv_.notify_all();
    }

    std::string make_rtsp_url(const std::string &vhost, const std::string &app, const std::string &stream) const {
        std::ostringstream os;
        os << "rtsp://" << options_.public_host << ":" << options_.rtsp_port << "/" << app << "/" << stream;
        if (!vhost.empty() && vhost != kDefaultVhost) {
            os << "?vhost=" << vhost;
        }
        return os.str();
    }

private:
    AppOptions options_;
    bool started_ = false;
    std::mutex mutex_;
    std::condition_variable cv_;
    std::unordered_map<std::string, std::shared_ptr<StreamEntry>> streams_;
};

class MediaAgentService final : public pb::MediaAgent::Service {
public:
    explicit MediaAgentService(MediaAgentManager &manager)
        : manager_(manager) {}

    grpc::Status OpenStream(grpc::ServerContext * /*context*/,
                            const pb::OpenStreamRequest *request,
                            pb::OpenStreamResponse *response) override {
        return manager_.open_stream(*request, response);
    }

    grpc::Status CloseStream(grpc::ServerContext * /*context*/,
                             const pb::CloseStreamRequest *request,
                             pb::CloseStreamResponse *response) override {
        return manager_.close_stream(*request, response);
    }

    grpc::Status GetStream(grpc::ServerContext * /*context*/,
                           const pb::GetStreamRequest *request,
                           pb::GetStreamResponse *response) override {
        return manager_.get_stream(*request, response);
    }

    grpc::Status ListStreams(grpc::ServerContext * /*context*/,
                             const pb::ListStreamsRequest * /*request*/,
                             pb::ListStreamsResponse *response) override {
        manager_.list_streams(response);
        return grpc::Status::OK;
    }

private:
    MediaAgentManager &manager_;
};

} // namespace

int main(int argc, char **argv) {
    const auto options = parse_args(argc, argv);
    std::string grpc_error;
    if (!validate_grpc_options(options, &grpc_error)) {
        std::cerr << grpc_error << std::endl;
        return 1;
    }
    if (!remove_stale_grpc_uds_socket(options, &grpc_error)) {
        std::cerr << grpc_error << std::endl;
        return 1;
    }

    MediaAgentManager manager(options);
    if (!manager.start()) {
        return 1;
    }

    MediaAgentService service(manager);
    const auto listen_target = grpc_bind_target(options);
    ScopedGrpcUdsCleanup grpc_uds_cleanup(use_grpc_uds(options) ? options.grpc_uds_path : std::string());
    grpc::ServerBuilder builder;
    builder.AddListeningPort(listen_target, grpc::InsecureServerCredentials());
    builder.RegisterService(&service);

    auto server = builder.BuildAndStart();
    if (!server) {
        std::cerr << "failed to start gRPC server on " << listen_target << std::endl;
        return 1;
    }

    std::cout << "media-agent gRPC listening on " << listen_target << std::endl;
    server->Wait();
    return 0;
}
