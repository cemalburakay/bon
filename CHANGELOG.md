# Changelog

Notable changes to Bon are recorded here. This project has not made a tagged public release yet.

## Unreleased

### Experimental

- `bon3:35b` (community Ternary-Bonsai 3 35B-A3B) on Apple Silicon, with its own llama-server built by `scripts/build-qwen4-macos.sh`. Turkish answers are noticeably worse than with Bonsai 2.5.

### Platforms

- One configuration on Windows (NVIDIA, CUDA 13.3) and macOS (Apple Silicon and Intel): the same default model, the same q4_0 KV cache, the same 40,960-token context and the same server settings. Only the speculative-draft length follows the vendor's Metal measurement on macOS.
- Self-contained setup on both platforms: `setup-repo-win.cmd` and `setup-repo-mac.sh` download SHA-256 verified Python 3.15.3, hash-pinned packages, the pinned Prism llama.cpp b12368 runtime and the model into the repository folder. Nothing is installed system-wide and no system Python is used.
- `scripts/verify-macos-pins.py` statically proves the macOS pins (hashes, Mach-O architectures, wheel tags) without a Mac.

### Models and performance

- Default model `bon2.5:27b-5gb-mtp` (Ternary-Bonsai 2.5 27B PTQ1_0 with an MTP draft head, speculative decoding). Optional: `bon2.5:27b-5gb`, `bon2.5:27b-7gb`.
- q4_0 KV cache everywhere, 40,960-token context (32,768 input + 8,192 output), one slot, ubatch 256, flash attention and full GPU offload, and a warm-up request after every server start (a cold first large prompt crashed llama-server above 32,768 tokens). On an RTX 4060 Laptop GPU (8 GiB) this gives about 50 tok/s decode and 3.5 s time-to-first-token for a 2.4k-token prompt, against 24 tok/s and 56.7 s before tuning. See [BENCHMARKS.md](BENCHMARKS.md).

- Start-up is about 4 s instead of 11 s and the first answer starts in about 0.23 s instead of 1 s: instant health check when nothing listens, 0.1 s start polling, and a warm-up that primes the prompt cache with the system prompt.
- Bon no longer stops when the GPU runs out of memory: if the server dies it is restarted one step lower (no speculative decoding, KV cache in RAM, half offload, CPU only) and the request is repeated.
- Prompt caching is always on and requests keep a stable prefix: the final answer of a web search turn now reuses the cached system prompt (507 cached tokens instead of 0).
- New `/context` commands: `/context` and `/context status` report context use; `/context input <n> output <n>` sets the input and output limits separately at run time.
- New `/compact` commands: `/compact` summarizes the conversation to at most 10% of its size; auto-compaction (on by default at 1% of the input limit left) with `/compact auto [on|off|<percent>]`; `/compact status`; `/help`.
- Both setup scripts are idempotent and update the clone first: a rerun changes nothing when everything matches the lock file, repairs what does not, and removes what is no longer pinned.
- `/context length <tokens|min|avg|max>` replaces `/context fast`, `/context max` and `/context <tokens>`, which are removed together with `BON_CONTEXT_MODE`; the lock file key is now `default_context`.
- History is on by default; `/hist turn <n>` keeps only the newest turns and drops older ones.
- New `/test` and `/test full` commands measure time to first token, input and output speed, prompt-cache hits and start-up from inside Bon.

### Application

- Local CLI chat with model-selected web search, per-model runtime profiles in `tools/tool-lock.json`, and optional on-demand model downloads.
- Portable Windows runtime: embedded Python, isolated `.venv`, portable Visual C++ DLLs extracted with WiX, and a dependency-free zip extractor.
- Pinned `.instructions/` prompt files, MIT licensing with REUSE metadata, third-party notices, and a GitHub CI workflow.
