"""꺼 둔 기능을 대신하는 모의 서버 (표준 라이브러리만). api 는 주소만 바뀌고 코드와 화면은 그대로다.

- LLM  /v1/chat/completions : api 가 보낸 실제 값으로 문장만 만든다. 언어 모델은 쓰지 않는다
- 로그 /loki/...            : 예시 로그. 정상(info) 줄만 준다. 가짜 에러가 원인 진단에 섞이지 않게
- 학습 /jobs                : 2분쯤 걸리는 학습처럼 진행된다. 모델을 만들거나 등록하지 않는다
- 장애 /status /runs        : 기록만 진행된다. 실제 파드와 라인은 건드리지 않는다

기록은 메모리에만 있어 파드가 다시 뜨면 처음 상태로 돌아간다. DEMO_MARK 를 비우면 '예시' 표시가 빠진다.
"""
import json
import os
import re
import secrets
import signal
import threading
import time
from datetime import datetime, timedelta, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlsplit

import chaos_engine as chaos

MARK = os.getenv("DEMO_MARK", "")
LOCK = threading.Lock()


class Refuse(Exception):
    def __init__(self, code, detail):
        self.code, self.detail = code, detail


def tagged(text):
    return f"{MARK} {text}" if MARK else text


def iso(at):
    return datetime.fromtimestamp(at, timezone.utc).isoformat() if at else None


# ---------------------------------------------------------------- LLM
FACT = re.compile(r"^(?!- 참고: )(\S+) (.+?): (.+) \((정상|확인 필요|위험|수집 불가)\)$", re.M)
HELP = re.compile(r"어떻게|방법|사용법|무슨 뜻|뜻이|뭐야|무엇")


def cited(mark):
    return "" if mark == "-" else f" {mark}"


def diagnosis(facts, notes):
    pick = lambda head: [n[len(head):] for n in notes if n.startswith(head)]   # noqa: E731
    mark, name, value, _ = facts[0] if facts else ("-", "대상", "확인 필요", "")
    title, common, steps = pick("오류 이름: "), pick("흔한 원인: "), [n.split(": ", 1)[1] for n in notes if n.startswith("조치 순서 ")]
    unknown = any(n.startswith("원인 확인 못함") for n in notes)
    cause = "원인을 확인하지 못했습니다." if unknown else f"'{title[0] if title else name}'에 해당합니다."
    return "\n".join([
        f"문제 위치: {name} ({value}){cited(mark)}",
        f"원인: {cause}" + (f" 흔한 원인은 다음과 같습니다. {common[0]}" if common else ""),
        f"영향: {', '.join(pick('영향: ')) or '이어진 다른 문제는 보이지 않습니다.'}",
        f"확인할 것: {' '.join(f'{i}) {s}' for i, s in enumerate(steps[:3], 1)) or '등록된 조치가 없습니다. [외부 AI용 복사]를 쓰십시오.'}"])


def manual(system, question):
    """작업자 화면의 사용법 질문: 시스템 글에 있는 설명 가운데 질문과 낱말이 가장 많이 겹치는 줄."""
    words = {w[:2] for w in re.findall(r"[가-힣]{2,}", question)}
    lines = [m.strip() for m in re.findall(r"^- (.+: .+)$", system.split("[화면 사용법]")[-1], re.M)]
    best = max(lines, key=lambda line: sum(w in line.split(":")[0] for w in words), default=None)
    return best if best and any(w in best.split(":")[0] for w in words) else None


def compose(messages):
    system, text = messages[0]["content"], messages[-1]["content"]
    facts, notes = FACT.findall(text), re.findall(r"^- 참고: (.+)$", text, re.M)
    if "이 질문은 '에러 진단'이다" in system:
        return diagnosis(facts, notes)
    if text.startswith("달라진 점:"):
        changed = re.findall(r"^- (.+)$", text.split("\n\n")[0], re.M)
        worse = sum(line.endswith("(나빠짐)") for line in changed)
        return f"지난 확인 뒤 {len(changed)}가지가 달라졌고, 그중 {worse}가지는 나빠졌습니다.\n" + "\n".join(changed[:4])
    question = text.rsplit("질문: ", 1)[-1].split("\n")[0]
    if "[화면 사용법]" in system and HELP.search(question) and (found := manual(system, question)):
        return found
    out = []
    if role := re.search(r"참고 자료 \(.+\):\n- (.+)", text):
        out.append(role[1])
    out += [f"{name}: {level}. {title}." for name, level, title in re.findall(r"^\[(.+?)\] 판정: (.+?) / (.+?)\.?$", text, re.M)]
    trouble = [f for f in facts if f[3] != "정상"]
    out += [f"{label}: {value} ({level}){cited(mark)}" for mark, label, value, level in (trouble or facts)[:3]]
    out += [n for n in notes if n.startswith(("문제 파드", "진행 중 장애"))][:2]
    if not trouble:
        out.append("기준을 넘은 값은 없습니다.")
    return "\n".join(out)


# ---------------------------------------------------------------- 로그 (Loki)
LOGS = {   # 서비스: (몇 초마다 한 줄, 줄 모양들). {a} {b} 는 시각에서 정해지는 숫자라 다시 조회해도 같은 줄이 나온다
    "api": (4, ['INFO:     "GET /ready HTTP/1.1" 200 OK', 'INFO:     "GET /lines HTTP/1.1" 200 OK', 'INFO:     "POST /automation/jobs/{a}/submit HTTP/1.1" 202 Accepted']),
    "web": (6, ['"GET /api/lines HTTP/1.1" 200 {b}', '"GET /api/monitoring/overview HTTP/1.1" 200 {b}', '"GET /api/lines/feed HTTP/1.1" 200 {b}']),
    "model-server": (8, ['INFO:     "POST /infer HTTP/1.1" 200 OK', 'INFO:     "GET /ready HTTP/1.1" 200 OK']),
    "inspection-consumer": (8, ["INFO inspection_consumer: 검사 완료 job={a} {b}ms"]),
    "inspection-publisher": (15, ["INFO outbox_publisher: 작업 전송 job={a}"]),
    "rabbitmq": (30, ["[info] <0.{b}.0> connection accepted"]),
}


def log_lines(query, start, end):
    """최신 줄부터 (시각 ns, 서비스, 글)."""
    only, level = re.search(r'service="([^"]+)"', query), re.search(r'level="([^"]+)"', query)
    find = re.search(r'\|~ ("(?:[^"\\]|\\.)*")', query)
    find = re.compile(json.loads(find[1])) if find else None
    if level and level[1] != "info":
        return
    names = [s for s in LOGS if not only or s == only[1]]
    for at in range(int(end), int(start), -1):
        for name in names:
            every, shapes = LOGS[name]
            if at % every != len(name) % every:
                continue
            seed = at // every * 2654435761 % 2**32
            line = tagged(shapes[seed % len(shapes)].format(a=f"{seed:08x}", b=200 + seed % 700))
            if not find or find.search(line):
                yield at * 10**9 + seed % 10**9, name, line


def loki(path, q):
    ns = lambda key: int(q[key]) / 10**9   # noqa: E731
    if path.endswith("/label/service/values"):
        return sorted(LOGS)
    if path.endswith("/query_range"):
        streams = {}
        for n, (at, name, line) in enumerate(log_lines(q["query"], ns("start"), ns("end"))):
            if n >= int(q["limit"]):
                break
            streams.setdefault(name, []).append([str(at), line])
        return {"result": [{"stream": {"service": s, "container": s, "level": "info"}, "values": v} for s, v in streams.items()]}
    minutes, counts = int(re.search(r"\[(\d+)m\]", q["query"])[1]), {}
    for _, name, _ in log_lines(q["query"], ns("time") - minutes * 60, ns("time")):
        counts[name] = counts.get(name, 0) + 1
    return {"result": [{"metric": {"service": s, "level": "info"}, "value": [ns("time"), str(n)]} for s, n in counts.items()]}


# ---------------------------------------------------------------- 학습 서버 (model/gpu_training_api.py 와 같은 응답 모양)
SECONDS, PREPARE = {"anomaly": 80, "classifier": 120}, 10
EPOCHS = {"anomaly": 8, "classifier": 20}
jobs = []


def add_job(model, start, batch=None, fold=None, profile="full", register=False):
    made = datetime.fromtimestamp(time.time() if start > time.time() else start, timezone.utc)
    jobs.append({"job_id": f"{made:%Y%m%d%H%M%S%f}_{model}_{secrets.token_hex(6)}", "model": model, "start": start, "end": start + SECONDS[model],
                 "stop": None, "batch_id": batch, "fold": fold, "profile": profile, "register_model": register})
    return jobs[-1]


def job_state(job):
    now = time.time()
    if job["stop"] is not None:
        return "cancelled"
    return "queued" if now < job["start"] else "running" if now < job["end"] else "succeeded"


def job_view(job):
    state, prepared = job_state(job), time.time() - job["start"] >= PREPARE
    begun = state != "queued" and (job["stop"] is None or job["stop"] > job["start"])
    done = job["stop"] or job["end"] if state in ("succeeded", "cancelled") else None
    return {**{k: job[k] for k in ("job_id", "model", "fold", "batch_id", "profile", "register_model")}, "status": state,
            "started_at": iso(job["start"]) if begun else None, "finished_at": iso(done),
            "duration_seconds": int((done or time.time()) - job["start"]) if begun else None,
            "exit_code": {"succeeded": 0, "cancelled": 143}.get(state), "registration_status": "not_requested",   # 모델을 만들지 않으므로 등록도 없다
            "registered_model_name": None, "registered_model_version": None, "run_id": None, "experiment_id": None,
            "data_prep": None if not begun else "succeeded" if prepared else "running",
            "data_summary": {"lines": [tagged("학습 서버를 쓰지 않는 환경이라 진행 모습만 보여 줍니다")], "counts": {}} if begun and prepared else None}


def job_log(job):
    if job_view(job)["started_at"] is None:
        return "앞선 학습이 끝나길 기다리는 중입니다.\n"
    passed = min(job["stop"] or time.time(), job["end"]) - job["start"]
    total, lines = EPOCHS[job["model"]], [tagged("실제로 학습하지 않는 진행 기록입니다"), "학습 데이터 준비 중"]
    done = int(max(0, passed - PREPARE) / (SECONDS[job["model"]] - PREPARE) * total)
    lines += [f"epoch {n}/{total} loss={0.9 / n ** 0.6:.3f}" for n in range(1, done + 1)]
    lines += ["학습이 중단되었습니다."] if job["stop"] else ["학습 완료"] if done >= total else []
    return "\n".join(lines) + "\n"


def start_training(body):
    now = time.time()
    if any(job_state(j) in ("queued", "running") for j in jobs):
        raise Refuse(409, "A job is already running")
    fold, more = body.get("fold") or 0, {"profile": body.get("profile") or "full", "register": bool(body.get("register_model"))}
    if body["model"] != "both":
        return job_view(add_job(body["model"], now, fold=fold if body["model"] == "classifier" else None, **more))
    batch = secrets.token_hex(12)
    first = add_job("anomaly", now, batch, **more)
    add_job("classifier", first["end"], batch, fold, **more)
    return job_view(first)


def stop_training(job):
    if job_state(job) != "running":
        raise Refuse(409, "Job is no longer running")
    job["stop"] = time.time()
    for other in jobs:   # 이어서 하려던 학습도 시작하지 않는다
        if other["batch_id"] and other["batch_id"] == job["batch_id"] and job_state(other) == "queued":
            other["stop"] = job["stop"]
    return job_view(job)


def training(method, path, body):
    if path == "/jobs":
        return start_training(body) if method == "POST" else [job_view(j) for j in sorted(jobs, key=lambda j: j["job_id"], reverse=True)[:30]]
    _, _, job_id, *action = path.split("/")
    job = next((j for j in jobs if j["job_id"] == job_id), None)
    if job is None:
        raise Refuse(404, "Job not found")
    if method == "POST":
        return stop_training(job)
    return {"job_id": job_id, "log": job_log(job)} if action else job_view(job)


# ---------------------------------------------------------------- 장애 주입 (serving/api/chaos_console.py 와 같은 응답 모양)
NAMESPACE = "demo"   # 화면의 확인 글자. 실제 환경 이름을 쓰지 않아 모의인 것을 알 수 있다
FAULTS = {k: v for k, v in chaos.FAULTS.items() if not v.get("only")}
DETECT, RECOVER = 25, 45
runs = []


def recovered_at(run):
    return run["at"] + {"surge": chaos.SURGE_SECONDS, "defect": run["hold"]}.get(run["fault"], RECOVER) if run["restored"] is None else run["restored"]


def chaos_status():
    now, seen = time.time(), lambda at: iso(at) if at <= time.time() else None
    waiting = sorted((r for r in runs if r["at"] > now), key=lambda r: r["at"])
    started = sorted((r for r in runs if r["at"] <= now), key=lambda r: r["at"], reverse=True)
    history = [{"id": r["id"], "label": tagged(r["label"]), "phase": "recovered" if recovered_at(r) <= now else "injected", "note": "실제 장애를 넣지 않은 기록",
                "injected_at": iso(r["at"]), "detected_at": seen(min(r["at"] + DETECT, recovered_at(r))), "recovered_at": seen(recovered_at(r)),
                "restore_at": iso(recovered_at(r)) if r["fault"] in ("surge", "defect") and recovered_at(r) > now else None,
                "watching": recovered_at(r) > now} for r in started[:20]]
    return {"enabled": True, "namespace": NAMESPACE, "bundles": chaos.BUNDLES, "hold_seconds": chaos.HOLD_SECONDS, "interval_seconds": chaos.INTERVAL_SECONDS,
            "lines": [{"code": f"line-{n}", "name": f"line-{n}"} for n in range(5)], "defect_ratios": chaos.DEFECT_RATIOS,
            "surge": {"default": chaos.SURGE_RATE, "max": chaos.SURGE_MAX, "seconds": chaos.SURGE_SECONDS, "lines": 5,
                      "per_line": chaos.LINE_PER_SECOND, "capacity": chaos.CAPACITY_PER_SECOND},
            "faults": [{"id": k, **{f: v[f] for f in ("label", "impact", "recovery")}} for k, v in FAULTS.items()],
            "waiting": [r["label"] for r in waiting], "next_at": iso(waiting[0]["at"]) if waiting else None,
            "busy": bool(waiting) or any(h["watching"] for h in history), "ready": True, "errors": [], "history": history}


def start_chaos(body):
    picked = body.get("faults") or []
    if body.get("confirm") != NAMESPACE:
        raise Refuse(409, f"확인란에 {NAMESPACE} 를 입력하세요.")
    if not picked or any(f not in FAULTS for f in picked):
        raise Refuse(409, "장애 선택이 올바르지 않습니다.")
    if chaos_status()["busy"]:
        raise Refuse(409, "앞선 장애가 아직 끝나지 않았습니다.")
    for n, fault in enumerate(sorted(set(picked), key=lambda f: FAULTS[f]["order"])):
        extra = f" ({body.get('line')})" if fault == "defect" else f" ({body.get('rate')}배)" if fault == "surge" else ""
        runs.append({"id": len(runs) + 1, "fault": fault, "label": FAULTS[fault]["label"] + extra, "at": time.time() + n * int(body["interval_seconds"]),
                     "hold": int(body["hold_seconds"]), "restored": None})


def restore_chaos():
    now = time.time()
    runs[:] = [r for r in runs if r["at"] <= now]
    for r in runs:
        if r["fault"] in ("surge", "defect") and recovered_at(r) > now:
            r["restored"] = now


# ---------------------------------------------------------------- HTTP
class Handler(BaseHTTPRequestHandler):
    def log_message(self, *args):
        pass

    def reply(self, body, code=200):
        data = json.dumps(body, ensure_ascii=False).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def chat(self, body):
        answer = compose(body["messages"]) + (f"\n{MARK}" if MARK else "")
        if not body.get("stream"):
            return self.reply({"choices": [{"message": {"role": "assistant", "content": answer}}]})
        self.send_response(200)
        self.send_header("Content-Type", "text/event-stream")
        self.end_headers()
        time.sleep(0.5)
        for i in range(0, len(answer), 3):   # 실제 모델처럼 조금씩 보낸다
            self.wfile.write(f"data: {json.dumps({'choices': [{'delta': {'content': answer[i:i + 3]}}]}, ensure_ascii=False)}\n\n".encode())
            self.wfile.flush()
            time.sleep(0.03)
        self.wfile.write(b"data: [DONE]\n\n")

    def handle_request(self):
        url = urlsplit(self.path)
        size = int(self.headers.get("Content-Length") or 0)
        try:
            body = json.loads(self.rfile.read(size)) if size else {}
            if url.path == "/health":
                return self.reply({"status": "ok"})
            if url.path == "/v1/chat/completions":
                return self.chat(body)
            if url.path.startswith("/loki/"):
                return self.reply({"status": "success", "data": loki(url.path, {k: v[0] for k, v in parse_qs(url.query).items()})})
            with LOCK:
                if url.path.split("/")[1] == "jobs":
                    return self.reply(training(self.command, url.path, body), 202 if self.command == "POST" else 200)
                if self.command == "POST" and url.path in ("/runs", "/restore"):
                    start_chaos(body) if url.path == "/runs" else restore_chaos()
                elif url.path != "/status":
                    raise Refuse(404, "Not found")
                self.reply(chaos_status(), 202 if self.command == "POST" else 200)
        except Refuse as exc:
            self.reply({"detail": exc.detail}, exc.code)
        except (KeyError, ValueError, TypeError):
            self.reply({"detail": "잘못된 요청입니다."}, 422)
        except OSError:
            pass   # 화면이 답변을 중간에 끊음

    do_GET = do_POST = handle_request


def seed():
    """처음부터 이력이 비어 보이지 않게: 어제 일별 1건, 지난주 주별 1건."""
    night = datetime.now(timezone.utc).replace(hour=17, minute=0, second=0, microsecond=0) - timedelta(days=1)   # 한국 시각 새벽 2시
    batch, week = secrets.token_hex(12), (night - timedelta(days=5)).timestamp()
    add_job("anomaly", week, batch)
    add_job("classifier", week + SECONDS["anomaly"], batch, 0)
    add_job("anomaly", (night - timedelta(days=1)).timestamp(), profile="daily")


if __name__ == "__main__":
    signal.signal(signal.SIGTERM, lambda *_: os._exit(0))   # 없으면 파드가 내려갈 때 30초를 기다린다
    seed()
    ThreadingHTTPServer(("", 8100), Handler).serve_forever()
