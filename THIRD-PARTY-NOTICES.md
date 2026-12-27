# Third-party notices

Bon downloads and uses third-party software and model files. The table below records the versions currently pinned in [`tools/tool-lock.json`](tools/tool-lock.json). The intended public release contains tracked source, configuration, documentation, and the Bon mark; downloaded artifacts remain outside Git. Upstream license files and terms control each component. This inventory records observed declarations and notices; it is not an exhaustive transitive SBOM or legal clearance. See [LEGAL-REVIEW.md](LEGAL-REVIEW.md) for evidence and unresolved questions.

## Runtime and model components

| Component | Version/source | License or terms | Attribution/source |
| --- | --- | --- | --- |
| CPython embedded distribution | 3.15.3, Windows x64 | PSF-2.0 for Python, plus historical and bundled-component terms | The archive's `LICENSE.txt`, [Python license history](https://docs.python.org/3.15/license.html), [official release](https://www.python.org/downloads/release/python-3153/) |
| OpenSSL in embedded Python | `libssl-3.dll`, `libcrypto-3.dll` | Apache-2.0, as supplied in the archive's notices | `tools/python/LICENSE.txt`; [OpenSSL licenses](https://openssl-library.org/source/license/) |
| libffi in embedded Python | `libffi-8.dll` | MIT-style notice supplied with the archive | `tools/python/LICENSE.txt` |
| Microsoft runtime code in embedded Python | Includes `vcruntime140.dll`, `vcruntime140_1.dll` and linked distributable code | Microsoft redistributable conditions; not PSF or MIT | The Windows binary conditions in `tools/python/LICENSE.txt` |
| Microsoft Visual C++ v14 runtime, app-local for Prism | 14.51.36247.0, official signed x64 redistributable; Minimum cabinet DLLs | Microsoft runtime terms; not MIT | [Vendor terms](https://aka.ms/VCRedistLicense), [redistribution guidance](https://learn.microsoft.com/en-us/cpp/windows/redistributing-visual-cpp-files?view=msvc-170); local package/terms references in `tools/msvc-runtime/` |
| WiX portable extraction tool | 3.14.1.8722, official `wix314-binaries.zip`; unmodified | Microsoft Reciprocal License (MS-RL); archive components retain their own notices | [Pinned license](https://github.com/wixtoolset/wix3/blob/wix3141rtm/LICENSE.TXT), [release](https://github.com/wixtoolset/wix3/releases/tag/wix3141rtm); original `tools/wix/LICENSE.TXT` |
| bzip2 in embedded Python | `_bz2.pyd`; supplied libbzip2 notices | bzip2's supplied license | `tools/python/LICENSE.txt` |
| SQLite in embedded Python | `sqlite3.dll` | Public-domain dedication declared by SQLite; jurisdiction-specific treatment may need review | [SQLite copyright and title information](https://www.sqlite.org/copyright.html) |
| PrismML llama.cpp fork | `prism-b12368-cefef7c`; commit `cefef7c9d1415814ef2d00ca721ee1b8a6984d55` | MIT for the source repository; release assets include other components | [Pinned source license](https://github.com/PrismML-Eng/llama.cpp/blob/cefef7c9d1415814ef2d00ca721ee1b8a6984d55/LICENSE), [release](https://github.com/PrismML-Eng/llama.cpp/releases/tag/prism-b12368-cefef7c) |
| cpp-httplib, credited by the pinned Windows runtime | As listed by `llama.exe licenses` | MIT | [yhirose/cpp-httplib](https://github.com/yhirose/cpp-httplib) |
| BoringSSL, credited by the pinned Windows runtime | As listed by `llama.exe licenses` | Apache-2.0 | [BoringSSL license](https://boringssl.googlesource.com/boringssl/+/refs/heads/main/LICENSE) |
| Go support code, credited by the pinned runtime | As listed by `llama.exe licenses` | BSD-style license | [Go license](https://go.dev/LICENSE) |
| nlohmann/json header (`jsonhpp`) | As listed by `llama.exe licenses` | MIT | [nlohmann/json](https://github.com/nlohmann/json) |
| NVIDIA CUDA runtime libraries in the Prism CUDA archive | CUDA 13.3 (`cudart64_13.dll`, `cublas64_13.dll`, `cublasLt64_13.dll`) | NVIDIA CUDA EULA; separate from MIT | [CUDA 13.3 EULA](https://docs.nvidia.com/cuda/archive/13.3.0/eula/index.html) |
| Ternary-Bonsai 2.5 27B GGUF (plain and MTP files) | Prism ML repo, pinned revision `28a7093cc25bc151cc2b284c5570f12ce343fdcf` | Apache-2.0 in the pinned `LICENSE`; attribution in `NOTICE.txt` | [License](https://huggingface.co/prism-ml/Ternary-Bonsai-2.5-27B-GGUF/resolve/28a7093cc25bc151cc2b284c5570f12ce343fdcf/LICENSE), [notice](https://huggingface.co/prism-ml/Ternary-Bonsai-2.5-27B-GGUF/resolve/28a7093cc25bc151cc2b284c5570f12ce343fdcf/NOTICE.txt), [model card](https://huggingface.co/prism-ml/Ternary-Bonsai-2.5-27B-GGUF/tree/28a7093cc25bc151cc2b284c5570f12ce343fdcf) |
| Qwen3.8-27B base model identified by the Bonsai card | Upstream base model (Bon does not download it) | Apache-2.0 as declared by the upstream model card | [Qwen model card and files](https://huggingface.co/Qwen/Qwen3.8-27B) |

Model credit: Created using Bonsai by Prism ML. The pinned notice identifies Prism ML, Inc. as the model copyright holder and credits Alibaba Cloud for Qwen3.8-27B. Bon does not download the Qwen base weights. Model pulls also retain the pinned upstream `LICENSE` and `NOTICE.txt`, SHA-256 verified under `.models/.licenses/<repository>/<revision>/`. Those files do not license Bon itself or establish ownership/non-infringement of model output.

The Python archive's original `LICENSE.txt` remains installed. Its Windows conditions and native-library notices must accompany any separately reviewed binary redistribution; `PSF-2.0` alone is not a complete label for the archive. This review does not resolve every native/transitive library in Python, CUDA, or Rust-backed wheels.

Setup downloads Microsoft's official signed redistributable and uses WiX/cabinet expansion to extract app-local DLLs without installing or modifying a system-wide runtime. The archive, extractor, and individual DLLs are SHA-256 pinned. WiX remains unmodified and ignored by Git; preserve its upstream license if redistributing it, and review MS-RL obligations if modifying its covered source. The Microsoft package and the original UI license reference are retained locally; a link alone is not redistribution clearance. App-local runtime servicing is the installer/maintainer's responsibility, not automatic system servicing.

The installer is intentionally unattended and prints applicable terms rather than asking for acceptance. Running it is the installing operator's acknowledgement; the maintainer's choice does not create consent for other people or eliminate any vendor conditions. Read [SETUP-GUIDE.md](SETUP-GUIDE.md#unattended-installation-and-terms) before execution.

## Experimental `bon3:35b`

- Model: [Tdamre/Ternary-Bonsai-3-35B-A3B-GGUF](https://huggingface.co/Tdamre/Ternary-Bonsai-3-35B-A3B-GGUF) at revision `d56c0ea0f97dd52b23b2a2f8fdb3dfb9c43b0c55`. A community upload; the repository has no LICENSE file. The GGUF metadata states `apache-2.0`. The base model is Qwen/Qwen4-35B-A3B. Confirm the terms before relying on it.
- Runtime: built locally from [PrismML-Eng/llama.cpp](https://github.com/PrismML-Eng/llama.cpp) (MIT) with the patches in `patches/llama.cpp-b12368/`, derived from ggml-org/llama.cpp (MIT). The build script copies the llama.cpp license next to the binary.
- Build tool: [CMake](https://github.com/Kitware/CMake) (BSD-3-Clause), downloaded by the build script.

## Python packages

License identifiers below describe the primary declarations of the exact pinned wheels, inspected together with their packaged license files. Keep the complete `.dist-info/licenses/` contents (including `tqdm`'s `LICENCE`) and any nested notices when redistributing a package. For example, virtualenv's `THIRD-PARTY-NOTICES.md` covers embedded seed wheels; a primary MIT declaration does not relicense those embedded components. `filelock` is used in both environments.

| Package | Pinned version | SPDX license expression | Upstream project |
| --- | ---: | --- | --- |
| anyio | 4.16.0 | MIT | [agronholm/anyio](https://github.com/agronholm/anyio) |
| certifi | 2026.11.20 | MPL-2.0 | [certifi/python-certifi](https://github.com/certifi/python-certifi) |
| click | 8.5.1 | BSD-3-Clause | [pallets/click](https://github.com/pallets/click) |
| colorama | 0.4.6 | BSD-3-Clause | [tartley/colorama](https://github.com/tartley/colorama) |
| distlib | 0.4.5 | PSF-2.0 | [pypa/distlib](https://github.com/pypa/distlib) |
| filelock | 4.5.3 | MIT | [tox-dev/py-filelock](https://github.com/tox-dev/py-filelock) |
| fsspec | 2026.9.0 | BSD-3-Clause | [fsspec/filesystem_spec](https://github.com/fsspec/filesystem_spec) |
| h11 | 0.16.0 | MIT | [python-hyper/h11](https://github.com/python-hyper/h11) |
| hf-xet | 1.8.2 | Apache-2.0 | [huggingface/xet-core](https://github.com/huggingface/xet-core) |
| httpcore2 | 2.18.1 | BSD-3-Clause | [pydantic/httpx2](https://github.com/pydantic/httpx2) |
| httpx2 | 2.18.1 | BSD-3-Clause | [pydantic/httpx2](https://github.com/pydantic/httpx2) |
| huggingface_hub | 2.7.0 | Apache-2.0 | [huggingface/huggingface_hub](https://github.com/huggingface/huggingface_hub) |
| idna | 3.22 | BSD-3-Clause | [kjd/idna](https://github.com/kjd/idna) |
| packaging | 26.4 | Apache-2.0 OR BSD-2-Clause | [pypa/packaging](https://github.com/pypa/packaging) |
| pip | 26.3.1 | MIT | [pypa/pip](https://github.com/pypa/pip) |
| platformdirs | 4.14.10 | MIT | [tox-dev/platformdirs](https://github.com/tox-dev/platformdirs) |
| PyYAML | 6.0.4 | MIT | [yaml/pyyaml](https://github.com/yaml/pyyaml) |
| python-discovery | 1.9.12 | MIT | [tox-dev/python-discovery](https://github.com/tox-dev/python-discovery) |
| tqdm | 4.70.1 | MPL-2.0 AND MIT | [tqdm/tqdm](https://github.com/tqdm/tqdm) |
| truststore | 0.10.5 | MIT | [sethmlarson/truststore](https://github.com/sethmlarson/truststore) |
| typing-extensions | 4.16.0 | PSF-2.0 | [python/typing_extensions](https://github.com/python/typing_extensions) |
| virtualenv | 21.17.5 | MIT | [pypa/virtualenv](https://github.com/pypa/virtualenv) |

The Windows x64 / CPython 3.15 bootstrap and application wheels are pinned by filename and SHA-256 in `tools/tool-lock.json`. Setup checks the requested wheel against the versioned PyPI metadata, verifies its downloaded bytes, and installs the local wheel with package-index access disabled. The two model files are pinned by Hugging Face revision, expected size, and LFS SHA-256; Bon verifies the digest on first use and reuses a local integrity marker while the file's size and modification time remain unchanged. Review transitive/native package notices and upstream releases before relying on this inventory as a full SBOM.

The pinned Windows Prism release's `llama.exe licenses` command lists llama.cpp, cpp-httplib, BoringSSL, Go support code, and jsonhpp. Setup saves its complete output as `tools/prism-cuda/THIRD-PARTY-LICENSES.txt`. Re-inspect it and the source notices on runtime updates. The separate CUDA archive has NVIDIA terms not reported by that command.

## Web search service

Bon's optional search feature sends a query to DuckDuckGo's public search endpoint. DuckDuckGo is an external service, not a component licensed by Bon. Use is subject to [DuckDuckGo's terms](https://duckduckgo.com/terms) and [privacy policy](https://duckduckgo.com/privacy).

## GitHub Actions used for repository checks

| Action | Pinned release | License/source |
| --- | --- | --- |
| actions/checkout | v7.0.1, commit `3d3c42e5aac5ba805825da76410c181273ba90b1` | [MIT](https://github.com/actions/checkout) |
| actions/setup-python | v7.1.0, commit `6d4fd22b20465ccc0f7354476588e8df7c9ca0e0` | [MIT](https://github.com/actions/setup-python) |
| github/codeql-action | v4.39.6, commit `819595899d1cfe1cc8699600736abce75d59edb3` | [MIT for action source](https://github.com/github/codeql-action) |
| GitHub CodeQL CLI/engine | Downloaded by the analysis action; not installed by Bon setup | [Separate GitHub CodeQL terms](https://github.com/github/codeql-cli-binaries/blob/main/LICENSE.md) |

These actions run in GitHub CI. Their source licenses do not cover all tools they download. The CodeQL job defaults to public repositories only; private or other uses require reviewing the applicable entitlement/terms. None of these CI tools is included in Bon's end-user installer.

## Distribution obligations

For source-only Bon releases, retain the unmodified MIT license and the Bon copyright notice. Bundling downloaded artifacts is a separate distribution decision: preserve their full licenses, copyright notices, and applicable NOTICE files; follow source-availability duties for MPL-covered files and the relevant vendor conditions. Apache-2.0 also has requirements for modified files and applicable attribution ([Apache license](https://www.apache.org/licenses/LICENSE-2.0)). Links or a generic disclaimer cannot replace required copies. No bundled-model or bundled-runtime release is cleared by this document.

## No blanket relicensing

The root [MIT license](LICENSE) and [`REUSE.toml`](REUSE.toml) apply to original Bon-authored source and assets only. They do not grant rights to third-party model weights, CUDA libraries, runtime binaries, Python packages, project names, or marks. In particular, do not re-upload the downloaded model or Prism/NVIDIA binaries as if they were MIT-licensed Bon artifacts. The REUSE format describes file-level copyright/license metadata; it is not a dependency-license compatibility audit ([REUSE FAQ](https://reuse.software/faq/)). Check each upstream license and applicable terms before redistribution.
