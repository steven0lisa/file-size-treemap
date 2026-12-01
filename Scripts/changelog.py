#!/usr/bin/env python3
"""CHANGELOG.md 维护助手。

子命令：
  promote <version>   把 [Unreleased] 段落归档为 ## [<version>] - <今天>，并更新链接引用
  notes <version>     输出该版本的发布说明（用于 GitHub Release）
  current             输出当前 [Unreleased] 是否为空（空则退出码 3）

约定：遵循 Keep a Changelog，版本标题形如 `## [1.0.0] - 2026-12-01`。
"""

import datetime
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
CHANGELOG = ROOT / "CHANGELOG.md"
REPO_SLUG = "steven0lisa/file-size-treemap"
UNRELEASED = "Unreleased"

HEADING_RE = re.compile(r"^## \[([^\]]+)\](?:[ \t]*-[ \t]*(.+))?[ \t]*$", re.M)
LINK_RE = re.compile(r"^\[([^\]]+)\]:[ \t]*(\S+)[ \t]*$", re.M)


def read_text() -> str:
    return CHANGELOG.read_text(encoding="utf-8")


def sections(text: str):
    """返回 [(name, heading_start, section_end)]，section_end 为下一个标题起点或文末。"""
    heads = list(HEADING_RE.finditer(text))
    out = []
    for i, m in enumerate(heads):
        end = heads[i + 1].start() if i + 1 < len(heads) else len(text)
        out.append((m.group(1), m.start(), end))
    return out


def find_section(text: str, name: str):
    for item in sections(text):
        if item[0] == name:
            return item
    return None


def body_of(text: str, start: int, end: int) -> str:
    """取出标题行之后的正文（不含标题行）。"""
    newline = text.find("\n", start)
    if newline == -1 or newline >= end:
        return ""
    return text[newline + 1:end]


def link_table(text: str) -> dict:
    return {m.group(1): m.group(2) for m in LINK_RE.finditer(text)}


def previous_version(text: str, current: str):
    """按文件出现顺序取 current 之后的下一个版本号。"""
    names = [n for n, _, _ in sections(text) if n != UNRELEASED]
    if current in names:
        idx = names.index(current)
        if idx + 1 < len(names):
            return names[idx + 1]
    return names[0] if names else None


def cmp_url(prev: str, cur: str) -> str:
    if prev:
        return f"https://github.com/{REPO_SLUG}/compare/v{prev}...v{cur}"
    return f"https://github.com/{REPO_SLUG}/releases/tag/v{cur}"


def cmd_promote(version: str) -> int:
    text = read_text()
    sec = find_section(text, UNRELEASED)
    if not sec:
        print("CHANGELOG.md 缺少 '## [Unreleased]' 段落", file=sys.stderr)
        return 2

    _, start, end = sec
    body = body_of(text, start, end)
    if not body.strip():
        print("CHANGELOG.md 的 [Unreleased] 段落为空，请先写入本次变更条目", file=sys.stderr)
        return 3

    if find_section(text, version):
        print(f"CHANGELOG.md 已存在版本 {version}", file=sys.stderr)
        return 4

    today = datetime.date.today().isoformat()
    new_section = f"## [{version}] - {today}\n{body.rstrip()}\n\n"

    # Unreleased 正文清空，新版本段落插在其后
    cleaned = text[:start] + "## [Unreleased]\n\n" + new_section + text[end:]

    # 更新链接引用
    prev = previous_version(text, version)
    links = link_table(cleaned)
    unreleased_url = f"https://github.com/{REPO_SLUG}/compare/v{version}...HEAD"
    new_link = f"[{version}]: {cmp_url(prev, version)}"

    def repl(m):
        if m.group(1) == UNRELEASED:
            return f"[{UNRELEASED}]: {unreleased_url}"
        return m.group(0)

    cleaned = LINK_RE.sub(repl, cleaned)

    # 在 [Unreleased] 链接行后插入本版本链接
    lines = cleaned.splitlines()
    out = []
    inserted = False
    for line in lines:
        out.append(line)
        if not inserted and line.startswith(f"[{UNRELEASED}]:") and version not in links:
            out.append(new_link)
            inserted = True
    cleaned = "\n".join(out) + ("\n" if cleaned.endswith("\n") else "")

    CHANGELOG.write_text(cleaned, encoding="utf-8")
    print(f"CHANGELOG 已归档版本 {version}（{today}）")
    return 0


def cmd_notes(version: str) -> int:
    text = read_text()
    sec = find_section(text, version)
    if not sec:
        print(f"CHANGELOG.md 找不到版本 {version}", file=sys.stderr)
        return 2
    _, start, end = sec
    body = body_of(text, start, end).strip()
    if not body:
        print(f"版本 {version} 的更新说明为空", file=sys.stderr)
        return 3
    print(body)
    return 0


def cmd_current() -> int:
    text = read_text()
    sec = find_section(text, UNRELEASED)
    if not sec:
        print(f"[{UNRELEASED}] 段落缺失", file=sys.stderr)
        return 2
    _, start, end = sec
    if not body_of(text, start, end).strip():
        return 3
    return 0


def main() -> int:
    if len(sys.argv) < 2:
        print(__doc__, file=sys.stderr)
        return 1
    cmd = sys.argv[1]
    if cmd == "promote" and len(sys.argv) == 3:
        return cmd_promote(sys.argv[2])
    if cmd == "notes" and len(sys.argv) == 3:
        return cmd_notes(sys.argv[2])
    if cmd == "current":
        return cmd_current()
    print(f"未知或参数不全的子命令：{cmd}", file=sys.stderr)
    return 1


if __name__ == "__main__":
    sys.exit(main())
