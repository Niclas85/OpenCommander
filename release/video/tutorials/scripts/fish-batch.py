#!/usr/bin/env python3
"""Offline, serial adapter for the user's verified Fish skill command."""
import argparse
import fcntl
import json
import os
import platform
import shutil
import subprocess
from pathlib import Path

parser = argparse.ArgumentParser()
parser.add_argument("voice_dir", type=Path)
parser.add_argument("--launcher", required=True, type=Path, help="installed fish-audio-tts launcher")
parser.add_argument("--command", type=Path, help="verified JSON argument list for the installed launcher")
parser.add_argument("--matilda", type=Path, help="approved Matilda reference file")
parser.add_argument("--probe", action="store_true", help="save offline CLI help and stop")
args = parser.parse_args()
if platform.system() != "Linux" or not shutil.which("unshare"):
    parser.error("This production adapter requires Linux and an isolated network namespace.")
if not args.launcher.is_file() or not os.access(args.launcher, os.X_OK):
    parser.error("The approved Fish skill launcher is missing or is not executable.")
voice = args.voice_dir.resolve()
runner = ["unshare", "-Urn", "--", str(args.launcher.resolve())]
probe = subprocess.run([*runner, "--help"], check=True, capture_output=True, text=True)
help_text = probe.stdout + probe.stderr
(voice / "fish-cli-help.txt").write_text(help_text)
if args.probe:
    print(voice / "fish-cli-help.txt")
    raise SystemExit(0)
if not args.command or not args.matilda or not args.matilda.is_file() or not args.matilda.stat().st_size:
    parser.error("Provide a verified argument list and the approved local Matilda reference.")
template = json.loads(args.command.read_text())
if not isinstance(template, list) or not all(isinstance(x, str) for x in template):
    parser.error("Command template must be a JSON argument array, excluding the launcher.")
if template.count("--model") != 1 or template[template.index("--model") + 1:template.index("--model") + 2] != ["drama-3-local"]:
    parser.error("The only allowed model is --model drama-3-local.")
if "--model" not in help_text:
    parser.error("This launcher did not document the required --model option.")
joined = " ".join(template)
if not all(key in joined for key in ("{text_file}", "{wav}", "{matilda}")):
    parser.error("Use documented file-based arguments and all three placeholders.")
if any(x.startswith(("http://", "https://")) for x in template):
    parser.error("URL inputs are forbidden for this offline production.")
for flag in (x for x in template if x.startswith("--")):
    if flag.split("=", 1)[0] not in help_text:
        parser.error(f"Flag does not occur in installed CLI help: {flag}")
out = voice / "wav"
out.mkdir(exist_ok=True)
lock = Path.home() / ".opencommander-matilda-gpu.lock"
with lock.open("a") as gpu_lock:
    fcntl.flock(gpu_lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    for line in (voice / "batch.jsonl").read_text().splitlines():
        item = json.loads(line)
        path = voice / item["text_file"]
        wav = out / item["wav"]
        if wav.exists():
            raise SystemExit(f"Output already exists, protect existing recordings: {wav}")
        values = dict(text_file=str(path), wav=str(wav), matilda=str(args.matilda.resolve()))
        subprocess.run([*runner, *(token.format_map(values) for token in template)], check=True)
        if not wav.is_file() or not wav.stat().st_size:
            raise SystemExit(f"Fish did not write {wav}")
