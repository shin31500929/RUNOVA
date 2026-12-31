"""架空の走行記録を作る。皇居の周りを走ったことにする。使い方: seed.py 出力先"""
import json, math, random, sys, uuid
from datetime import datetime, timedelta, timezone
JST = timezone(timedelta(hours=9)); random.seed(7)
LOOP = [(35.6795,139.7575),(35.6770,139.7545),(35.6772,139.7510),(35.6790,139.7470),(35.6822,139.7447),(35.6852,139.7427),
        (35.6880,139.7437),(35.6905,139.7467),(35.6917,139.7500),(35.6915,139.7545),(35.6912,139.7583),(35.6890,139.7600),(35.6855,139.7612),(35.6822,139.7600)]
def dist(a, b):
    k = math.pi/180*6371008.8
    return math.hypot((b[0]-a[0])*k, (b[1]-a[1])*k*math.cos(math.radians(a[0])))
PTS = LOOP + LOOP[:1]; LEN = [dist(a, b) for a, b in zip(PTS, PTS[1:])]
def at(m):
    m %= sum(LEN)
    for a, b, l in zip(PTS, PTS[1:], LEN):
        if m <= l: return a[0]+(b[0]-a[0])*m/l, a[1]+(b[1]-a[1])*m/l
        m -= l
    return PTS[-1]
def main():
    out = sys.argv[1]
    now = datetime.now(JST)
    def make(days, hour, km, pace, goal_km, goal_pace, device, wobble):
        start = (now - timedelta(days=days)).replace(hour=hour, minute=random.randint(0, 50), second=5, microsecond=0)
        rid = str(uuid.UUID(int=random.getrandbits(128), version=4)).upper()
        ref = (start - datetime(2001, 1, 1, tzinfo=timezone.utc)).total_seconds()
        ev = [{"start": {"_0": {"id": rid, "device": device, "startedAt": ref, "timeZone": "Asia/Tokyo",
               "goal": {"target": {"distance": {"meters": goal_km*1000}}, "paceS": goal_pace}}}}]
        m = t = 0
        while m < km*1000:
            lat, lon = at(m)
            ev.append({"fix": {"_0": {"ms": t*1000, "lat": lat, "lon": lon, "alt": 15.0, "acc": 5.0}}})
            if t % 5 == 0:
                ev.append({"cadence": {"ms": t*1000, "spm": round(168+4*math.sin(t/90)+random.random(), 1)}})
                if device == "watch": ev.append({"heartRate": {"ms": t*1000, "bpm": int(152-35*math.exp(-t/180)+4*math.sin(t/200))}})
            if t % 60 == 0: ev.append({"battery": {"ms": t*1000, "level": round(0.92-t/60*0.002, 3)}})
            m += 1000/(pace*(1+wobble*math.sin(t/260))); t += 1
        ev += [{"systemDistance": {"ms": t*1000, "meters": m*1.006}}, {"end": {"ms": t*1000}}]
        open(f"{out}/{rid}.jsonl", "w").write("".join(json.dumps(e)+"\n" for e in ev))
    make(1, 7, 5.02, 352, 5, 355, "watch", .05)
    make(2, 18, 3.01, 372, 3, 360, "iphone", .06)
    d = 4
    while d < 300:
        make(d, random.choice([6, 7, 18, 19]), random.choice([3.02, 5.03, 5.01, 8.02, 10.03]), random.randint(340, 385), 5, 360, random.choice(["watch", "watch", "iphone"]), random.uniform(.02, .1))
        d += random.randint(2, 7)
if __name__ == "__main__": main()
