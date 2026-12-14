#!/usr/bin/env python3
"""合成带字幕的循环 GIF。用 /usr/bin/python3 -E docs/demo/make_gifs.py 运行。"""

import argparse
import io
import json
from pathlib import Path
import re
import sys
from tempfile import NamedTemporaryFile

try:
    from PIL import Image, ImageDraw, ImageFont
except ModuleNotFoundError as exc:
    if exc.name != "PIL":
        raise
    raise SystemExit(
        "找不到 Pillow。若已装在 macOS 的用户 site-packages，请用 "
        "/usr/bin/python3 -E docs/demo/make_gifs.py 运行（-I 会忽略用户目录）。"
    ) from exc


FRAME_LIMIT = 2_000_000
TOTAL_LIMIT = 15_000_000
SHOWCASE_LIMIT = 3_000_000
SHOWCASE_MAX_MS = 60_000
SHOWCASE_RESULT_MS = 1200
SHOWCASE_STEP_MAX_MS = 750
END_HOLD_MS = 1500
STEP_HOLD_MS = 1200
BAR_COLOR = (24, 37, 53)
RULE_COLOR = (217, 226, 234)
COMMAND_COLOR = (255, 173, 117)
SUBTITLE_COLOR = (244, 247, 251)
GLYPH_STEPS = 6
STROKE_COLORS = ((50, 96, 139), (221, 100, 40))  # Match the renderer's input and result materials.
NAME = re.compile(r"[a-z][a-z0-9_]*")
FONT_DIR = Path("/System/Library/Fonts")
CAPTION_FONTS = (
    "PingFang.ttc",
    "Hiragino Sans GB.ttc",
    "STHeiti Medium.ttc",
    "STHeiti Light.ttc",
)
# Try full motion at 800 px first, then reduce palette, sampling and width.
ENCODINGS = (
    (800, 128, 1), (800, 64, 1), (800, 48, 2),
    (720, 48, 2), (640, 32, 3), (560, 32, 4),
)
SHOWCASE_GROUPS = (
    ("曲线与面", (("offset", "Offset"), ("fillet", "Fillet"), ("trim", "Trim"),
               ("divide", "Divide"), ("join", "Join"), ("project", "Project"))),
    ("拉伸", (("hero", "ExtrudeCrv"), ("extrudesrf", "ExtrudeSrf"))),
    ("对齐与包围盒", (("setpt", "SetPt"), ("boundingbox", "BoundingBox"))),
    ("测量", (("length", "Length"), ("area", "Area"))),
    ("布尔", (("union", "BooleanUnion"), ("hero", "BooleanDifference"),
             ("intersection", "BooleanIntersection"), ("cutters", "显示/隐藏切割体"),
             ("cutters", "选择切割体"))),
)


def find_font():
    for name in CAPTION_FONTS:
        for directory in (FONT_DIR, FONT_DIR / "Supplemental"):
            path = directory / name
            if path.is_file():
                try:
                    ImageFont.truetype(str(path), 24)
                    return path
                except OSError:
                    continue
    raise OSError("未找到能加载的 macOS 中文字体（PingFang、Hiragino Sans GB、STHeiti）。")


def list_frames(directory, entry):
    frames = entry["frames"]
    if not frames or len(frames) != entry["frame_count"]:
        raise ValueError("报告中的帧数不匹配")
    minimum = STEP_HOLD_MS if len(frames) <= 3 else 0
    result = []
    for index, frame in enumerate(frames, start=1):
        filename = f"{index:04d}.png"
        duration = frame["duration_ms"]
        labels = (frame["command"], frame["subtitle"])
        if frame["file"] != filename or not all(isinstance(label, str) and label.strip() for label in labels):
            raise ValueError(f"第 {index} 帧的编号或字幕无效")
        if not isinstance(duration, int) or not 10 <= duration <= 60_000 or duration % 10:
            raise ValueError(f"第 {index} 帧的时长须为 10 毫秒的整数倍")
        result.append((directory / filename, labels, max(duration, minimum)))
    path, labels, duration = result[-1]
    result[-1] = (path, labels, max(duration, END_HOLD_MS))
    return result


def showcase_frames(directory, demos):
    sections = [(group, name, command) for group, items in SHOWCASE_GROUPS for name, command in items]
    sources = {}
    problems = []
    for name in dict.fromkeys(name for _, name, _ in sections):
        try:
            entry = demos.get(name)
            if entry is None:
                raise ValueError("报告中没有出帧记录")
            if entry["status"] != "ok":
                message = (entry.get("error") or {}).get("message", "未完成出帧")
                raise ValueError(f"{entry['status']}，{message}")
            frames = list_frames(directory / name, entry)
            missing = [path.name for path, _, _ in frames if not path.is_file()]
            if missing:
                raise ValueError("缺少 " + ", ".join(missing))
            sources[name] = frames
        except (OSError, ValueError, KeyError, TypeError) as exc:
            problems.append(f"{name}：{exc}")

    total = len(sections)
    timeline = [(None, ("Ben 工具箱", f"{total} 个 Rhino 式命令 for SketchUp"), END_HOLD_MS)]
    for index, (group, name, command) in enumerate(sections, start=1):
        if name not in sources:
            continue
        source = sources[name]
        segment = [frame for frame in source if frame[1][0] == command]
        if len(segment) < 2:
            problems.append(f"{name}：{command} 缺少输入或结果帧")
            continue
        if command == "ExtrudeCrv":
            # The last offset frame is the closed wall profile used by the extrusion.
            outlines = [frame for frame in source if frame[1][0] == "Offset"]
            if not outlines:
                problems.append(f"{name}：ExtrudeCrv 缺少闭合轮廓帧")
                continue
            segment.insert(0, (outlines[-1][0], (command, "以闭合的墙轮廓为输入"), SHOWCASE_STEP_MAX_MS))
        for step, (path, (_, subtitle), duration) in enumerate(segment, start=1):
            duration = SHOWCASE_RESULT_MS if step == len(segment) else min(duration, SHOWCASE_STEP_MAX_MS)
            timeline.append((path, (f"{group} · {command}", subtitle, f"{index}/{total}"), duration))

    if problems:
        raise ValueError("总览缺少可用的演示帧：\n  " + "\n  ".join(problems))
    return timeline


def sample_frames(frames, stride):
    selected = []
    for index, (path, labels, duration) in enumerate(frames):
        # Keep the first frame of each caption, all held steps, and the final result.
        if index % stride == 0 or duration > 100 or labels != selected[-1][1]:
            selected.append((path, labels, duration))
        else:
            prev_path, prev_labels, prev_duration = selected[-1]
            selected[-1] = (prev_path, prev_labels, prev_duration + duration)
    return selected


def read_view(path, width, native_size):
    with Image.open(path) as source:
        if source.format != "PNG" or source.size != native_size:
            raise ValueError(f"PNG 尺寸与报告不符（应为 {native_size[0]}×{native_size[1]}）: {path}")
        height = round(source.height * width / source.width)
        return source.convert("RGB").resize((width, height), Image.Resampling.LANCZOS)


def global_palette(frames, colors):
    # Reserve the bar, separator, and both text ramps at the start of the palette.
    reserved = [BAR_COLOR, RULE_COLOR]
    for color in (COMMAND_COLOR, SUBTITLE_COLOR):
        for level in range(1, GLYPH_STEPS + 1):
            reserved.append(tuple(round(bg + (ink - bg) * level / GLYPH_STEPS)
                                  for bg, ink in zip(BAR_COLOR, color)))
    # Thumbnail sampling can miss the darkest pixels in narrow strokes.
    reserved.extend(STROKE_COLORS)
    columns = 6
    thumb_width, thumb_height = 120, 86
    rows = (len(frames) + columns - 1) // columns
    sheet = Image.new("RGB", (columns * thumb_width, rows * thumb_height), "white")
    for index, frame in enumerate(frames):
        thumbnail = frame.resize((thumb_width, thumb_height), Image.Resampling.BOX)
        sheet.paste(thumbnail, (index % columns * thumb_width, index // columns * thumb_height))
    view_colors = colors - len(reserved)
    sampled = sheet.quantize(colors=view_colors, method=Image.Quantize.MEDIANCUT)
    entries = [value for color in reserved for value in color] + sampled.getpalette()[:3 * view_colors]
    palette = Image.new("P", (1, 1))
    palette.putpalette(entries)
    return palette


def draw_caption_text(canvas, label, font, point, ramp, anchor):
    # Write palette indices directly from the glyph's antialias mask.
    mask = Image.new("L", canvas.size)
    ImageDraw.Draw(mask).text(point, label, font=font, fill=255, anchor=anchor)
    levels = [round(alpha * GLYPH_STEPS / 255) for alpha in range(256)]
    pixels = mask.point([ramp + level if level else 0 for level in levels])
    ink = Image.frombytes("P", canvas.size, pixels.tobytes())
    ink.putpalette(canvas.getpalette())
    canvas.paste(ink, (0, 0), mask.point([255 if level else 0 for level in levels]))


def caption_frame(view, labels, fonts):
    width, height = view.size
    scale = width / 800
    bar_height = round(76 * scale)
    margin = round(26 * scale)
    palette = view.getpalette()
    bar = Image.new("P", (width, bar_height), 0)
    bar.putpalette(palette)
    ImageDraw.Draw(bar).rectangle((0, 0, width - 1, max(1, round(scale))), fill=1)

    right_space = 0
    if len(labels) == 3:
        progress = labels[2]
        draw_caption_text(bar, progress, fonts[0], (width - margin, round(21 * scale)), 1, "rm")
        right_space = fonts[0].getlength(progress) + margin
    for index, (label, font, y) in enumerate(zip(labels, fonts, (21, 51))):
        available = width - 2 * margin - (right_space if index == 0 else 0)
        if font.getlength(label) > available:
            raise ValueError(f"字幕超出字幕条宽度: {label}")
        ramp = 1 + index * GLYPH_STEPS
        draw_caption_text(bar, label, font, (margin, round(y * scale)), ramp, "lm")

    frame = Image.new("P", (width, height + bar_height))
    frame.putpalette(palette)
    frame.paste(view, (0, 0))
    frame.paste(bar, (0, height))
    return frame


def title_frame(width, native_size, palette, labels, font_path):
    height = round(native_size[1] * width / native_size[0]) + 76
    frame = Image.new("P", (width, height), 0)
    frame.putpalette(palette.getpalette())
    title, subtitle = (ImageFont.truetype(str(font_path), size) for size in (54, 29))
    draw_caption_text(frame, labels[0], title, (width // 2, height // 2 - 37), 1, "mm")
    draw_caption_text(frame, labels[1], subtitle, (width // 2, height // 2 + 30), 1 + GLYPH_STEPS, "mm")
    return frame


def encode(frames, native_size, font_path, width, colors, stride):
    sampled = sample_frames(frames, stride)
    fonts = tuple(ImageFont.truetype(str(font_path), round(size * width / 800)) for size in (21, 24))
    images = [read_view(path, width, native_size) if path is not None else None for path, _, _ in sampled]
    palette = global_palette([image for image in images if image is not None], colors)
    indexed, durations = [], []
    previous = None
    for image, (_, labels, duration) in zip(images, sampled):
        if image is None:
            frame = title_frame(width, native_size, palette, labels, font_path)
        else:
            view = image.quantize(palette=palette, dither=Image.Dither.NONE)
            frame = caption_frame(view, labels, fonts)
        pixels = frame.tobytes()
        if pixels == previous:
            durations[-1] += duration
        else:
            indexed.append(frame)
            durations.append(duration)
            previous = pixels

    output = io.BytesIO()
    indexed[0].save(output, format="GIF", save_all=True, append_images=indexed[1:],
                    optimize=False, loop=0, duration=durations, disposal=1)
    return output.getvalue(), len(indexed)


def make_one(frames, native_size, font_path, budget):
    for width, colors, stride in ENCODINGS:
        data, count = encode(frames, native_size, font_path, width, colors, stride)
        if len(data) <= budget:
            return data, width, count
    raise ValueError(f"GIF 超过可用的 {budget:,} 字节")


def make_showcase(frames, native_size, font_path, output):
    duration = sum(frame[2] for frame in frames)
    if duration > SHOWCASE_MAX_MS:
        raise ValueError(f"总览时长 {duration / 1000:.2f} 秒，超过 60 秒")

    for colors, stride in ((128, 1), (64, 1), (48, 2), (32, 3), (24, 4)):
        data, count = encode(frames, native_size, font_path, 800, colors, stride)
        if len(data) <= SHOWCASE_LIMIT:
            write_gif(output / "showcase.gif", data)
            print(f"showcase.gif  800 px，{count} 帧，{duration / 1000:.2f} 秒，{len(data):,} 字节")
            return
    raise ValueError(f"800 px 总览 GIF 超过 {SHOWCASE_LIMIT:,} 字节")


def write_gif(destination, data):
    # Replace a prior GIF only after a complete encoding meets the budget.
    with NamedTemporaryFile(dir=destination.parent, prefix=".tbx-", suffix=".tmp", delete=False) as output:
        temp = Path(output.name)
    try:
        temp.write_bytes(data)
        temp.replace(destination)
    finally:
        temp.unlink(missing_ok=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--frames", type=Path, default=Path("/tmp/tbx_demo_frames"), help="result.json 和帧所在目录")
    parser.add_argument("--output", type=Path, default=Path(__file__).resolve().parents[1] / "media", help="GIF 输出目录")
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--only", nargs="+", help="只合成指定的演示目录名")
    mode.add_argument("--showcase", action="store_true", help="合成涵盖 17 个命令的 showcase.gif")
    args = parser.parse_args()

    try:
        report = json.loads((args.frames / "result.json").read_text(encoding="utf-8"))
        demos = report["demos"]
        size = (report["width"], report["height"])
        if report["version"] != 1 or not isinstance(demos, dict) or not all(
            isinstance(value, int) and value > 0 for value in size
        ):
            raise ValueError("不支持的报告格式或帧尺寸")
        if args.showcase:
            frames = showcase_frames(args.frames, demos)
        else:
            names = list(dict.fromkeys(args.only or demos))
            if not names or any(not NAME.fullmatch(name) or name not in demos for name in names):
                raise ValueError("演示目录名无效，或未出现在报告中")
        font_path = find_font()
        args.output.mkdir(exist_ok=True, parents=True)
    except (OSError, ValueError, KeyError, TypeError) as exc:
        parser.exit(1, f"无法读取演示输入：{exc}\n")

    print(f"字幕字体：{font_path}")
    if args.showcase:
        try:
            make_showcase(frames, size, font_path, args.output)
        except (OSError, ValueError, KeyError, TypeError) as exc:
            parser.exit(1, f"无法合成总览：{exc}\n")
        return 0

    failed = False
    ready = []
    for name in names:
        entry = demos[name]
        if entry["status"] == "ok":
            ready.append(name)
        else:
            error = entry.get("error") or {}
            print(f"{name}：跳过 {entry['status']}，{error.get('message', '未完成出帧')}", file=sys.stderr)
            failed = True

    existing = {file.stem: file.stat().st_size for file in args.output.glob("*.gif")}
    for index, name in enumerate(ready):
        remaining = len(ready) - index
        # Prior GIFs still occupy space if an attempted replacement fails.
        free = TOTAL_LIMIT - sum(existing.values())
        budget = min(FRAME_LIMIT, existing.get(name, 0) + free // remaining)
        try:
            if budget <= 0:
                raise ValueError("输出目录中已有 GIF 占满总量预算")
            frames = list_frames(args.frames / name, demos[name])
            data, width, count = make_one(frames, size, font_path, budget)
            write_gif(args.output / f"{name}.gif", data)
            existing[name] = len(data)
            print(f"{name}.gif  {width} px，{count} 帧，{len(data):,} 字节")
        except (OSError, ValueError, KeyError, TypeError) as exc:
            print(f"{name}：{exc}", file=sys.stderr)
            failed = True

    print(f"输出目录 GIF 共 {sum(existing.values()):,} 字节")
    return int(failed)


if __name__ == "__main__":
    sys.exit(main())
