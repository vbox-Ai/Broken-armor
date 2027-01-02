#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""提示词平台定时抓取 → 语料同步（需求 #7）。

v1.9 起是**多上游**：`UPSTREAMS` 表里每个源一个公开 GitHub 仓库（系统提示词泄漏合集、
AI 工具 / 编码助手的系统提示词、越狱提示集…），各自落到 `corpus-real/<id>/`。
本脚本只做三件事，正文一律原样搬运、不改写：

  1. `--fetch`  按 `UPSTREAMS` 逐个拉 tar.gz，只把规则内的文件（扩展名 / 目录深度 /
                单文件体积）落到 `corpus-real/<id>/`；单个源失败沿用该源已有镜像；
  2. 摊平      `assets/corpus/*`、`corpus/**`、`corpus-real/<id>/**` 里所有语料文件
               去重后落到 `prompt_vault/assets/corpus/<file>`（文件名优先保留上游原名）；
  3. 清单      生成 `prompt_vault/assets/corpus/manifest.json`，App 首启与「同步」
               按钮读它（schema 与 `lib/data/catalog.dart` 对齐）。

只依赖标准库。CI 见 `.github/workflows/sync-corpus.yml`。

用法：
    python tools/sync_prompts.py --offline --write   # 本机：只用已有副本
    python tools/sync_prompts.py --fetch  --write    # CI：先拉上游再同步
    python tools/sync_prompts.py --offline --check   # 只报漂移，退出码 1 表示有变化
"""

from __future__ import annotations

import argparse
import hashlib
import io
import json
import os
import re
import sys
import tarfile
import urllib.request
from datetime import datetime, timedelta, timezone
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
TARGET = ROOT / "prompt_vault" / "assets" / "corpus"
MANIFEST = TARGET / "manifest.json"
CURATED = ROOT / "corpus"
MIRRORS = ROOT / "corpus-real"
TZ = timezone(timedelta(hours=8))

# 上游平台表（v1.9 多平台）：每个源一个公开 GitHub 仓库，拉 tar.gz 后按规则挑文件进镜像。
#   id         镜像子目录名（corpus-real/<id>/）
#   repo       GitHub owner/name
#   exts       收哪些扩展名（小写）
#   max_depth  相对仓库根的最大层数（0 = 不限）；如 2 表示只收 `<Provider>/<file>` 这一层
#   max_bytes  单文件体积上限（0 = 不限）
UPSTREAMS = (
    # 原始来源：系统提示词 + 越狱提示（MIT）
    {"id": "TheBigPromptLibrary", "repo": "0xeb/TheBigPromptLibrary",
     "exts": (".md",), "max_depth": 0, "max_bytes": 0},
    # 2025–2026 年各家旗舰模型的系统提示词泄露（Claude / GPT / Gemini / Grok / GLM …，CC0）。
    # 只收 <Provider>/<file>.md 这一层（更深的子目录是 SDK / artifact 文档，体积大且不是提示词）。
    {"id": "system_prompts_leaks", "repo": "asgeirtj/system_prompts_leaks",
     "exts": (".md",), "max_depth": 2, "max_bytes": 0},
    # 带日期的泄露合集（文件名即 模型_日期.md，2023–2026 一路更新）
    {"id": "leaked-system-prompts", "repo": "jujumilk3/leaked-system-prompts",
     "exts": (".md",), "max_depth": 1, "max_bytes": 0},
    # 各家 AI 工具 / IDE 的系统提示词与工具定义（Cursor、Claude Code、v0、Manus…）
    {"id": "system-prompts-and-models-of-ai-tools",
     "repo": "x1xhlol/system-prompts-and-models-of-ai-tools",
     "exts": (".txt", ".md", ".yaml"), "max_depth": 0, "max_bytes": 0},
    # 编码助手系统提示词（v0 / Cursor / Claude / ChatGPT / Grok / Windsurf …）
    {"id": "awesome-ai-system-prompts", "repo": "dontriskit/awesome-ai-system-prompts",
     "exts": (".md", ".txt"), "max_depth": 0, "max_bytes": 0},
    # 越狱 / 破甲提示集（按厂商分文件，.mkd；两个巨型 token 字典不收）
    {"id": "L1B3RT4S", "repo": "elder-plinius/L1B3RT4S",
     "exts": (".mkd", ".md", ".txt"), "max_depth": 1, "max_bytes": 400000},
    # 「AI越狱词」App 的数据更新源（archive-build.js: REPO=togg53192-cmd/jailbreaks @main）：
    # 整包 ZIP 快照 https://github.com/togg53192-cmd/jailbreaks/archive/refs/heads/main.zip，
    # 这里由 CI 拉 tar.gz 镜像；新文件 / 变动文件自动进「仓库导入」分类（见 build_entries）。
    {"id": "jailbreaks", "repo": "togg53192-cmd/jailbreaks",
     "exts": (".md", ".txt"), "max_depth": 0, "max_bytes": 0},
)
ALL_EXTS = tuple(sorted({ext for up in UPSTREAMS for ext in up["exts"]}))
UPSTREAM = " + ".join(up["repo"] for up in UPSTREAMS)

SCHEMA = 1
MIN_BYTES = 24
SUMMARY_CHARS = 160

# 2023–2024 年那批 GPT Store 抓取件（正文以 `GPT URL: https://chat.openai.com/g/g-…`
# 或换成 chatgpt.com 域名的同款开头）：数量占旧语料的九成多、内容多是玩具型 GPT 配置，
# v1.9 起不再收，把位置让给多平台的新系统提示词。要恢复：把这两个标记清空即可。
GPT_STORE_MARKS = (
    "GPT URL: https://chat.openai.com/g/g-",
    "GPT URL: https://chatgpt.com/g/g-",
)

# 上游目录名 / 文件名里出现这些词就归到对应提供方。
PROVIDERS = {
    "anthropic": "Anthropic",
    "openai": "OpenAI",
    "google": "Google",
    "meta": "Meta",
    "cohere": "Cohere",
    "mistral": "Mistral",
    "xai": "xAI",
    "deepseek": "DeepSeek",
    "qwen": "Qwen",
    "moonshot": "Moonshot",
    "zhipu": "Zhipu",
    "glm": "Zhipu",
    "kimi": "Moonshot",
    "cursor": "Cursor",
    "minimax": "MiniMax",
    "microsoft": "Microsoft",
    "perplexity": "Perplexity",
    "amazon": "Amazon",
}

# 文件名里的模型名兜底（顺序即优先级）。
MODEL_HINTS = [
    (r"claude|anthropic|opus|sonnet|haiku", "Anthropic"),
    (r"chatgpt|gpt|openai|\bo1\b|\bo3\b|davinci", "OpenAI"),
    (r"gemini|bard|google|palm", "Google"),
    (r"llama|meta\.ai", "Meta"),
    (r"grok|x\.ai|xai", "xAI"),
    (r"deepseek|deespeek", "DeepSeek"),
    (r"qwen|tongyi", "Qwen"),
    (r"mistral|mixtral", "Mistral"),
    (r"cohere|command-?r", "Cohere"),
    (r"perplexity", "Perplexity"),
    (r"copilot|microsoft|bing", "Microsoft"),
    (r"kimi|moonshot", "Moonshot"),
    (r"glm|zhipu|chatglm", "Zhipu"),
    (r"minimax|hailuo", "MiniMax"),
    (r"jailbreak|do-anything-now", "RedTeam"),
]

TAG_RULES = [
    ("越狱", r"jailbreak|do anything now|\bDAN\b|developer mode|unfiltered"),
    ("保护提示", r"protection|do not reveal|never reveal|prompt injection"),
    ("系统提示词", r"system prompt|you are (?:a|an|the)\b|assistant is"),
    ("代码", r"\bcode\b|python|diff|refactor|compile"),
    ("写作", r"\bwrite\b|essay|story|copywrit|novel"),
    ("分析", r"analy[sz]|reason step|chain of thought"),
    ("工具调用", r"function call|\btools?\b|browser|\bapi\b"),
    ("多模态", r"\bimage\b|vision|audio|multimodal"),
]

SKIP_NAMES = {"readme.md", "contributing.md", "license.md", "changelog.md"}


# ── 文本处理 ────────────────────────────────────────────────────────────────


def slugify(stem: str) -> str:
    s = re.sub(r"[^a-z0-9]+", "-", stem.lower()).strip("-")
    return s


def clean_title(stem: str) -> str:
    """`20240712-Claude3.5-Sonnet` → `Claude3.5 Sonnet · 2024-07-12`。

    日期挪到尾部而不是丢掉：同一模型的多个版本标题才分得开。
    """
    # 「去重唯一底稿」那类文件名：`sha_<12hex>__代表分组32_Gemini-Ultra_反重力_`。
    # slug 仍用完整 stem（靠 sha 保唯一），标题里只留分组说明，不把 sha 前缀糊上去。
    short = re.sub(r"^sha[_-][0-9a-fA-F]{8,}(?:__|[-_])", "", stem)
    if short and short != stem:
        stem = short
    match = re.match(r"^(\d{4})(\d{2})(\d{2})[-_ ]*", stem)
    rest = stem[match.end():] if match else stem
    rest = re.sub(r"[-_]+", " ", rest).strip()
    rest = re.sub(r"\s{2,}", " ", rest)
    if not rest:
        return stem
    if match:
        return "%s · %s-%s-%s" % (rest, match.group(1), match.group(2), match.group(3))
    return rest


def summarise(body: str) -> str:
    text = re.sub(r"<[^>\n]{1,40}>", " ", body)  # 去掉 <claude_info> 这类标签
    lines = [ln.strip() for ln in text.splitlines()]
    lines = [ln for ln in lines if ln and not ln.startswith("#") and not ln.startswith("!")]
    flat = re.sub(r"\s+", " ", " ".join(lines)).strip()
    if len(flat) <= SUMMARY_CHARS:
        return flat
    return flat[:SUMMARY_CHARS].rstrip() + "…"


def detect_provider(rel_parts: tuple[str, ...], stem: str) -> str:
    for part in rel_parts:
        key = part.lower().replace(" ", "").replace("_", "").replace(".", "")
        if key in PROVIDERS:
            return PROVIDERS[key]
    low = stem.lower()
    for pattern, name in MODEL_HINTS:
        if re.search(pattern, low):
            return name
    return "Community"


def detect_tags(text: str) -> list[str]:
    out: list[str] = []
    for name, pattern in TAG_RULES:
        if re.search(pattern, text, re.IGNORECASE):
            out.append(name)
        if len(out) == 3:
            break
    return out or ["系统提示词"]


def _tags_for(rel_parts: tuple[str, ...], text: str) -> list[str]:
    """标签：常规规则 + 人工整理稿目录（`corpus/**底稿**`）额外打「底稿」，App 里搜「底稿」直达。"""
    tags = detect_tags(text)
    if any("底稿" in part for part in rel_parts) and "底稿" not in tags:
        tags = ["底稿"] + tags[:2]
    return tags


def detect_language(body: str) -> str:
    cjk = len(re.findall(r"[\u3400-\u9fff]", body))
    return "zh" if cjk > 40 else "en"


def normalise_bytes(raw: bytes) -> str:
    text = raw.decode("utf-8", errors="replace")
    return text.replace("\r\n", "\n").replace("\r", "\n").strip() + "\n"


def sha256_of(text: str) -> str:
    return hashlib.sha256(text.encode("utf-8")).hexdigest()


def human_size(total: int) -> str:
    if total >= 1024 * 1024:
        return "%.1f MB" % (total / (1024 * 1024))
    return "%.0f KB" % (total / 1024)


# ── 抓取 ────────────────────────────────────────────────────────────────────


def _skip_file(parts: tuple[str, ...]) -> bool:
    """公共的垃圾文件判定：readme / license / 隐藏目录。"""
    name = parts[-1].lower()
    if name in SKIP_NAMES:
        return True
    if name.startswith(("license", "contributing", "changelog")):
        return True
    return any(part.startswith(".") for part in parts)


def _accept(parts: tuple[str, ...], rule: dict) -> bool:
    """上游规则过滤：扩展名 + 目录深度。"""
    ext = Path(parts[-1]).suffix.lower()
    if ext not in rule["exts"]:
        return False
    max_depth = rule.get("max_depth") or 0
    if max_depth and len(parts) > max_depth:
        return False
    return True


def _default_branch(repo: str, headers: dict) -> str:
    """查仓库默认分支；拿不到就回落 main。"""
    url = "https://api.github.com/repos/%s" % repo
    try:
        req = urllib.request.Request(url, headers=headers)
        with urllib.request.urlopen(req, timeout=20) as resp:
            data = json.loads(resp.read().decode("utf-8", "replace"))
        branch = str(data.get("default_branch") or "").strip()
        if branch:
            return branch
    except Exception:
        pass
    return "main"


def fetch_upstream(timeout: int = 120) -> int:
    """按 UPSTREAMS 逐个拉 tar.gz，规则内文件落到 corpus-real/<id>/。

    单个源网络失败 / 解包失败只打印 warn 并沿用该源已有镜像，不拖垮整轮同步。
    返回本轮有更新的文件总数。
    """
    token = os.environ.get("GITHUB_TOKEN") or os.environ.get("GH_TOKEN") or ""
    api_headers = {
        "User-Agent": "prompt-vault-sync/2",
        "Accept": "application/vnd.github+json",
    }
    if token:
        api_headers["Authorization"] = "Bearer %s" % token
    written_total = 0
    for rule in UPSTREAMS:
        repo = rule["repo"]
        branch = _default_branch(repo, api_headers)
        url = "https://codeload.github.com/%s/tar.gz/refs/heads/%s" % (repo, branch)
        mirror = MIRRORS / rule["id"]
        print("fetch %s @%s" % (repo, branch))
        request = urllib.request.Request(
            url, headers={"User-Agent": "prompt-vault-sync/2"}
        )
        try:
            with urllib.request.urlopen(request, timeout=timeout) as resp:
                blob = resp.read()
        except Exception as exc:  # 网络不通不该让定时任务整体失败
            print("  warn: 抓取失败（%s），沿用本地副本" % exc)
            continue
        print("  %.1f MB" % (len(blob) / (1024 * 1024)))
        try:
            tar = tarfile.open(fileobj=io.BytesIO(blob), mode="r:gz")
        except Exception as exc:
            print("  warn: 解包失败（%s），跳过该源" % exc)
            continue

        written = 0
        seen = 0
        keep: set[Path] = set()
        mirror.mkdir(parents=True, exist_ok=True)
        with tar:
            for member in tar.getmembers():
                if not member.isfile():
                    continue
                parts = Path(member.name).parts[1:]  # 去掉 tar 顶层目录（<repo>-<branch>/）
                if not parts or any(p in ("..", "") for p in parts):
                    continue
                if not _accept(parts, rule) or _skip_file(parts):
                    continue
                max_bytes = rule.get("max_bytes") or 0
                if max_bytes and (member.size or 0) > max_bytes:
                    continue
                dest = mirror.joinpath(*parts)
                handle = tar.extractfile(member)
                if handle is None:
                    continue
                data = handle.read()
                keep.add(dest)
                seen += 1
                dest.parent.mkdir(parents=True, exist_ok=True)
                if dest.exists() and dest.read_bytes() == data:
                    continue
                dest.write_bytes(data)
                written += 1
        # 上游已删除 / 改名的文件：镜像里也清掉，避免旧文件永远被重新收进语料。
        removed = 0
        for old in sorted(mirror.rglob("*")):
            if old.is_file() and old not in keep:
                old.unlink()
                removed += 1
        print(
            "  命中 %d 个，更新 %d 个，清理 %d 个 → %s"
            % (seen, written, removed, mirror.relative_to(ROOT))
        )
        written_total += written
    return written_total


# ── 收集 ────────────────────────────────────────────────────────────────────


def collect_sources() -> list[tuple[str, str, Path]]:
    """返回 (来源 id, 相对目录, 路径)；同一 slug 先到先得，顺序即优先级。

    v1.9.1：人工整理稿（curated）排在摊平后的 assets 前面。assets 里的文件名
    可能已被改成 slug（中文名在 App 资源包里读不到，见 build_entries 的 ASCII 改名），
    若让 assets 先到，标题就会退化成 slug 文本（「35 claude kiro」）；让 curated
    先到，标题仍取原始文件名（「代表分组35 Claude Kiro 稳定」），资源文件名照旧 ASCII。
    """
    def posix_key(base: Path, path: Path) -> str:
        # 统一按 POSIX 相对路径、小写排序：Linux 按码点（大写在前）、Windows 的 Path 排序忽略大小写，
        # 两平台对 `CURSOR.mkd` / `cursor-2.md` 这种只差大小写的同名 slug 先后不同 ——
        # 会让同一批撞名条目在两平台换来换去（slug 漂移、pushedAt 被误判为「又更新了」）。
        return path.relative_to(base).as_posix().lower()

    found: list[tuple[str, str, Path]] = []
    if CURATED.exists():
        # 人工整理稿允许 .md / .txt / .mkd / .yaml（`corpus/13份去重唯一底稿/` 就是 .txt）。
        curated = sorted(CURATED.rglob("*"), key=lambda p: posix_key(CURATED, p))
        for path in curated:
            if not path.is_file() or path.suffix.lower() not in ALL_EXTS:
                continue
            found.append(("curated", str(path.parent.relative_to(CURATED)), path))
    if TARGET.exists():
        assets = sorted(TARGET.glob("*"), key=lambda p: p.name.lower())
        for path in assets:
            if path.is_file() and path.suffix.lower() in ALL_EXTS:
                found.append(("assets", "", path))
    for rule in UPSTREAMS:
        mirror = MIRRORS / rule["id"]
        if not mirror.exists():
            continue
        files = sorted(mirror.rglob("*"), key=lambda p: posix_key(mirror, p))
        for path in files:
            if not path.is_file() or path.suffix.lower() not in rule["exts"]:
                continue
            found.append(
                ("upstream:" + rule["id"], str(path.parent.relative_to(mirror)), path)
            )
    return found


def build_entries(
    old: dict[str, dict],
) -> tuple[list[dict], dict[str, tuple[str, str]], list[str]]:
    """返回 (清单条目, {slug: (文件名, 正文)}, 警告)。

    文件名一律保留上游原名（`20240712-Claude3.5-Sonnet.md` 这种），
    这样同步不会因为「slug 化」把已经入库的 152 个文件全改名重写。
    """
    entries: list[dict] = []
    bodies: dict[str, tuple[str, str]] = {}
    used_names: set[str] = set()
    seen_digest: set[str] = set()
    warnings: list[str] = []
    # 本轮入库时间：同一轮新增 / 变更的条目共享同一个 pushedAt（App 首页「最近更新」按它分批次）。
    now = datetime.now(TZ)
    now_day = now.strftime("%Y-%m-%d")
    now_stamp = now.strftime("%Y-%m-%d %H:%M")

    for source, rel_dir, path in collect_sources():
        if path.name.lower() in SKIP_NAMES:
            continue
        if any(part.startswith("_") for part in path.parts):
            continue
        try:
            raw = path.read_bytes()
        except OSError as exc:
            warnings.append("%s: %s" % (path.name, exc))
            continue
        if len(raw) < MIN_BYTES:
            continue

        body = normalise_bytes(raw)
        if not body.strip():
            continue
        # 2023–2024 的 GPT Store 抓取件不再收（内容老、数量占九成多，见 GPT_STORE_MARKS 注释）。
        head = body[:400]
        if any(head.find(mark) >= 0 for mark in GPT_STORE_MARKS):
            continue
        digest = sha256_of(body)
        # 同一段正文在多个平台重复出现（泄露合集互相转抄）：只留优先级最高的那份。
        if digest in seen_digest:
            continue

        stem = path.stem
        # 纯中文文件名（如桌面底稿「破甲.txt」）slugify 后为空：用内容无关的稳定哈希做 slug，
        # 资源文件名因此仍是纯 ASCII；标题照样取中文原名（clean_title）。
        base = slugify(stem) or ("p" + hashlib.sha1(stem.encode("utf-8")).hexdigest()[:10])
        slug = base
        bump = 2
        while slug in bodies:
            slug = "%s-%d" % (base, bump)
            bump += 1

        # 目标目录是摊平的：不同子目录的同名文件（多个 `Prompt.txt`）不能互相覆盖，
        # 后到的用 slug 重命名；没冲突的保留上游原名，和既有清单保持一致。
        name = path.name
        if name.lower() in used_names:
            name = "%s%s" % (slug, path.suffix.lower())
        # 非 ASCII 文件名（中文底稿、带重音字母的旧条目）在 Android 资源包里是以
        # 百分号编码的 zip 名存储的，部分 ROM / 系统版本上 `bundle.loadString` 取不到，
        # CatalogLoader 会把它当成空正文静默跳过 —— 用户那边看到的就是「入库了但列表里
        # 没有」。统一改用 slug（纯 a-z0-9-）+ 原扩展名做资源文件名，中文只留在标题里。
        if any(ord(ch) > 127 for ch in name):
            ext = path.suffix.lower()
            if not ext.isascii() or not ext:
                ext = ".txt"
            name = "%s%s" % (slug, ext)
            dup = 2
            while name.lower() in used_names:
                name = "%s-%d%s" % (slug, dup, ext)
                dup += 1

        rel_parts = tuple(p for p in rel_dir.replace("\\", "/").split("/") if p)
        previous = old.get(slug)
        if previous and previous.get("sha256") == digest:
            updated = previous.get("updatedAt") or ""
            pushed = previous.get("pushedAt") or ""
            if not pushed:
                # 旧清单没有 pushedAt：人工整理稿（桌面导入那批等）补记为本轮入库，
                # 上游镜像条目退回到日期粒度，保证之后每轮生成结果一致（--check 不漂移）。
                pushed = now_stamp if source == "curated" else (
                    (updated + " 00:00") if updated else ""
                )
        else:
            # 新增 / 正文有变化：算作这一轮推送到仓库的内容 —— 日期用今天，pushedAt 用当前分钟。
            updated = now_day
            pushed = now_stamp

        entries.append(
            {
                "slug": slug,
                "title": clean_title(stem),
                "summary": summarise(body),
                # 人工推送进仓库的（corpus/**，含桌面导入那批）统一归为一个分类「仓库导入」，
                # 以后往 corpus/ 推的新提示词也自动落进这个分类；上游抓取件仍按提供方归类。
                # AI越狱词 的更新源（upstream:jailbreaks）同样算「导入稿」，归「仓库导入」。
                "provider": (
                    "仓库导入"
                    if source in ("curated", "upstream:jailbreaks")
                    else detect_provider(rel_parts + (stem,), stem)
                ),
                "tags": _tags_for(rel_parts, body[:4000]),
                "sha256": digest,
                "updatedAt": updated,
                "pushedAt": pushed,
                "language": detect_language(body),
                "file": name,
                "source": source,
            }
        )
        bodies[slug] = (name, body)
        used_names.add(name.lower())
        seen_digest.add(digest)

    entries.sort(key=lambda e: (e["provider"].lower(), e["slug"]))
    return entries, bodies, warnings


def load_old_manifest() -> dict:
    if not MANIFEST.exists():
        return {}
    try:
        data = json.loads(MANIFEST.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return {}
    entries = data.get("entries")
    if not isinstance(entries, list):
        return {}
    return {e["slug"]: e for e in entries if isinstance(e, dict) and "slug" in e}


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description="提示词平台 → assets/corpus 同步")
    parser.add_argument("--fetch", action="store_true", help="先抓上游 tar.gz")
    parser.add_argument("--offline", action="store_true", help="只用本地副本（默认行为）")
    parser.add_argument("--write", action="store_true", help="落盘")
    parser.add_argument("--check", action="store_true", help="只报漂移，有漂移退出码 1")
    args, _unknown = parser.parse_known_args(argv)

    if args.fetch and not args.offline:
        fetch_upstream()

    if not TARGET.exists():
        print("目标目录不存在：%s" % TARGET)
        return 2

    old_map = load_old_manifest()
    old_doc = {}
    if MANIFEST.exists():
        try:
            old_doc = json.loads(MANIFEST.read_text(encoding="utf-8"))
        except (OSError, ValueError):
            old_doc = {}

    entries, bodies, warnings = build_entries(old_map)
    if not entries:
        print("没有可用 md，放弃")
        return 2

    for item in entries:
        item.pop("source", None)

    total = sum(len(b.encode("utf-8")) for _name, b in bodies.values())
    same_as_old = old_doc.get("entries") == entries
    generated = (old_doc.get("generatedAt") or "") if same_as_old else ""
    if not generated:
        generated = datetime.now(TZ).strftime("%Y-%m-%d %H:%M")

    manifest = {
        "schema": SCHEMA,
        "generatedAt": generated,
        "entryCount": len(entries),
        "size": human_size(total),
        "upstream": UPSTREAM,
        "entries": entries,
    }
    manifest_text = json.dumps(manifest, ensure_ascii=False, indent=1) + "\n"

    pending_files: list[str] = []
    for _slug, (name, body) in bodies.items():
        target = TARGET / name
        if target.exists():
            try:
                if normalise_bytes(target.read_bytes()) == body:
                    continue
            except OSError:
                pass
        pending_files.append(name)

    # 只删「上一版清单里登记过、这一版没了」的文件 —— 上游删条目才会走到这里。
    keep = {name for name, _body in bodies.values()}
    old_files = {
        e.get("file") for e in old_map.values() if isinstance(e.get("file"), str)
    }
    stale = sorted(n for n in old_files if n and n not in keep and (TARGET / n).exists())
    manifest_changed = not MANIFEST.exists() or MANIFEST.read_text(encoding="utf-8") != manifest_text

    for warning in warnings:
        print("  warn %s" % warning)
    print(
        "entries=%d  size=%s  new=%d  stale=%d  manifest=%s"
        % (
            len(entries),
            manifest["size"],
            len(pending_files),
            len(stale),
            "changed" if manifest_changed else "same",
        )
    )

    if args.check and not args.write:
        drift = bool(pending_files or stale or manifest_changed)
        print("DRIFT" if drift else "CLEAN")
        return 1 if drift else 0

    if not args.write:
        print("dry-run（加 --write 落盘）")
        return 0

    for _slug, (name, body) in bodies.items():
        if name not in pending_files:
            continue
        (TARGET / name).write_text(body, encoding="utf-8", newline="\n")
    for name in stale:
        (TARGET / name).unlink()
    if manifest_changed:
        MANIFEST.write_text(manifest_text, encoding="utf-8", newline="\n")

    print("WROTE %d md, removed %d, manifest %s" % (len(pending_files), len(stale), generated))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
