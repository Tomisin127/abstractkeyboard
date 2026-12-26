#!/usr/bin/env python3
"""
Abstract Keyboard - local language-model scoring server (llama.cpp / GGUF).

The keyboard sends the text typed so far plus a handful of candidate words; this server answers with
log P(candidate | text) from any GGUF model loaded through llama.cpp, and the keyboard uses that to
re-rank its suggestions. Nothing leaves your machine: the server only listens on 127.0.0.1, requires a
per-session token, and never logs text.

    python llm_server.py --model models\\qwen2.5-0.5b-instruct-q4_k_m.gguf --port 8765 --token SECRET

Endpoints (JSON, header  X-Token: <token>):
    GET  /health   -> {"ok": true, "model": "...", "vocab": 151936}
    POST /score    {"context": "...", "candidates": ["yellow", "yelled"], "seq": 7}
                   -> {"scores": [-6.1, -9.8], "seq": 7, "ms": 23}      (natural-log probabilities)
    POST /shutdown -> {"ok": true}
"""
from __future__ import annotations

import argparse
import hmac
import json
import math
import os
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

import numpy as np

NEG = -60.0   # score for candidates that cannot be tokenised


def log_softmax(row: np.ndarray) -> np.ndarray:
    row = row.astype(np.float64)
    m = row.max()
    return row - (m + math.log(np.exp(row - m).sum()))


class Scorer:
    """Scores candidate continuations with incremental KV-cache reuse."""

    def __init__(self, model_path: str, n_ctx: int = 512, n_threads: int = 0, max_ctx_tokens: int = 64,
                 max_ctx_chars: int = 400, n_gpu_layers: int = 0):
        from llama_cpp import Llama

        self.llm = Llama(
            model_path=model_path,
            n_ctx=n_ctx,
            n_threads=n_threads or None,
            n_gpu_layers=n_gpu_layers,
            logits_all=True,          # we read the logits at several positions
            verbose=False,
        )
        meta = getattr(self.llm, "metadata", {}) or {}
        self.spm = str(meta.get("tokenizer.ggml.model", "")).lower() in ("llama", "spm")
        self.max_ctx_tokens = max_ctx_tokens
        self.max_ctx_chars = max_ctx_chars
        self.cached: list[int] = []
        self.vocab = self.llm.n_vocab()
        self.name = os.path.basename(model_path)

    # -- tokenisation ------------------------------------------------------------------------------
    def _tok(self, text: str) -> list[int]:
        if not text:
            return []
        return list(self.llm.tokenize(text.encode("utf-8"), add_bos=False, special=False))

    def _context_ids(self, text: str) -> list[int]:
        ids: list[int] = []
        bos = self.llm.token_bos()
        if bos is not None and bos >= 0:
            ids.append(bos)
        ids += self._tok(text)
        if not ids:
            ids = self._tok("\n") or [0]
        if len(ids) > self.max_ctx_tokens:
            head = ids[:1] if (bos is not None and bos >= 0 and ids[0] == bos) else []
            ids = head + ids[-(self.max_ctx_tokens - len(head)):]
        return ids

    # -- scoring -------------------------------------------------------------------------------------
    def score(self, context: str, candidates: list[str]) -> list[float]:
        llm = self.llm
        context = context[-self.max_ctx_chars:]
        stripped = context.rstrip(" \t")
        line_start = stripped == "" or stripped.endswith("\n")
        separated = context.endswith((" ", "\t")) and not line_start
        ctx_ids = self._context_ids(stripped)
        n = len(ctx_ids)

        # reuse the part of the KV cache that still matches
        common = 0
        lim = min(len(self.cached), n)
        while common < lim and self.cached[common] == ctx_ids[common]:
            common += 1
        common = min(common, n - 1)          # always evaluate the last token to get its logits
        llm.n_tokens = common
        llm.eval(ctx_ids[common:])
        self.cached = ctx_ids[:]
        lp0 = log_softmax(np.array(llm.scores[n - 1]))

        out: list[float] = []
        for cand in candidates:
            word = cand.strip()
            if not word:
                out.append(NEG)
                continue
            # BPE vocabularies attach the space to the following word; SentencePiece adds its own.
            text = (" " + word) if (separated and not self.spm) else word
            toks = self._tok(text)
            if not toks:
                out.append(NEG)
                continue
            toks = toks[:10]
            lp = float(lp0[toks[0]])
            if len(toks) > 1:
                llm.n_tokens = n                   # roll the KV cache back to the end of the context
                llm.eval(toks[:-1])
                rows = llm.scores[n:n + len(toks) - 1]
                for i, row in enumerate(rows):
                    lp += float(log_softmax(np.array(row))[toks[i + 1]])
                llm.n_tokens = n
                self.cached = ctx_ids[:]
            out.append(lp)
        return out

    def brute_force(self, context: str, candidates: list[str]) -> list[float]:
        """Reference implementation (slow, no cache tricks) used by the self-test."""
        llm = self.llm
        context = context[-self.max_ctx_chars:]
        stripped = context.rstrip(" \t")
        line_start = stripped == "" or stripped.endswith("\n")
        separated = context.endswith((" ", "\t")) and not line_start
        ctx_ids = self._context_ids(stripped)
        res = []
        for cand in candidates:
            word = cand.strip()
            text = (" " + word) if (separated and not self.spm) else word
            toks = self._tok(text)[:10]
            llm.reset()
            llm.eval(ctx_ids + toks)
            lp = 0.0
            for i, t in enumerate(toks):
                lp += float(log_softmax(np.array(llm.scores[len(ctx_ids) - 1 + i]))[t])
            res.append(lp)
        self.cached = []
        return res


class Server:
    def __init__(self, scorer: Scorer, token: str):
        self.scorer = scorer
        self.token = token
        self.lock = threading.Lock()
        self.latest_seq = 0
        self.httpd: ThreadingHTTPServer | None = None

    def handler(self):
        outer = self

        class H(BaseHTTPRequestHandler):
            protocol_version = "HTTP/1.1"

            def log_message(self, *a):          # never log requests (they contain typed text)
                pass

            def _send(self, code: int, obj: dict):
                body = json.dumps(obj).encode("ascii")
                self.send_response(code)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)

            def _auth(self) -> bool:
                tok = self.headers.get("X-Token", "")
                if outer.token and not hmac.compare_digest(tok, outer.token):
                    self._send(403, {"error": "forbidden"})
                    return False
                return True

            def do_GET(self):
                if not self._auth():
                    return
                if self.path == "/health":
                    self._send(200, {"ok": True, "model": outer.scorer.name, "vocab": outer.scorer.vocab})
                else:
                    self._send(404, {"error": "not found"})

            def do_POST(self):
                if not self._auth():
                    return
                length = int(self.headers.get("Content-Length", "0") or 0)
                raw = self.rfile.read(length) if length else b"{}"
                if self.path == "/shutdown":
                    self._send(200, {"ok": True})
                    threading.Thread(target=outer.httpd.shutdown, daemon=True).start()
                    return
                if self.path != "/score":
                    self._send(404, {"error": "not found"})
                    return
                try:
                    req = json.loads(raw.decode("utf-8"))
                    context = str(req.get("context", ""))
                    cands = [str(c) for c in req.get("candidates", [])][:24]
                    seq = int(req.get("seq", 0))
                except Exception:
                    self._send(400, {"error": "bad request"})
                    return
                if seq > outer.latest_seq:
                    outer.latest_seq = seq
                with outer.lock:
                    if seq < outer.latest_seq:             # a newer keypress already superseded this one
                        self._send(200, {"stale": True, "seq": seq})
                        return
                    t0 = time.perf_counter()
                    try:
                        scores = outer.scorer.score(context, cands)
                    except Exception as exc:               # keep serving; the keyboard falls back
                        outer.scorer.cached = []
                        self._send(500, {"error": type(exc).__name__})
                        return
                    ms = int((time.perf_counter() - t0) * 1000)
                self._send(200, {"scores": [round(s, 4) for s in scores], "seq": seq, "ms": ms})

        return H


def parent_alive(pid: int) -> bool:
    if pid <= 0:
        return True
    if os.name == "nt":
        import ctypes

        k32 = ctypes.windll.kernel32
        h = k32.OpenProcess(0x00100000, False, pid)      # SYNCHRONIZE
        if not h:
            return False
        try:
            return k32.WaitForSingleObject(h, 0) != 0     # 0 == WAIT_OBJECT_0 == exited
        finally:
            k32.CloseHandle(h)
    try:
        os.kill(pid, 0)
        return True
    except OSError:
        return False


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--model", required=True, help="path to a .gguf file")
    ap.add_argument("--port", type=int, default=8765)
    ap.add_argument("--host", default="127.0.0.1")
    ap.add_argument("--token", default="")
    ap.add_argument("--threads", type=int, default=0, help="0 = automatic")
    ap.add_argument("--gpu-layers", type=int, default=0)
    ap.add_argument("--ctx", type=int, default=512)
    ap.add_argument("--parent-pid", type=int, default=0, help="exit when this process exits")
    ap.add_argument("--log", default="", help="write status/errors (never typed text) to this file")
    args = ap.parse_args()

    def log(msg: str) -> None:
        if args.log:
            try:
                with open(args.log, "a", encoding="utf-8") as f:
                    f.write(time.strftime("%Y-%m-%d %H:%M:%S ") + msg + "\n")
            except OSError:
                pass

    try:
        scorer = Scorer(args.model, n_ctx=args.ctx, n_threads=args.threads, n_gpu_layers=args.gpu_layers)
    except Exception as exc:
        log(f"model load failed: {type(exc).__name__}: {exc}")
        print(f"model load failed: {exc}", file=sys.stderr)
        return 2
    srv = Server(scorer, args.token)
    srv.httpd = ThreadingHTTPServer((args.host, args.port), srv.handler())
    srv.httpd.daemon_threads = True
    log(f"ready: {scorer.name} on {args.host}:{args.port}")
    print(f"ready: {scorer.name}", flush=True)

    if args.parent_pid:
        def watch() -> None:
            while True:
                time.sleep(2)
                if not parent_alive(args.parent_pid):
                    log("parent exited; shutting down")
                    srv.httpd.shutdown()
                    return

        threading.Thread(target=watch, daemon=True).start()

    try:
        srv.httpd.serve_forever()
    finally:
        srv.httpd.server_close()
    return 0


if __name__ == "__main__":
    sys.exit(main())
