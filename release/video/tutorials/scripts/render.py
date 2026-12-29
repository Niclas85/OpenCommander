#!/usr/bin/env python3
"""Render the timed edit manifest with real media and typographic explanations."""
import argparse
import json
import math
import re
import shutil
import subprocess
import tempfile
import textwrap
from pathlib import Path

from PIL import Image, ImageDraw, ImageFont, ImageOps

ROOT = Path(__file__).resolve().parents[1]
FONT = "/System/Library/Fonts/Avenir Next.ttc"
WHITE, MINT, PALE = "#f0f8fe", "#74edd1", "#bfd5df"
FPS = 30


def run(*argv):
    subprocess.run(argv, cwd=ROOT, check=True)


def font(size, bold=False):
    return ImageFont.truetype(FONT, size, index=0 if bold else 2)


def wrap_pixels(value, size, pixels, bold=False):
    f = font(size, bold)
    lines = []
    for word in value.split():
        if lines and f.getlength(lines[-1] + " " + word) <= pixels:
            lines[-1] += " " + word
        else:
            lines.append(word)
    return lines


def paint(d, x, y, value, size, color=WHITE, bold=False, anchor="lt"):
    d.text((x, y), value, font=font(size, bold), fill=color, anchor=anchor)


def background(width, height):
    image = Image.new("RGB", (112, 112))
    image.putdata([
        (round(10 + 9 * q), round(20 + 42 * q), round(34 + 44 * q))
        for y in range(112) for x in range(112)
        for q in [math.exp(-(((x - 76) / 57) ** 2 + ((y - 50) / 82) ** 2))]
    ])
    return image.resize((width, height), Image.Resampling.BICUBIC)


def plate(ep, row, size):
    w, h = size
    vertical = h > w
    image = background(w, h)
    d = ImageDraw.Draw(image)
    media = row.get("file")
    if not media:
        logo = Image.open(ROOT / "assets/logo.png").convert("RGBA")
        s = 112 if vertical else 102
        logo = logo.resize((s, s), Image.Resampling.LANCZOS)
        x, y = (120, 318) if vertical else (144, 225)
        image.paste(logo, (x, y), logo)
        d = ImageDraw.Draw(image)
        y += s + (56 if vertical else 49)
        paint(d, x, y, row.get("tag", ep["label"]), 33 if vertical else 31, MINT)
        y += 73
        size_label = 71 if vertical else 80
        w_label = 824 if vertical else 1600
        for line in wrap_pixels(row["head"], size_label, w_label, True):
            paint(d, x, y, line, size_label, WHITE, True)
            y += size_label + 15
        y += 26
        size_line = 45 if vertical else 43
        for line in wrap_pixels(row["cue"], size_line, w_label):
            paint(d, x, y, line, size_line, PALE)
            y += size_line + 11
        if row.get("end"):
            y += 37
            paint(d, x, y, "opencommander.top" + ep["path"], 43 if vertical else 42, MINT)
        return image

    if vertical:
        y = 220
        paint(d, 110, y, row.get("tag", ep["label"]), 29, MINT)
        for i, line in enumerate(wrap_pixels(row["head"], 57, 860, True)):
            paint(d, 110, 273 + 67 * i, line, 57, WHITE, True)
        for i, line in enumerate(wrap_pixels(row["cue"], 39, 860)):
            paint(d, 110, 1430 + 48 * i, line, 39, PALE)
    else:
        d.rounded_rectangle((114, 87, 157, 93), 3, fill=MINT)
        paint(d, 176, 69, row["head"], 42, WHITE, True)
        for i, line in enumerate(wrap_pixels(row["cue"], 34, 1670)):
            paint(d, 118, 955 + 41 * i, line, 34, PALE)
    return image


def visual_filter(mode, vertical, source_is_image=False, offset=0, clicks=()):
    clip = "[0:v]fps=30"
    if not source_is_image:
        clip += ",tpad=stop_mode=clone:stop_duration=42"
    for when, x, y in clicks:
        start = max(0, when - offset - 0.14)
        end = when - offset + 0.20
        if end >= start:
            clip += (f",drawbox=x={x-16}:y={y-16}:w=32:h=32:t=3:c=0x74edd1@0.90"
                     f":enable='between(t,{start:.3f},{end:.3f})'")
    bg = "[1:v]format=yuv420p[b];"
    def view(crop, width, height, center_x, center_y):
        area = f",crop={crop}" if crop else ""
        return (bg + clip + area + f",scale={width}:{height}:force_original_aspect_ratio=decrease:force_divisible_by=2:flags=lanczos[v];"
                f"[b][v]overlay={center_x}-overlay_w/2:{center_y}-overlay_h/2")
    if mode == "stack" and vertical:
        return (bg + clip + ",split=2[l][r];"
                "[l]crop=iw*0.485:ih*0.55:iw*0.01:ih*0.23,scale=848:-2[l1];"
                "[r]crop=iw*0.485:ih*0.49:iw*0.505:ih*0.23,scale=848:-2[r1];"
                "[b][l1]overlay=116:456[x];[x][r1]overlay=116:920")
    if mode == "ql":
        return view("iw*0.99:ih*0.953:iw*0.005:ih*0.043",
                    1000 if vertical else 1700, 840 if vertical else 770,
                    540 if vertical else 960, 880 if vertical else 535)
    if mode == "drag":
        return view("iw*0.75:ih*0.43:iw*0.145:ih*0.42",
                    1032 if vertical else 1728, 760, 540 if vertical else 960, 890 if vertical else 543)
    if mode == "left":
        return view("iw*0.46:ih*0.60:0:ih*0.15",
                    944 if vertical else 1260, 800, 540 if vertical else 960, 870 if vertical else 535)
    if mode == "right":
        return view("iw*0.46:ih*0.60:iw*0.505:ih*0.15",
                    944 if vertical else 1260, 800, 540 if vertical else 960, 870 if vertical else 535)
    if mode == "app" or mode == "stack":
        crop = "iw:ih*0.75:0:0"
    else:
        crop = None
    return view(crop, 1000 if vertical else 1700, 910 if vertical else 783,
                540 if vertical else 960, 900 if vertical else 536)


def stamp(t, srt):
    ms = round(t * 1000)
    hours, rem = divmod(ms, 3600000)
    minutes, rem = divmod(rem, 60000)
    seconds, millis = divmod(rem, 1000)
    return f"{hours:02d}:{minutes:02d}:{seconds:02d}{',' if srt else '.'}{millis:03d}"


def sidecars(ep, code, variant, shots, basename):
    out = ROOT / code / "export"
    voice = ROOT / code / "voice" / variant
    voice.mkdir(exist_ok=True)
    srt = []
    vtt = ["WEBVTT", ""]
    manifest = []
    start = 0
    cue_count = 0
    for index, row in enumerate(shots, 1):
        end = start + row["seconds"]
        ident = f"oc-{code}-{variant}-{index:02d}"
        line = row["say"]
        if len(line.split()) > row["seconds"] * 2.35:
            print(f"Check reading pace: {ident} ({len(line.split())} words in {row['seconds']} s)", flush=True)
        (voice / f"{ident}.txt").write_text(line + "\n", encoding="utf-8")
        manifest.append(dict(id=ident, start=start, end=end, target_seconds=row["seconds"],
                             text_file=f"{ident}.txt", wav=f"{ident}.wav"))
        lines = textwrap.wrap(line, width=42, break_long_words=False, break_on_hyphens=False)
        blocks = [lines[i:i + 2] for i in range(0, len(lines), 2)]
        weights = [sum(map(len, block)) for block in blocks]
        total = sum(weights)
        covered = 0
        for part, (block, weight) in enumerate(zip(blocks, weights), 1):
            first = start + row["seconds"] * covered / total
            covered += weight
            last = start + row["seconds"] * covered / total
            cue_count += 1
            vtt += [f"{ident}-{part}", f"{stamp(first, False)} --> {stamp(last, False)}", *block, ""]
            srt += [str(cue_count), f"{stamp(first, True)} --> {stamp(last, True)}", *block, ""]
        start = end
    (out / f"{basename}.srt").write_text("\n".join(srt) + "\n", encoding="utf-8")
    (out / f"{basename}.vtt").write_text("\n".join(vtt) + "\n", encoding="utf-8")
    (voice / "segments.json").write_text(json.dumps(manifest, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    (voice / "batch.jsonl").write_text(
        "".join(json.dumps({**s, "text": row["say"]}, ensure_ascii=False) + "\n" for s, row in zip(manifest, shots)),
        encoding="utf-8",
    )


def render(code, variant, ep):
    shots = ep[variant]
    out = ROOT / code / "export"
    basename = f"oc-tutorial-{code}-{variant}"
    sidecars(ep, code, variant, shots, basename)
    if ep.get("script_only"):
        return
    size = (1920, 1080) if variant == "lang" else (1080, 1920)
    with tempfile.TemporaryDirectory(dir=ROOT, prefix=".render-") as temp:
        work = Path(temp)
        entries = []
        for i, row in enumerate(shots):
            plate_file = work / "plate.png"
            plate(ep, row, size).save(plate_file)
            source = row.get("file")
            if source:
                asset = ROOT / source
                if asset.suffix.lower() in {".png", ".jpg", ".jpeg"}:
                    input_options = ["-loop", "1", "-framerate", "30", "-i", str(asset)]
                else:
                    input_options = ["-ss", str(row.get("in", 0)), "-i", str(asset)]
                input_options += ["-loop", "1", "-framerate", "30", "-i", str(plate_file),
                                  "-filter_complex", visual_filter(row.get("mode", "app"), size[0] == 1080,
                                                                    asset.suffix.lower() in {".png", ".jpg", ".jpeg"},
                                                                    row.get("in", 0), row.get("clicks", []))]
            else:
                input_options = ["-loop", "1", "-framerate", "30", "-i", str(plate_file)]
            segment = work / f"{i:03d}.mp4"
            run("ffmpeg", "-nostdin", "-v", "error", "-threads", "3", "-filter_complex_threads", "2",
                *input_options, "-t", str(row["seconds"]), "-an", "-c:v", "libx264", "-threads", "4",
                "-preset", "veryfast", "-crf", "18", "-pix_fmt", "yuv420p", "-r", "30", "-fps_mode", "cfr",
                "-color_range", "tv", "-colorspace", "bt709", "-color_primaries", "bt709", "-color_trc", "bt709", str(segment))
            entries.append(f"file '{segment.name}'")
        concat = work / "concat.txt"
        concat.write_text("\n".join(entries) + "\n")
        result = work / "final.mp4"
        run("ffmpeg", "-nostdin", "-v", "error", "-f", "concat", "-safe", "0", "-i", str(concat),
            "-c", "copy", "-movflags", "+faststart", str(result))
        result.replace(out / f"{basename}-stumm.mp4")


def thumbnail(ep, code):
    row = ep["lang"][0]
    if ep.get("script_only") or not row.get("file"):
        return
    with tempfile.TemporaryDirectory(dir=ROOT) as temp:
        image = Path(temp) / "frame.png"
        run("ffmpeg", "-nostdin", "-v", "error", "-ss", str(row.get("in", 0)),
            "-i", str(ROOT / row["file"]), "-frames:v", "1", str(image))
        bg = background(1280, 720)
        frame = ImageOps.contain(Image.open(image).convert("RGB"), (1050, 537), Image.Resampling.LANCZOS)
        bg.paste(frame, ((1280 - frame.width) // 2, 155))
        d = ImageDraw.Draw(bg)
        paint(d, 88, 65, ep["thumbnail"], 62, WHITE, True)
        bg.save(ROOT / code / "export" / f"oc-tutorial-{code}-thumbnail.png")


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("codes", nargs="+")
    args = parser.parse_args()
    for code in args.codes:
        episode = json.loads((ROOT / code / "schnitt.json").read_text())
        for variant in ("lang", "short"):
            render(code, variant, episode)
        thumbnail(episode, code)
