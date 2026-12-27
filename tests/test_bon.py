import fnmatch
import hashlib
import os
import runpy
import subprocess
import sys
import tempfile
import tomllib
import types
import unittest
from pathlib import Path
from unittest.mock import Mock, patch


ROOT = Path(__file__).resolve().parents[1]
SOURCE = ROOT / "scripts" / "bon.py"


class BonTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.app = runpy.run_path(str(SOURCE))

    def test_brand_default_and_model_tags(self):
        self.assertEqual(self.app["DEFAULT_MODEL_TAG"], "bon2.5:27b-5gb-mtp")
        self.assertEqual(set(self.app["MODEL_SPECS"]), {"bon2.5:27b-5gb-mtp", "bon2.5:27b-5gb", "bon2.5:27b-7gb", "bon3:35b"})
        self.assertTrue((ROOT / ".instructions" / "bon-general-assistant.md").is_file())
        self.assertIn("Bon uygulamasında", self.app["load_instructions"]())

    def test_default_context_budget(self):
        tag = self.app["DEFAULT_MODEL_TAG"]
        self.assertEqual(self.app["context_for"](tag), 40_960)
        self.assertEqual(self.app["slot_context_for"](tag), 40_960)
        self.assertEqual(self.app["max_input_for"](tag), 32_768)  # 40,960 context - 8,192 output
        self.assertEqual(self.app["slot_context_for"]("bon2.5:27b-5gb", slots=2), 20_480)

    def test_huggingface_caches_default_to_repo_and_allow_overrides(self):
        cache_keys = ("HF_HOME", "HF_HUB_CACHE", "HF_XET_CACHE")
        with patch.dict(os.environ, {}, clear=False):
            for key in cache_keys:
                os.environ.pop(key, None)
            app = runpy.run_path(str(SOURCE))
            expected = ROOT / "tools" / ".downloads" / "huggingface"
            self.assertEqual(app["HF_CACHE_ROOT"], expected)
            self.assertEqual(Path(os.environ["HF_HUB_CACHE"]), expected / "hub")
            self.assertEqual(Path(os.environ["HF_XET_CACHE"]), expected / "xet")
        with tempfile.TemporaryDirectory() as directory:
            with patch.dict(os.environ, {"HF_HOME": directory}, clear=False):
                os.environ.pop("HF_HUB_CACHE", None)
                os.environ.pop("HF_XET_CACHE", None)
                app = runpy.run_path(str(SOURCE))
                self.assertEqual(app["HF_CACHE_ROOT"], Path(directory))
                self.assertEqual(Path(os.environ["HF_HUB_CACHE"]), Path(directory) / "hub")

    def test_native_bootstrap_artifacts_and_dlls_are_hash_pinned(self):
        lock = self.app["TOOL_LOCK"]
        for component in ("wix", "msvc_runtime"):
            self.assertTrue(lock[component]["url"].startswith("https://"))
            self.assertRegex(lock[component]["sha256"], r"^[0-9A-Fa-f]{64}$")
        dlls = {file["file"]: file for file in lock["msvc_runtime"]["files"]}
        self.assertTrue({"msvcp140.dll", "vcruntime140.dll", "vcruntime140_1.dll"} <= dlls.keys())
        for file in dlls.values():
            self.assertRegex(file["sha256"], r"^[0-9A-Fa-f]{64}$")

    def test_cli_help_uses_bon_brand(self):
        result = subprocess.run(
            [sys.executable, str(SOURCE), "--help"],
            check=True,
            capture_output=True,
            text=True,
            env={**os.environ, "PYTHONDONTWRITEBYTECODE": "1"},
        )
        self.assertIn("Usage: bon [run <bon2.5:27b-5gb-mtp|bon2.5:27b-5gb|bon2.5:27b-7gb|bon3:35b> | pull <bon2.5:27b-5gb-mtp|bon2.5:27b-5gb|bon2.5:27b-7gb|bon3:35b>]", result.stdout)

    def test_run_command_selects_requested_model(self):
        parse = self.app["parse_cli_args"]
        self.assertEqual(parse([]), ("run", "bon2.5:27b-5gb-mtp"))
        self.assertEqual(parse(["run", "BON2.5:27B-7GB"]), ("run", "bon2.5:27b-7gb"))
        self.assertEqual(parse(["pull", "bon2.5:27b-7gb"]), ("pull", "bon2.5:27b-7gb"))
        with self.assertRaises(SystemExit):
            parse(["run"])
        with self.assertRaises(SystemExit):
            parse(["run", "unknown"])

    def test_explicit_search_command(self):
        search = self.app["explicit_search_query"]
        self.assertEqual(search("/search current Python release"), "current Python release")
        self.assertEqual(search("/web weather in Istanbul"), "weather in Istanbul")
        self.assertIsNone(search("ordinary local question"))

    def test_web_search_tool_payload_and_untrusted_notice(self):
        payload = self.app["build_chat_payload"]([{"role": "user", "content": "hello"}], include_tools=True)
        self.assertEqual(payload["tools"][0]["function"]["name"], "web_search")
        self.assertEqual(payload["temperature"], 0.0)
        self.assertEqual(payload["top_k"], 1)
        notice = self.app["tool_result_content"]("query", [], None)
        self.assertIn("untrusted external data", notice)

    def test_tool_call_parser(self):
        parse = self.app["parse_web_search_call"]
        call = {"function": {"name": "web_search", "arguments": '{"query":"latest Python release"}'}}
        query, arguments, error = parse(call)
        self.assertEqual(query, "latest Python release")
        self.assertEqual(arguments["query"], query)
        self.assertIsNone(error)
        self.assertIsNotNone(parse({"function": {"name": "web_search", "arguments": "{}"}})[2])

    def test_server_binds_only_to_loopback(self):
        command = [str(part) for part in self.app["server_command"]("model.gguf", "bon2.5:27b-5gb", slots=1)]
        self.assertIn("127.0.0.1", command)
        self.assertIn("-ngl", command)

    def test_shared_server_model_must_match_requested_tag(self):
        ensure = self.app["ensure_shared_server_model"]
        ensure("bon2.5:27b-7gb", "bon2.5:27b-7gb")
        with self.assertRaises(RuntimeError):
            ensure("bon2.5:27b-5gb", "bon2.5:27b-7gb")
        with self.assertRaises(RuntimeError):
            ensure(None, "bon2.5:27b-7gb")

    def test_all_python_wheels_are_hash_pinned(self):
        packages = self.app["TOOL_LOCK"]["bootstrap_packages"] + self.app["TOOL_LOCK"]["python_packages"]
        for package in packages:
            self.assertTrue(package["wheel"])
            self.assertRegex(package["sha256"], r"^[0-9a-f]{64}$")

    def test_reuse_manifest_scopes_mit_to_bon_authored_files(self):
        manifest = tomllib.loads((ROOT / "REUSE.toml").read_text(encoding="utf-8"))
        self.assertEqual(manifest["version"], 1)
        self.assertEqual(manifest["annotations"][0]["precedence"], "closest")
        self.assertEqual(manifest["annotations"][0]["SPDX-License-Identifier"], "MIT")
        self.assertEqual(manifest["annotations"][0]["SPDX-FileCopyrightText"], "2026 Cemal Burak Ay")
        tracked = subprocess.run(
            ["git", "ls-files", "-z"], cwd=ROOT, check=True, capture_output=True
        ).stdout.decode().split("\0")
        # Patches against llama.cpp carry its copyright, in their own annotation.
        patterns = [pattern for annotation in manifest["annotations"] for pattern in annotation["path"]]
        for relative_path in filter(None, tracked):
            if relative_path == "REUSE.toml" or relative_path == "LICENSE" or relative_path.startswith("LICENSES/"):
                continue
            self.assertTrue(any(fnmatch.fnmatchcase(relative_path, pattern) for pattern in patterns), relative_path)
        license_text = (ROOT / "LICENSE").read_text(encoding="utf-8")
        self.assertIn("MIT License", license_text)
        self.assertIn("Copyright (c) 2026 Cemal Burak Ay", license_text)

    def test_model_hash_verification_and_marker(self):
        payload = b"Bon model integrity test"
        expected = hashlib.sha256(payload).hexdigest()
        app_globals = self.app["verify_model_integrity"].__globals__
        original_work = app_globals["WORK"]
        original_marker_dir = app_globals["MODEL_INTEGRITY_DIR"]
        original_specs = app_globals["MODEL_SPECS"]
        with tempfile.TemporaryDirectory() as temporary_directory:
            root = Path(temporary_directory)
            model_path = root / "sample.gguf"
            model_path.write_bytes(payload)
            app_globals["WORK"] = root
            app_globals["MODEL_INTEGRITY_DIR"] = root / ".integrity"
            app_globals["MODEL_SPECS"] = {"sample": {"sha256": expected}}
            try:
                self.app["verify_model_integrity"]("sample", model_path)
                self.assertTrue((root / ".integrity" / "sample.json").is_file())
                model_path.write_bytes(b"altered model bytes")
                with self.assertRaises(RuntimeError):
                    self.app["verify_model_integrity"]("sample", model_path)
            finally:
                app_globals["WORK"] = original_work
                app_globals["MODEL_INTEGRITY_DIR"] = original_marker_dir
                app_globals["MODEL_SPECS"] = original_specs

    def test_model_notices_are_retained_cached_and_hash_checked(self):
        payload = b"Upstream copyright and license notice\n"
        expected = hashlib.sha256(payload).hexdigest()
        ensure = self.app["ensure_model_notices"]
        corrupted_download = [False]

        def download(repo, filename, *, revision, local_dir, force_download):
            destination = Path(local_dir) / filename
            destination.parent.mkdir(parents=True, exist_ok=True)
            destination.write_bytes(b"corrupt notice" if corrupted_download[0] else payload)
            return str(destination)

        downloader = Mock(side_effect=download)
        fake_hub = types.ModuleType("huggingface_hub")
        fake_hub.hf_hub_download = downloader
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            overrides = {
                "WORK": root,
                "MODEL_SPECS": {"sample": {"repo": "publisher/model", "revision": "pinned-revision", "legal_files": [{"file": "NOTICE.txt", "sha256": expected}]}},
            }
            with patch.dict(ensure.__globals__, overrides), patch.dict(sys.modules, {"huggingface_hub": fake_hub}):
                ensure("sample")
                local_notice = root / ".licenses" / "publisher--model" / "pinned-revision" / "NOTICE.txt"
                self.assertEqual(local_notice.read_bytes(), payload)
                ensure("sample")
                self.assertEqual(downloader.call_count, 1)
                local_notice.write_bytes(b"tampered notice")
                corrupted_download[0] = True
                with self.assertRaisesRegex(RuntimeError, "legal-file SHA-256 mismatch"):
                    ensure("sample")
                self.assertTrue(downloader.call_args.kwargs["force_download"])

    def test_search_reports_bot_challenge_instead_of_empty_results(self):
        # Synthetic response: no network access, and no real DuckDuckGo page is stored.
        challenge_page = b"<html><body>Unfortunately, bots use DuckDuckGo too. anomaly-modal</body></html>"

        class FakeResponse:
            status = 202

            def __enter__(self):
                return self

            def __exit__(self, *exc):
                return False

            def read(self):
                return challenge_page

        with patch("urllib.request.urlopen", return_value=FakeResponse()):
            with self.assertRaisesRegex(ValueError, "unavailable"):
                self.app["duckduckgo_search"]("python 3.12")
            results, error = self.app["execute_web_search"]("python 3.12")
        self.assertEqual(results, [])
        self.assertIn("currently unavailable", error)


class ContextAndCompactionTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.app = runpy.run_path(str(SOURCE))

    def test_token_counts_accept_common_spellings(self):
        parse = self.app["parse_token_count"]
        self.assertEqual([parse(t) for t in ("32768", "32,768", "32.768", "32_768", "32k", "8K")], [32768] * 5 + [8192])
        self.assertEqual([parse(t) for t in ("", "0", "abc", "-5", "1.5k", "k")], [None] * 6)

    def test_percent_accepts_both_sign_positions(self):
        parse = self.app["parse_percent"]
        self.assertEqual([parse(t) for t in ("10", "10%", "%10", "2,5%", "0.5")], [10.0, 10.0, 10.0, 2.5, 0.5])
        self.assertEqual([parse(t) for t in ("0", "100", "150", "on", "")], [None] * 5)

    def test_context_limits_can_be_given_together_or_alone(self):
        parse = self.app["parse_context_limits"]
        self.assertEqual(parse(["input", "32768", "output", "8192"]), {"input": 32768, "output": 8192})
        self.assertEqual(parse(["output", "4k", "input", "16k"]), {"input": 16384, "output": 4096})
        self.assertEqual(parse(["input", "2048"]), {"input": 2048})
        self.assertEqual(parse(["out", "512"]), {"output": 512})
        for bad in ([], ["input"], ["input", "x"], ["length", "max"], ["input", "1", "input", "2"], ["status"]):
            self.assertIsNone(parse(bad))

    def test_context_usage_reports_distance_to_auto_compaction(self):
        usage = self.app["context_usage"](9_000, 10_000, 1.0)
        self.assertEqual((round(usage["used_percent"]), round(usage["left_percent"]), round(usage["until_auto_percent"])), (90, 10, 9))
        self.assertEqual((usage["left_tokens"], usage["until_auto_tokens"]), (1_000, 900))
        full = self.app["context_usage"](12_000, 10_000, 1.0)
        self.assertEqual((full["left_percent"], full["until_auto_percent"], full["left_tokens"], full["until_auto_tokens"]), (0.0, 0.0, 0, 0))

    def test_settings_survive_a_restart_and_ignore_bad_files(self):
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "repl-settings.json"
            with patch.dict(self.app["load_repl_settings"].__globals__, {"REPL_SETTINGS_FILE": path}):
                self.assertEqual(self.app["load_repl_settings"](), {"auto_compact": True, "auto_compact_percent": 1.0, "max_turns": 0})
                self.app["save_repl_settings"]({"auto_compact": False, "auto_compact_percent": 10.0, "max_turns": 6})
                self.assertEqual(self.app["load_repl_settings"](), {"auto_compact": False, "auto_compact_percent": 10.0, "max_turns": 6})
                path.write_text('{"auto_compact": "yes", "auto_compact_percent": 500, "max_turns": -3}', encoding="utf-8")
                self.assertEqual(self.app["load_repl_settings"](), {"auto_compact": True, "auto_compact_percent": 1.0, "max_turns": 0})
                path.write_text("not json", encoding="utf-8")
                self.assertEqual(self.app["load_repl_settings"](), {"auto_compact": True, "auto_compact_percent": 1.0, "max_turns": 0})

    def test_summary_request_is_appended_to_the_cached_conversation(self):
        system = {"role": "system", "content": "s"}
        history = [{"role": "user", "content": "a"}, {"role": "assistant", "content": "b"}]
        seen = []

        def ask(messages, max_tokens):
            seen.append((messages, max_tokens))
            return "Short summary.", "stop"

        result = self.app["summarize_messages"](system, history, 200, 10_000, "dates", ask, lambda messages: 100)
        self.assertEqual(result, "Short summary.")
        messages, max_tokens = seen[0]
        self.assertEqual(messages[:3], [system, *history])
        self.assertEqual(messages[3]["role"], "user")
        self.assertIn("dates", messages[3]["content"])
        self.assertEqual(max_tokens, 200)

    def test_oversized_conversation_is_summarized_in_halves_then_merged(self):
        system = {"role": "system", "content": "s"}
        history = [{"role": "user", "content": "q1"}, {"role": "assistant", "content": "", "tool_calls": [{}]},
                   {"role": "tool", "content": "r"}, {"role": "assistant", "content": "a1"},
                   {"role": "user", "content": "q2"}, {"role": "assistant", "content": "a2"}]
        calls = []

        def ask(messages, max_tokens):
            calls.append(messages[1:-1])
            return f"part{len(calls)}", "stop"

        count = lambda messages: 9_000 if len(messages) == 8 else 100
        result = self.app["summarize_messages"](system, history, 200, 5_000, "", ask, count)
        self.assertEqual(result, "part3")
        self.assertEqual(len(calls), 3)
        self.assertEqual(calls[0] + calls[1], history)
        self.assertNotEqual(calls[1][0]["role"], "tool")  # a tool result is never separated from its call
        self.assertIn("part1", calls[2][0]["content"])
        self.assertIn("part2", calls[2][0]["content"])

    def test_cut_off_summary_ends_at_a_sentence(self):
        system = {"role": "system", "content": "s"}
        history = [{"role": "user", "content": "a"}, {"role": "assistant", "content": "b"}]
        ask = lambda messages, max_tokens: ("First sentence is complete. Second one is also fine. The third was cut of", "length")
        self.assertEqual(self.app["summarize_messages"](system, history, 50, 10_000, "", ask, lambda m: 1),
                         "First sentence is complete. Second one is also fine.")

    def test_compacted_history_is_a_user_and_assistant_pair(self):
        compacted = self.app["compacted_history"]("facts")
        self.assertEqual([m["role"] for m in compacted], ["user", "assistant"])
        self.assertTrue(compacted[0]["content"].endswith("facts"))

    def test_output_limit_changes_at_run_time(self):
        app = runpy.run_path(str(SOURCE))
        tag = app["DEFAULT_MODEL_TAG"]
        self.assertEqual(app["max_input_for"](tag), 32_768)
        app["set_output_limit"](4_096)
        self.assertEqual(app["max_input_for"](tag), 36_864)
        command = [str(part) for part in app["server_command"]("m.gguf", tag)]
        self.assertEqual(command[command.index("-n") + 1], "4096")

    def test_token_count_falls_back_to_an_estimate_without_a_server(self):
        with patch.dict(self.app["count_prompt_tokens"].__globals__, {"server_json": Mock(side_effect=OSError("down"))}):
            self.assertGreater(self.app["count_prompt_tokens"]([{"role": "user", "content": "x" * 3000}]), 1000)

    def test_context_length_replaces_the_old_size_commands(self):
        text = SOURCE.read_text(encoding="utf-8")
        self.assertIn("words[0]=='length' and (words[1] in ('min','avg','max')", text)
        for old in ("BON_CONTEXT_MODE", "CONTEXT_MODE", "fast_context", "FAST_CONTEXT", "'fast'", "/context fast", "/context max"):
            self.assertNotIn(old, text)
        self.assertNotIn("fast_context", (ROOT / "tools" / "tool-lock.json").read_text(encoding="utf-8"))
        self.assertIn("/context length <tokens|min|avg|max>", "\n".join(self.app["REPL_HELP"]))

    def test_oldest_turns_are_dropped_beyond_the_limit(self):
        u = lambda text: {"role": "user", "content": text}
        a = lambda text: {"role": "assistant", "content": text}
        search = [u("q2"), {"role": "assistant", "content": "", "tool_calls": [{}]}, {"role": "tool", "content": "r"}, a("a2")]
        history = [u("q1"), a("a1"), *search, u("q3"), a("a3")]
        self.assertEqual([len(turn) for turn in self.app["split_turns"](history)], [2, 4, 2])
        self.assertEqual(self.app["limit_turns"](history, 0), (history, 0))
        self.assertEqual(self.app["limit_turns"](history, 3), (history, 0))
        self.assertEqual(self.app["limit_turns"](history, 2), ([*search, u("q3"), a("a3")], 1))  # a search turn stays whole
        self.assertEqual(self.app["limit_turns"](history, 1), ([u("q3"), a("a3")], 2))

    def test_compaction_summary_survives_the_turn_limit(self):
        summary = self.app["compacted_history"]("facts")
        later = [{"role": "user", "content": "q1"}, {"role": "assistant", "content": "a1"},
                 {"role": "user", "content": "q2"}, {"role": "assistant", "content": "a2"}]
        self.assertEqual(self.app["limit_turns"](summary + later, 1), (summary + later[2:], 1))
        self.assertEqual(self.app["limit_turns"](summary + later, 2), (summary + later, 0))

    def test_history_is_on_by_default(self):
        text = SOURCE.read_text(encoding="utf-8")
        self.assertIn("history=[]; history_enabled=True", text)
        self.assertNotIn("one-shot", text)

    def test_test_documents_differ_from_their_first_words(self):
        first, second = self.app["test_document"](3, 1), self.app["test_document"](3, 2)
        self.assertEqual(first.count("[1."), 3)
        self.assertNotEqual(first[:4], second[:4])

    def test_help_lists_the_new_commands(self):
        text = "\n".join(self.app["REPL_HELP"])
        for command in ("/context input", "/context | /context status", "/compact auto", "/compact status", "/hist"):
            self.assertIn(command, text)


if __name__ == "__main__":
    unittest.main()


class PortabilityTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        import json
        import re
        cls.re = re
        cls.lock = json.loads((ROOT / "tools" / "tool-lock.json").read_text(encoding="utf-8"))

    def test_default_model_is_a_known_tag_with_runtime_profile(self):
        models = self.lock["models"]
        self.assertIn(models["default"], models["tags"])
        self.assertIn(models["default"], models["runtime"])

    def test_scripts_do_not_hardcode_the_default_tag(self):
        for name in ("setup-repo-mac.sh", "bon", "scripts/setup-repo.ps1", "setup-repo-win.cmd", "bon.cmd"):
            text = (ROOT / name).read_text(encoding="utf-8")
            self.assertNotRegex(text, r"bon2(\.5)?:27b", name)

    def test_mac_setup_lock_keys_resolve(self):
        text = (ROOT / "setup-repo-mac.sh").read_text(encoding="utf-8")
        keys = set(self.re.findall(r'\$\(lock ([A-Za-z0-9_.$]+)\)', text))
        self.assertTrue(keys)
        for key in keys:
            for arch in ("arm64", "x64") if "$ARCH" in key else (None,):
                node = self.lock
                for part in (key.replace("$ARCH", arch) if arch else key).split("."):
                    self.assertIn(part, node, key)
                    node = node[part]

    def test_mac_requirements_are_fully_hash_pinned(self):
        for arch, rel in self.lock["macos"]["requirements"].items():
            lines = [l for l in (ROOT / rel).read_text(encoding="utf-8").splitlines() if l and not l.startswith("#")]
            self.assertGreater(len(lines), 10, arch)
            for line in lines:
                self.assertRegex(line, r"^[a-z0-9-]+==[\w.]+ --hash=sha256:[0-9a-f]{64}$")
            self.assertTrue(any(l.startswith("huggingface-hub==") for l in lines))

    def test_mac_archive_pins_cover_both_architectures(self):
        mac = self.lock["macos"]
        for arch in ("arm64", "x64"):
            self.assertRegex(mac["python"]["archives"][arch]["sha256"], r"^[0-9a-f]{64}$")
            self.assertRegex(mac["runtime"]["archives"][arch]["sha256"], r"^[0-9a-f]{64}$")
            self.assertIn(self.lock["runtime"]["release"].split("-", 1)[1].split("-")[0], mac["runtime"]["archives"][arch]["filename"])

    def test_mac_scripts_are_posix_sh(self):
        for name in ("setup-repo-mac.sh", "bon", "scripts/build-qwen4-macos.sh"):
            data = (ROOT / name).read_bytes()
            self.assertTrue(data.startswith(b"#!/bin/sh\n"), name)
            self.assertNotIn(b"\r\n", data, name)

    def test_requirements_match_windows_lock_versions_and_arch_sets(self):
        norm = lambda n: n.lower().replace("_", "-")
        win = {norm(p["name"]): p["version"] for p in self.lock["python_packages"]}
        sets = {}
        for arch, rel in self.lock["macos"]["requirements"].items():
            pins = {}
            for line in (ROOT / rel).read_text(encoding="utf-8").splitlines():
                if line and not line.startswith("#"):
                    name, version = line.split(" ")[0].split("==")
                    pins[name] = version
            sets[arch] = set(pins)
            for name, version in pins.items():
                self.assertEqual(win.get(name), version, f"{arch}:{name} differs from the Windows lock")
        self.assertEqual(sets["arm64"], sets["x64"])

    def test_apple_silicon_pins_are_arm64_only(self):
        mac = self.lock["macos"]
        self.assertIn("aarch64-apple-darwin", mac["python"]["archives"]["arm64"]["url"])
        name = mac["runtime"]["archives"]["arm64"]["filename"]
        self.assertTrue(name.endswith("macos-arm64.tar.gz"), name)
        self.assertNotIn("x64", name)

    def test_windows_runtime_is_cuda13(self):
        runtime = self.lock["runtime"]
        self.assertTrue(runtime["cuda_version"].startswith("13."))
        for archive in runtime["archives"]:
            self.assertIn("cuda-13", archive["filename"])

    def test_platform_selection_for_apple_silicon(self):
        with patch.object(sys, "platform", "darwin"):
            app = runpy.run_path(str(SOURCE))
        self.assertEqual(app["SERVER"].parts[-3:], ("tools", "prism-macos", "llama-server"))
        self.assertEqual(app["SETUP_HINT"], "setup-repo-mac.sh")

    def test_only_bon3_uses_its_own_runtime(self):
        with patch.object(sys, "platform", "darwin"):
            app = runpy.run_path(str(SOURCE))
        for tag in app["MODEL_SPECS"]:
            expected = "prism-macos-qwen4" if tag == "bon3:35b" else "prism-macos"
            self.assertEqual(app["server_for"](tag).parts[-2:], (expected, "llama-server"), tag)
            self.assertEqual(app["server_command"]("m.gguf", tag)[0], app["server_for"](tag), tag)
        build = self.lock["macos"]["qwen4_build"]
        self.assertEqual(self.lock["models"]["runtime"]["bon3:35b"]["server_dir"], build["output_dir"])
        self.assertEqual(build["commit"], self.lock["runtime"]["source_revision"])
        self.assertTrue(list((ROOT / build["patch_dir"]).glob("*.patch")))
        self.assertGreater(app["max_input_for"]("bon3:35b"), 1000)

    def test_start_up_line_credits_the_right_publisher(self):
        app = runpy.run_path(str(SOURCE))
        for tag in app["MODEL_SPECS"]:
            text = app["powered_by"](tag)
            if tag == "bon3:35b":
                self.assertIn("community upload", text)
                self.assertIn("not a PrismML", text)
            else:
                self.assertEqual(text, "PrismML Ternary-Bonsai", tag)
        self.assertIn("powered by {powered_by(current_tag)}.", SOURCE.read_text(encoding="utf-8"))

    def test_bon3_is_refused_off_apple_silicon_before_any_download(self):
        with patch.object(sys, "platform", "win32"):
            app = runpy.run_path(str(SOURCE))
            self.assertIn("Apple Silicon", app["runtime_problem"]("bon3:35b"))
            self.assertIsNone(app["runtime_problem"]("bon2.5:27b-5gb"))

    def test_tuned_default_profile_for_8gb_gpus(self):
        models = self.lock["models"]
        self.assertEqual(models["default"], "bon2.5:27b-5gb-mtp")
        profile = models["runtime"][models["default"]]
        self.assertEqual((profile["kv"], profile["ubatch"], profile["default_context"], profile["max_slots"]), ("q4_0", 256, 40960, 1))
        self.assertEqual(profile["spec"][:2], ["--spec-type", "draft-mtp"])
        self.assertEqual(profile["spec_darwin"][profile["spec_darwin"].index("--spec-draft-n-max") + 1], "1")
        for tag, runtime in models["runtime"].items():
            # One KV type everywhere, except bon3:35b, which was only tested with q8_0.
            self.assertEqual(runtime["kv"], "q8_0" if tag == "bon3:35b" else "q4_0", tag)
            self.assertIn(tag, models["tags"])
            self.assertIn("legal_files", models["tags"][tag])

    def test_server_command_uses_speculative_profile(self):
        app = runpy.run_path(str(SOURCE))
        cmd = [str(p) for p in app["server_command"]("m.gguf", app["DEFAULT_MODEL_TAG"])]
        self.assertIn("draft-mtp", cmd)
        self.assertEqual(cmd[cmd.index("-ctk") + 1], "q4_0")
        self.assertEqual(cmd[cmd.index("-ctv") + 1], "q4_0")
        self.assertEqual(cmd[cmd.index("-c") + 1], "40960")
        self.assertEqual(cmd[cmd.index("-np") + 1], "1")
        self.assertEqual(cmd[cmd.index("-n") + 1], "8192")

    def test_server_is_warmed_up_after_start(self):
        text = SOURCE.read_text(encoding="utf-8")
        start = text.index("def start_server(")
        self.assertLess(text.index("warm_up_server()", start), text.index("write_server_state(proc", start))

    def test_warm_up_sends_a_tiny_request_before_the_system_prompt(self):
        app = runpy.run_path(str(SOURCE))
        sent = []

        class Response:
            def __enter__(self): return self
            def __exit__(self, *args): return False
            def read(self): return b"{}"

        def urlopen(request, timeout=None):
            sent.append(__import__("json").loads(request.data.decode("utf-8")))
            return Response()

        with patch.object(app["urllib"].request, "urlopen", urlopen):
            self.assertTrue(app["warm_up_server"]())
        self.assertEqual(len(sent), 2)
        self.assertEqual([m["role"] for m in sent[0]["messages"]], ["user"])
        self.assertEqual(sent[0]["max_tokens"], 1)
        self.assertEqual(sent[1]["messages"][0]["role"], "system")
        self.assertIn("tools", sent[1])
        with patch.object(app["urllib"].request, "urlopen", Mock(side_effect=OSError("down"))):
            self.assertFalse(app["warm_up_server"]())

    def test_health_check_is_instant_when_nothing_listens(self):
        app = runpy.run_path(str(SOURCE))
        opened = Mock(side_effect=AssertionError("must not connect"))
        with patch.dict(app["healthy"].__globals__, {"port_is_available": lambda port: True}), patch.object(app["urllib"].request, "urlopen", opened):
            self.assertFalse(app["healthy"]())

    def test_fallback_ladder_steps_down_to_cpu(self):
        app = runpy.run_path(str(SOURCE))
        g = app["server_command"].__globals__
        tag = app["DEFAULT_MODEL_TAG"]
        seen = []
        for level in range(len(app["FALLBACK_STEPS"])):
            g["SERVER_FALLBACK_LEVEL"] = level
            cmd = [str(p) for p in app["server_command"]("m.gguf", tag)]
            seen.append((cmd[cmd.index("-ngl") + 1], "-kvo" in cmd, "draft-mtp" in cmd))
            self.assertEqual(cmd[cmd.index("-c") + 1], "40960")  # the context is never reduced
        self.assertEqual(seen, [("99", True, True), ("99", True, False), ("99", False, False), ("32", False, False), ("0", False, False)])
        app["reset_server_fallback"]()
        self.assertEqual(g["SERVER_FALLBACK_LEVEL"], 0)

    def test_recover_server_restarts_one_step_lower(self):
        app = runpy.run_path(str(SOURCE))
        g = app["recover_server"].__globals__
        started = Mock(return_value=("proc", "log", True))
        with patch.dict(g, {"start_server": started, "stop_server": Mock(), "stop_orphaned_server": Mock()}):
            self.assertEqual(app["recover_server"](None, None, "m.gguf", app["DEFAULT_MODEL_TAG"]), ("proc", "log", True))
            self.assertEqual(g["SERVER_FALLBACK_LEVEL"], 1)
            started.side_effect = [RuntimeError("llama-server failed to start"), ("proc", "log", True)]
            app["recover_server"](None, None, "m.gguf", app["DEFAULT_MODEL_TAG"])
            self.assertEqual(g["SERVER_FALLBACK_LEVEL"], 3)
            g["SERVER_FALLBACK_LEVEL"] = len(app["FALLBACK_STEPS"]) - 1
            with self.assertRaises(RuntimeError):
                app["recover_server"](None, None, "m.gguf", app["DEFAULT_MODEL_TAG"])

    def test_prompt_caching_is_always_on_with_a_stable_prefix(self):
        app = runpy.run_path(str(SOURCE))
        messages = [{"role": "user", "content": "x"}]
        with_tool = app["build_chat_payload"](messages, include_tools=True)
        without_tool = app["build_chat_payload"](messages, include_tools=False)
        for payload in (with_tool, without_tool):
            self.assertIs(payload["cache_prompt"], True)
            self.assertEqual(payload["tools"], [app["WEB_SEARCH_TOOL"]])
        self.assertEqual(with_tool["tool_choice"], "auto")
        self.assertEqual(without_tool["tool_choice"], "none")
        cmd = [str(p) for p in app["server_command"]("m.gguf", app["DEFAULT_MODEL_TAG"])]
        for flag in ("--no-cache-prompt", "--cache-ram", "-cram", "--no-cache-idle-slots"):
            self.assertNotIn(flag, cmd)

    def test_full_offload_and_flash_attention_flags(self):
        app = runpy.run_path(str(SOURCE))
        cmd = [str(p) for p in app["server_command"]("m.gguf", app["DEFAULT_MODEL_TAG"])]
        self.assertEqual(cmd[cmd.index("-ngl") + 1], "99")
        self.assertEqual(cmd[cmd.index("-fa") + 1], "on")
        self.assertIn("-kvo", cmd)
        self.assertEqual(cmd[cmd.index("-ub") + 1], "256")

    def test_mtp_tag_pins_a_verified_file(self):
        tag = self.lock["models"]["tags"]["bon2.5:27b-5gb-mtp"]
        self.assertEqual(tag["file"], "Ternary-Bonsai-2.5-27B-PTQ1_0-mtp.gguf")
        self.assertEqual(tag["size"], 6232818944)
        self.assertRegex(tag["sha256"], r"^[0-9a-f]{64}$")

    def test_macos_uses_same_model_and_metal_draft_settings(self):
        with patch.object(sys, "platform", "darwin"):
            app = runpy.run_path(str(SOURCE))
            cmd = [str(p) for p in app["server_command"]("m.gguf", app["DEFAULT_MODEL_TAG"])]
        self.assertEqual(app["DEFAULT_MODEL_TAG"], "bon2.5:27b-5gb-mtp")
        self.assertEqual(cmd[cmd.index("--spec-draft-n-max") + 1], "1")
        self.assertEqual(cmd[cmd.index("-ctk") + 1], "q4_0")
        self.assertEqual(cmd[cmd.index("-c") + 1], "40960")
