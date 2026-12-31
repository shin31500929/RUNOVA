"""開発用サーバーに、架空の利用者 2 人と走行を作る。ken は、撮影に使う利用者 A にフォローを申請する"""
import json, math, urllib.request, uuid
from datetime import datetime, timedelta, timezone
from seed import at
BASE = "http://127.0.0.1:8080/v1"
def call(method, path, body=None, token=None):
    r = urllib.request.Request(BASE + path, method=method, data=None if body is None else json.dumps(body).encode())
    if token: r.add_header("Authorization", "Bearer " + token)
    data = urllib.request.urlopen(r).read()
    return json.loads(data) if data else None
def login(name): return call("POST", "/auth/sessions", {"provider": "google", "id_token": "dev:" + name, "nonce": "0123456789abcdef"})
def person(name, display, runs):
    token = login(name)["tokens"]["access_token"]
    call("PATCH", "/me", {"display_name": display}, token)
    for hours, km, pace, offset in runs:
        start = datetime.now(timezone.utc) - timedelta(hours=hours)
        n = int(km*1000/3) + 1
        pts = [at(offset + i*3) for i in range(n)]
        ms = [int(i*3*pace) for i in range(n)]
        if name == "ken": pts = [(35.70 + i*3/111195*0.6 + 0.001*math.sin(i/90), 139.79 + i*3/90300*0.5) for i in range(n)]
        iso = lambda t: t.strftime("%Y-%m-%dT%H:%M:%SZ")
        call("PUT", "/runs/" + str(uuid.uuid4()), {"revision": 1, "primary_device": "iphone", "started_at": iso(start), "ended_at": iso(start + timedelta(milliseconds=ms[-1])),
            "time_zone": "Asia/Tokyo", "distance_m": km*1000, "moving_ms": ms[-1], "goal": {"type": "distance", "distance_m": km*1000, "target_pace_s": pace}, "end_reason": "goal_reached",
            "score": {"formula_version": 1, "pace_points": 66, "stability_points": 17, "goal_points": 10, "total": 93}, "splits": [], "cadence": None, "heart_rate": None,
            "gps": [{"segment_no": 1, "source_device": "iphone", "is_filled": False, "elapsed_ms": ms, "lat": [p[0] for p in pts], "lon": [p[1] for p in pts], "altitude_m": [10]*n, "accuracy_m": [5]*n}]}, token)
    return token
if __name__ == "__main__":
    a = login("A")["me"]["id"]
    person("hanako", "花子", [(3, 5, 345, 2500), (60, 8, 360, 1000)])
    ken = person("ken", "けん", [(20, 6, 330, 0)])
    call("PUT", f"/users/{a}/follow", None, ken)
    person("A", "ランナー", [(1, 0.06, 353, 3000), (30, 5, 350, 0)])
    hanako = person("hanako", "花子", [(2, 0.06, 353, 2000)])
    me = login("A")["tokens"]["access_token"]; h = login("hanako")["me"]["id"]
    call("PUT", f"/users/{h}/follow", None, me); call("PUT", f"/me/followers/{a}", None, hanako)
