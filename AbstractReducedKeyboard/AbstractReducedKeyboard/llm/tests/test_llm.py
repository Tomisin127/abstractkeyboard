"""Self-test for llm_server.py.  Uses a generated toy GGUF unless --model is given.

    python llm/tests/test_llm.py [--model path\\to\\real.gguf]
"""
import argparse, json, os, sys, tempfile, threading, time, urllib.request, urllib.error

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.dirname(HERE))
sys.path.insert(0, HERE)
import llm_server  # noqa: E402


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--model", default="")
    args = ap.parse_args()
    model = args.model
    if not model:
        import make_toy_gguf
        model = make_toy_gguf.make(os.path.join(tempfile.gettempdir(), "ak_toy.gguf"))

    sc = llm_server.Scorer(model, n_ctx=256, max_ctx_tokens=48)
    fails = 0

    def check(name, ok, extra=""):
        nonlocal fails
        print(("PASS " if ok else "FAIL ") + name + (" " + extra if extra else ""))
        if not ok:
            fails += 1

    cands = ["the", "yellow", "yelled", "hello", "it", "zzz", "world"]
    ctxs = ["hello ", "hello world ", "hello world and ", "hello world and the yellow ", "", "\n", "i said that "]
    # sequential on purpose: later contexts extend earlier ones, which exercises the KV-cache reuse
    worst = 0.0
    for c in ctxs + ctxs[:3]:
        fast = sc.score(c, cands)
        slow = sc.brute_force(c, cands)
        d = max(abs(a - b) for a, b in zip(fast, slow))
        worst = max(worst, d)
    check("incremental scores == brute force", worst < 1e-3, f"(max diff {worst:.2e})")
    s = sc.score("hello ", cands)
    check("scores are finite log-probabilities", all(-80 < x < 0 for x in s), str([round(x, 2) for x in s]))
    check("multi-token word is scored", s[2] < 0)

    # --- HTTP layer ---
    srv = llm_server.Server(sc, "secret")
    from http.server import ThreadingHTTPServer
    srv.httpd = ThreadingHTTPServer(("127.0.0.1", 0), srv.handler())
    port = srv.httpd.server_address[1]
    threading.Thread(target=srv.httpd.serve_forever, daemon=True).start()

    def call(path, body=None, token="secret"):
        req = urllib.request.Request(f"http://127.0.0.1:{port}{path}", data=None if body is None else json.dumps(body).encode(),
                                     headers={"X-Token": token, "Content-Type": "application/json"})
        try:
            with urllib.request.urlopen(req, timeout=10) as r:
                return r.status, json.loads(r.read())
        except urllib.error.HTTPError as e:
            return e.code, json.loads(e.read() or b"{}")

    st, js = call("/health")
    check("health", st == 200 and js.get("ok") is True)
    st, js = call("/health", token="wrong")
    check("wrong token rejected", st == 403)
    st, js = call("/score", {"context": "hello ", "candidates": cands, "seq": 5})
    check("score endpoint", st == 200 and len(js["scores"]) == len(cands) and js["seq"] == 5, f"({js.get('ms')} ms)")
    check("matches direct call", max(abs(a - b) for a, b in zip(js["scores"], sc.score("hello ", cands))) < 1e-3)
    st, js = call("/score", {"context": "x", "candidates": ["a"], "seq": 3})
    check("stale request skipped", st == 200 and js.get("stale") is True)
    st, js = call("/score", {"context": "caf\u00e9 \u00fcber ", "candidates": ["na\u00efve", "\u2603"], "seq": 9})
    check("non-ASCII input survives", st == 200 and len(js["scores"]) == 2)
    st, js = call("/score", "garbage")
    check("bad request handled", st in (400, 500))
    st, js = call("/shutdown", {})
    check("shutdown", st == 200)
    time.sleep(0.3)
    print("RESULT:", "all passed" if not fails else f"{fails} failed")
    return 1 if fails else 0


if __name__ == "__main__":
    sys.exit(main())
