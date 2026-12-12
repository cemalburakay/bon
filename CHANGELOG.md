# Changelog

Notable changes to Bon are recorded here. This project has not made a tagged public release yet.

## Unreleased

### Added

- Hardware-tuned default for 8 GiB NVIDIA GPUs: `bon2.5:27b-5gb-mtp` (MTP speculative decoding), q4_0 KV cache (7,183 MiB VRAM, perplexity +0.2% vs f16), 16k single-slot profile. On an RTX 4060 Laptop GPU this raised decode from 24 to about 51 tok/s and cut time-to-first-token for a 2.4k-token prompt from 56.7 s to 3.5 s; f16 KV overflowed VRAM. See `BENCHMARKS.md`. macOS keeps `bon2.5:27b-5gb`.
- Windows runtime moved to CUDA 13.3 (driver 580+), Prism llama.cpp b12368, Python 3.15.3 and the latest pinned packages (huggingface_hub 2.7.0, pip 26.3.1, virtualenv 21.17.4 and others) on Windows and macOS; `scripts/verify-macos-pins.py` statically proves the Apple M-series (arm64) pins.
- Self-contained macOS support (Apple Silicon and Intel): `setup-repo-mac.sh` and the `bon` launcher install portable Python 3.12.10, hash-pinned wheels and the pinned Prism llama.cpp build into the repository, all pinned in `tools/tool-lock.json`. The Windows setup script is now `setup-repo-win.cmd`.
- Ternary-Bonsai 2.5 model tags (`bon2.5:27b-5gb`, `bon2.5:27b-7gb`); the default is now `bon2.5:27b-5gb` (smallest, fastest Bonsai 2.5 pack; Bonsai 2 tags remain available).
- Verified portable Visual C++ runtime DLLs and WiX extraction, removing an implicit dependency on a system-wide C++ runtime.
- Portable Windows setup using pinned Python 3.12.10 embedded, an isolated `.venv`, and pinned inference/runtime downloads.
- Local CLI chat with `bon2:27b-5gb` as the default model and optional on-demand `bon2:27b-7gb` downloads.
- `bon run <model>` to start the REPL directly with a chosen model, downloading it if needed.
- SHA-256 verification for pinned Windows Python wheels and both model files.
- Model-selected `web_search` tool calls, explicit `/search` and `/web` commands, and source links.
- One-shot-by-default session behavior, opt-in history, configurable context and slot count, and deterministic sampling settings.
- GitHub community, security, contribution, citation, privacy, setup, user, and third-party licensing documentation.
- A REUSE/SPDX file-level licensing manifest for Bon-authored materials, separate from external component terms.

### Changed

- Prepared public source publication at `https://github.com/cemalburakay/bon`, retaining Git history and using `dev` as the default development branch; added clone/citation links.
- Made setup fully unattended with a printed upstream terms notice; moved default Hugging Face/Xet and virtualenv caches into `tools/.downloads/` and disabled pip bytecode compilation.
- Audited reachable Git history and pinned license records; corrected embedded Python and CodeQL license scope, preserved model/runtime notices, and replaced automatic MIT glob coverage with an explicit file list.
- Standardized the product name, launch command, Python entrypoint, model tags, and instruction filenames as `Bon`/`bon`.
- Replaced the former shorthand model tags with `bon2:27b-5gb` and `bon2:27b-7gb` across the CLI and documentation.
- Moved all model downloads under the Git-ignored `.models/` directory.

### Known limitations

- Windows x64 is the supported setup path; other operating systems are not tested by the installer.
- macOS support is experimental and has not been tested on Windows. DuckDuckGo may block automated web search with a bot-verification page; Bon now reports this instead of returning empty results.
- The default context is deliberately smaller than the model-native maximum to reduce startup and VRAM pressure.
- Web search depends on DuckDuckGo's public web endpoint and may stop working if that service changes.
- Quality, speed, GPU fit, and answer determinism vary by hardware and runtime.
