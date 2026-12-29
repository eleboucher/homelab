#!/usr/bin/env python3
"""POST a rendered commit-watcher digest to the homelab Discord webhook.

A script rather than inline python because Hermes classifies heredoc python as
the dangerous pattern "script execution via heredoc", which `approvals.cron_mode:
deny` blocks in the daily cron run (no user is present to approve). Invoking a
script by path needs no approval. Chunking lives here too so the 2000-char split
is deterministic instead of a model judgement, and so does the check that every link
comes from the feed: commit text is untrusted and models miscopy hashes.
"""

import os
import re
import sys
import time
from pathlib import Path

import httpx

FEED_DIR = Path("/tmp/commit-watcher")
URL_RE = re.compile(r"https?://[^\s()<>\[\]]+")
CONTENT_LIMIT = 2000
FLAGS = 4100  # SUPPRESS_EMBEDS (4) | SUPPRESS_NOTIFICATIONS (4096)
INTER_CHUNK_SLEEP = 0.5  # webhooks allow ~5 requests / 2s


def webhook_url() -> str:
    url = os.environ.get("DISCORD_WEBHOOK", "").strip()
    if not url:
        sys.exit("DISCORD_WEBHOOK env var required")
    return url


def unknown_urls(markdown: str, feed: str) -> list[str]:
    """Links that are neither a commit URL nor a repo listed in the feed."""
    allowed = set(re.findall(r"· (https://github\.com/\S+)$", feed, re.MULTILINE))
    allowed |= {
        f"https://github.com/{repo}"
        for repo in re.findall(r"^## ([\w.-]+/[\w.-]+)$", feed, re.MULTILINE)
    }
    return sorted(set(URL_RE.findall(markdown)) - allowed)


def blocks(markdown: str) -> list[str]:
    """Blank-line separated blocks, header lines glued to the bullets they introduce.

    The rendered post separates a repo's `<emoji> [owner/repo](url)` line from its
    bullets with a blank line, so raw blank-line splitting would let a chunk end on
    a bare repo header. Anything that is not a bullet list is treated as a header
    and carried forward onto the next bullet block; `**New today**` right before a
    repo line rides along the same way.
    """
    out: list[str] = []
    pending = ""
    for block in (b.strip("\n") for b in markdown.strip().split("\n\n")):
        if not block.strip():
            continue
        if not block.startswith("- "):
            pending = f"{pending}\n\n{block}" if pending else block
            continue
        out.append(f"{pending}\n\n{block}" if pending else block)
        pending = ""
    if pending:
        out.append(pending)
    return out


def chunks(markdown: str) -> list[str]:
    """Pack blocks into <= CONTENT_LIMIT pieces without splitting a repo block."""
    result: list[str] = []
    current = ""
    for block in blocks(markdown):
        candidate = f"{current}\n\n{block}" if current else block
        if len(candidate) <= CONTENT_LIMIT:
            current = candidate
            continue
        if current:
            result.append(current)
            current = ""
        if len(block) > CONTENT_LIMIT:
            # No block boundary to split on — slice so the post still goes out.
            result.extend(
                block[i : i + CONTENT_LIMIT] for i in range(0, len(block), CONTENT_LIMIT)
            )
        else:
            current = block
    if current:
        result.append(current)
    return result


def _retry_after(response: httpx.Response) -> float:
    header = response.headers.get("retry-after")
    if header:
        try:
            return float(header)
        except ValueError:
            pass
    try:
        return float(response.json().get("retry_after", 1))
    except Exception:
        return 1.0


def post(client: httpx.Client, url: str, content: str) -> None:
    for _ in range(5):
        try:
            r = client.post(url, json={"content": content, "flags": FLAGS}, timeout=30)
        except httpx.HTTPError as e:
            sys.exit(f"Discord request failed: {type(e).__name__}")
        if r.status_code == 429:
            wait = min(_retry_after(r) + 0.5, 30)
            print(f"  rate-limited: retry in {wait}s", file=sys.stderr)
            time.sleep(wait)
            continue
        if r.is_error:
            # raise_for_status() would print the webhook URL, which is the credential.
            sys.exit(f"Discord returned HTTP {r.status_code}")
        return
    sys.exit("Discord rate-limited after 5 attempts")


def main() -> None:
    if len(sys.argv) != 2:
        sys.exit("usage: post_discord.py <rendered-markdown-file>")
    markdown = Path(sys.argv[1]).read_text(encoding="utf-8")
    if not markdown.strip():
        sys.exit(f"{sys.argv[1]} is empty — nothing to post")

    feeds = sorted(FEED_DIR.glob("feed-*.md"))
    if not feeds:
        sys.exit(f"no feed in {FEED_DIR}: run fetch_k8s_repos.py first")
    unknown = unknown_urls(markdown, feeds[-1].read_text(encoding="utf-8"))
    if unknown:
        sys.exit("nothing posted, links not in the feed:\n" + "\n".join(unknown))

    parts = chunks(markdown)
    url = webhook_url()
    with httpx.Client() as client:
        for i, part in enumerate(parts, 1):
            post(client, url, part)
            print(f"posted chunk {i}/{len(parts)} ({len(part)} chars)", file=sys.stderr)
            if i < len(parts):
                time.sleep(INTER_CHUNK_SLEEP)


if __name__ == "__main__":
    main()
