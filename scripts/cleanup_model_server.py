#!/usr/bin/env python3
"""Serve open cleanup models to CleanupModelBenchTests, on localhost only.

The bench drives Reed's real cleanup path (chunking, prompt routing, the
deletion-only gate, the rules fallback) and swaps only the model call: it
POSTs each chunk here instead of calling Apple's on-device model.

    uv run --python 3.12 --with mlx-lm scripts/cleanup_model_server.py
    REED_CLEANUP_MODEL_BENCH=1 REED_CLEANUP_ARMS=afm,lvw,qwen35-2b \
      swift test --filter CleanupModelBenchTests

POST /clean {"arm", "instructions", "user", "text"} -> {"text", "ms"}

Chat arms get Reed's own prompt (instructions + wrapped user turn, sent by
the bench, so there is one source for it) with thinking off and greedy
decoding, as AICleanup uses. The instruction prefix is prefilled once and
its KV cache copied per call: AICleanup does the same with a pooled,
prewarmed session, so the timings compare like with like.

The lvw arm ignores Reed's prompt: LvW-Dictate is a fine-tune that only
works with the prompt it was trained on (dictate.py in its repo).
"""
import copy
import json
import sys
import time
from http.server import BaseHTTPRequestHandler, HTTPServer

import mlx.core as mx
from mlx_lm import generate, load
from mlx_lm.models.cache import make_prompt_cache
from mlx_lm.sample_utils import make_sampler

ARMS = {
    "lvw": "Lucasgitguy-co/LvW-Dictate-1.5B-MLX-8bit",
    "qwen35-2b": "mlx-community/Qwen3.5-2B-4bit",
    "qwen35-4b": "mlx-community/Qwen3.5-4B-4bit",
    "gemma4-e2b": "mlx-community/gemma-4-e2b-it-4bit",
}

# LvW-Dictate's own template and system prompt, from dictate.py at
# Lucasgitguy-co/LvW-Dictate-1.5B (raw prompt, no chat template).
LVW_SYSTEM = ("Clean up this dictated transcript: remove filler words, repeats, false starts and self-corrections, and fix "
              "punctuation and capitalisation. Keep the speaker's words and meaning. Never add, answer, translate or "
              "summarise anything. Output only the cleaned transcript.")
LVW_BOS, LVW_START, LVW_END = "<|begin_of_text|>", "<|ifm|im_start|>", "<|ifm|im_end|>"
LVW_NO_THINK = "<ifm|think>\n</ifm|think>\n"

GREEDY = make_sampler(temp=0.0)
loaded = {}
prefixes = {}


def model(arm):
    if arm not in loaded:
        loaded[arm] = load(ARMS[arm])
    return loaded[arm]


def strip_markers(text):
    for marker in ("<think>", "</think>", LVW_END, "<turn|>", "<|im_end|>", "<end_of_turn>"):
        text = text.replace(marker, "")
    return text.strip()


def chat_prompt(arm, instructions, user):
    _, tok = model(arm)
    messages = [{"role": "system", "content": instructions}, {"role": "user", "content": user}]
    full = tok.apply_chat_template(messages, add_generation_prompt=True, tokenize=False, enable_thinking=False)
    # The prefix is everything before the user's text: identical for every
    # call with these instructions, so its KV cache can be reused.
    cut = full.index(user)
    return full[:cut], full


def run(arm, instructions, user, text):
    mdl, tok = model(arm)
    if arm == "lvw":
        prefix = f"{LVW_BOS}{LVW_START}system\n{LVW_SYSTEM}{LVW_END}{LVW_START}user\n"
        full = f"{prefix}{text}{LVW_END}{LVW_START}assistant\n{LVW_NO_THINK}"
        budget = min(768, 3 * len(text.split()) + 24)
    else:
        prefix, full = chat_prompt(arm, instructions, user)
        budget = 2 * len(tok.encode(text, add_special_tokens=False)) + 64
    full_ids = tok.encode(full, add_special_tokens=False)
    key = (arm, prefix)
    if key not in prefixes:
        ids = tok.encode(prefix, add_special_tokens=False)
        cache = make_prompt_cache(mdl)
        # A bare forward pass: generate() would also feed its sampled token
        # into the cache. The last prefix token is left out so every call
        # has at least one token to start generation from.
        mdl(mx.array([ids[:-1]]), cache=cache)
        mx.eval([c.state for c in cache])
        prefixes[key] = (ids, cache)
    ids, cache = prefixes[key]
    # Reuse only when the cached prefix is an exact token prefix of this
    # prompt (BPE can merge across the cut); otherwise prefill from scratch.
    start = time.perf_counter()
    if full_ids[: len(ids)] == ids and cache is not None:
        try:
            work = copy.deepcopy(cache)
            out = generate(mdl, tok, full_ids[len(ids) - 1:], max_tokens=budget, sampler=GREEDY,
                           prompt_cache=work, verbose=False)
        except Exception as exc:  # a cache type that will not copy: no reuse
            print(f"prefix cache off for {arm}: {exc}", file=sys.stderr)
            prefixes[key] = (ids, None)
            out = generate(mdl, tok, full_ids, max_tokens=budget, sampler=GREEDY, verbose=False)
    else:
        out = generate(mdl, tok, full_ids, max_tokens=budget, sampler=GREEDY, verbose=False)
    ms = (time.perf_counter() - start) * 1000
    return strip_markers(out.split(LVW_END)[0]), ms


class Handler(BaseHTTPRequestHandler):
    def do_POST(self):
        if self.path != "/clean":
            self.send_error(404)
            return
        body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        arm = body.get("arm")
        if arm not in ARMS:
            self.send_error(400, f"unknown arm {arm!r}; known: {sorted(ARMS)}")
            return
        text, ms = run(arm, body["instructions"], body["user"], body["text"])
        data = json.dumps({"text": text, "ms": round(ms, 1)}).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def log_message(self, *args):
        pass


if __name__ == "__main__":
    port = int(sys.argv[1]) if len(sys.argv) > 1 else 8798
    print(f"cleanup model server on 127.0.0.1:{port}, arms {sorted(ARMS)}", flush=True)
    HTTPServer(("127.0.0.1", port), Handler).serve_forever()
