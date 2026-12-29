#!/usr/bin/env python3
"""Assemble supplied Matilda WAV files without changing picture timing."""
import argparse
import json
import re
import subprocess
import tempfile
import wave
from pathlib import Path

RATE = 48000


def execute(*args):
    result = subprocess.run(args, check=True, capture_output=True)
    return result.stdout


def pcm(path):
    return execute("ffmpeg", "-nostdin", "-v", "error", "-i", str(path),
                   "-ac", "1", "-ar", str(RATE), "-f", "s16le", "-")


def measure(path):
    result = subprocess.run(["ffmpeg", "-nostdin", "-hide_banner", "-i", str(path),
                             "-af", "loudnorm=I=-16:LRA=7:TP=-1.5:print_format=json",
                             "-f", "null", "-"], check=True, capture_output=True, text=True)
    return json.loads(re.findall(r"\{[^{}]+\}", result.stderr)[-1])


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("project", type=Path, help="episode directory containing voice/ and export/")
    parser.add_argument("variant", choices=("lang", "short"))
    parser.add_argument("wav_dir", type=Path)
    args = parser.parse_args()
    folder = args.project.resolve()
    plan = json.loads((folder / "voice" / args.variant / "segments.json").read_text())
    video = folder / "export" / f"oc-tutorial-{folder.name}-{args.variant}-stumm.mp4"
    result = video.with_name(video.name.replace("-stumm", "-vertont"))
    if not video.is_file():
        parser.error(f"Verified picture edit missing: {video}")
    missing = [item["wav"] for item in plan if not (args.wav_dir / item["wav"]).is_file()]
    if missing:
        parser.error("Missing verified Matilda WAVs: " + ", ".join(missing))
    if result.exists():
        parser.error(f"Output already exists: {result}")
    with tempfile.TemporaryDirectory(prefix="oc-voice-", dir=folder) as temp:
        temp = Path(temp)
        sound = temp / "timed-voice.wav"
        with wave.open(str(sound), "wb") as track:
            track.setparams((1, 2, RATE, 0, "NONE", "not compressed"))
            cursor = 0
            for item in plan:
                start = round(item["start"] * RATE)
                end = round(item["end"] * RATE)
                data = pcm(args.wav_dir / item["wav"])
                slots = end - start
                if not data or len(data) > slots * 2:
                    parser.error(f'{item["id"]}: expected audible speech within {item["target_seconds"]} s')
                track.writeframes(b"\0" * (2 * (start - cursor)))
                track.writeframes(data + b"\0" * (slots * 2 - len(data)))
                cursor = end
        stats = measure(sound)
        if not all(float("-inf") < float(stats[k]) < float("inf")
                   for k in ("input_i", "input_tp", "input_lra", "input_thresh", "target_offset")):
            parser.error("The supplied tracks give no measurable narration.")
        filter_string = ("loudnorm=I=-16:LRA=7:TP=-1.5"
                         f":measured_I={stats['input_i']}:measured_TP={stats['input_tp']}"
                         f":measured_LRA={stats['input_lra']}:measured_thresh={stats['input_thresh']}"
                         f":offset={stats['target_offset']}:linear=true,aresample=48000")
        staged = temp / "master.mp4"
        execute("ffmpeg", "-nostdin", "-v", "error", "-i", str(video), "-i", str(sound),
                "-map", "0:v:0", "-map", "1:a:0", "-c:v", "copy", "-af", filter_string,
                "-c:a", "aac", "-ar", str(RATE), "-b:a", "160k", "-t", str(plan[-1]["end"]),
                "-movflags", "+faststart", str(staged))
        final_stats = measure(staged)
        if float(final_stats["input_tp"]) > -1 or abs(float(final_stats["input_i"]) + 16) > 1.5:
            parser.error(f"Mix misses target; measured {final_stats['input_i']} LUFS, {final_stats['input_tp']} dBTP")
        execute("ffmpeg", "-nostdin", "-v", "error", "-xerror", "-i", str(staged), "-f", "null", "-")
        staged.replace(result)
        result.with_suffix(".loudness.json").write_text(json.dumps(final_stats, indent=2) + "\n")
    print(result)


if __name__ == "__main__":
    main()
