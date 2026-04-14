import requests

ZLM_HTTP = "http://127.0.0.1"
ZLM_PLAY_HOST = "192.168.1.20"
SECRET = "你的secret"

def open_camera(camera_id: str, source_rtsp: str):
    app = "live"
    stream = camera_id

    r = requests.post(
        f"{ZLM_HTTP}/index/api/addStreamProxy",
        data={
            "secret": SECRET,
            "vhost": "__defaultVhost__",
            "app": app,
            "stream": stream,
            "url": source_rtsp,
            "enable_rtsp": 1,
            "rtp_type": 0,
            "timeout_sec": 15,
        },
        timeout=20,
    ).json()

    if r["code"] != 0 and "already exists" not in r.get("msg", ""):
        raise RuntimeError(r)

    return {
        "app": app,
        "stream": stream,
        "rtsp_url": f"rtsp://{ZLM_PLAY_HOST}:554/{app}/{stream}",
        "webrtc_url": f"http://{ZLM_PLAY_HOST}/index/api/webrtc?app={app}&stream={stream}&type=play",
    }
