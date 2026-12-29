#!/usr/bin/env python3
"""JSON-lines daemon around a warm semble index, for the Neovim integration.

Protocol (one JSON object per line, both directions):

    -> {"id": 1, "op": "search", "root": "/abs/path", "query": "auth flow", "top_k": 20, "content": "code"}
    -> {"id": 2, "op": "related", "root": "/abs/path", "file": "src/a.py", "line": 42, "top_k": 20}
    -> {"id": 3, "op": "refresh", "root": "/abs/path", "content": "code"}
    -> {"op": "shutdown"}

    <- {"ready": true, "root": "...", "ms": 1234}
    <- {"id": 1, "ok": true, "results": [{"file_path", "start_line", "end_line", "score", "content", "language"}]}
    <- {"id": 1, "ok": false, "error": "..."}

Keeping the process alive avoids paying the ~2.4s CLI startup (interpreter +
embedding model) on every query: a warm query takes ~5-10ms.
"""

from __future__ import annotations

import json
import os
import sys
import time
import traceback
from pathlib import Path

CONTENT_TYPES = ("code", "docs", "config", "all")

_indexes: dict[tuple[str, str], object] = {}
# (root, content) -> monotonic time of the last mtime walk. A walk is ~20ms on a small
# repo, so re-checking on every keystroke is wasteful; 1s is well below human latency
# for external edits (git checkout, another agent writing a file).
_last_check: dict[tuple[str, str], float] = {}
_CHECK_INTERVAL_S = float(os.environ.get("SEMBLE_NVIM_CHECK_INTERVAL", "1.0"))


def emit(obj: dict) -> None:
    sys.stdout.write(json.dumps(obj) + "\n")
    sys.stdout.flush()


def log(msg: str) -> None:
    sys.stderr.write("[semble-daemon] " + msg + "\n")
    sys.stderr.flush()


def load_index(root: str, content: str):
    key = (root, content)
    cached = _indexes.get(key)
    if cached is not None:
        return cached

    from semble import ContentType, SembleIndex

    if content == "all":
        types = (ContentType.CODE, ContentType.DOCS, ContentType.CONFIG)
    else:
        types = ContentType(content)

    index = SembleIndex.from_path(root, content=types)
    _indexes[key] = index
    return index


def index_is_stale(index, root: str) -> bool:
    """Cheap mtime walk: catches edits made outside the editor (git checkout, other
    agents). `SembleIndex.from_path` incrementally reindexes from its manifest, so a
    stale index costs ~100-300ms to refresh, not a full index build.

    Returns True whenever the check cannot be trusted, so callers reload the index
    rather than serve results that may be out of date.
    """
    try:
        from semble.index.file_walker import walk_files
        from semble.index.files import FileStatus, get_extensions, get_file_status

        # private, but the only way to see what from_path indexed (mtime + chunk range)
        manifest = getattr(index, "_manifest", None)
        if not manifest:
            return True

        root_path = Path(root)
        seen: set[str] = set()
        for file_path in walk_files(root_path, get_extensions(index.content)):
            stat = file_path.stat()
            if get_file_status(file_path, stat) is not FileStatus.VALID:
                continue
            indexed_path = str(file_path.relative_to(root_path))
            entry = manifest.get(indexed_path)
            if entry is None or entry.mtime_ns != stat.st_mtime_ns:
                return True
            seen.add(indexed_path)
        return seen != set(manifest)
    except Exception:  # noqa: BLE001 - never let the staleness probe break a query
        log(traceback.format_exc())
        return True


def fresh_index(root: str, content: str):
    """Index for `root`, reloaded when files changed behind our back."""
    index = load_index(root, content)
    key = (root, content)
    now = time.monotonic()
    last = _last_check.get(key, 0.0)
    if now - last < _CHECK_INTERVAL_S:
        return index, False
    _last_check[key] = now
    if index_is_stale(index, root):
        _indexes.pop(key, None)
        index = load_index(root, content)
        return index, True
    return index, False


def serialize(results) -> list[dict]:
    out = []
    for result in results:
        chunk = result.chunk
        out.append(
            {
                "file_path": chunk.file_path,
                "start_line": chunk.start_line,
                "end_line": chunk.end_line,
                "score": float(result.score),
                "content": chunk.content,
                "language": chunk.language,
            }
        )
    return out


def resolve_rel(root: str, path: str) -> str:
    path = os.path.expanduser(path)
    if os.path.isabs(path):
        try:
            return os.path.relpath(os.path.realpath(path), os.path.realpath(root))
        except ValueError:
            return path
    return path


def seed_chunk(index, root: str, path: str, line: int):
    """Chunk to use as the `find_related` seed: the indexed chunk at the cursor,
    else the nearest chunk in that file, else a window read from disk."""
    from semble.types import Chunk

    rel = resolve_rel(root, path)
    candidates = [c for c in index.chunks if c.file_path == rel]
    if candidates:
        for chunk in candidates:
            if chunk.start_line <= line <= chunk.end_line:
                return chunk
        candidates.sort(key=lambda c: abs(c.start_line - line))
        return candidates[0]

    full = os.path.join(root, rel)
    try:
        with open(full, encoding="utf-8", errors="ignore") as handle:
            lines = handle.read().splitlines()
    except OSError:
        return None

    start = max(1, line - 20)
    end = min(len(lines) or 1, line + 20)
    content = "\n".join(lines[start - 1 : end])
    if not content.strip():
        return None
    return Chunk(
        content=content, file_path=rel, start_line=start, end_line=end, language=None
    )


def handle(request: dict) -> dict:
    op = request.get("op")
    root = os.path.expanduser(request.get("root") or os.getcwd())
    root = os.path.realpath(root)
    content = request.get("content") or "code"
    if content not in CONTENT_TYPES:
        content = "code"

    if op == "refresh":
        _indexes.pop((root, content), None)
        _last_check.pop((root, content), None)
        load_index(root, content)
        return {"ok": True, "results": []}

    # `auto_refresh=False` skips the mtime walk (used for k tests / very hot loops)
    if request.get("auto_refresh", True):
        index, refreshed = fresh_index(root, content)
    else:
        index, refreshed = load_index(root, content), False
    top_k = int(request.get("top_k") or 20)

    if op == "search":
        query = (request.get("query") or "").strip()
        if not query:
            return {"ok": True, "results": []}
        return {
            "ok": True,
            "refreshed": refreshed,
            "results": serialize(index.search(query, top_k=top_k)),
        }

    if op == "related":
        seed = seed_chunk(
            index, root, request.get("file") or "", int(request.get("line") or 1)
        )
        if seed is None:
            return {"ok": False, "error": "nothing to use as a seed at that location"}
        return {
            "ok": True,
            "refreshed": refreshed,
            "results": serialize(index.find_related(seed, top_k=top_k)),
        }

    return {"ok": False, "error": f"unknown op: {op!r}"}


def main() -> None:
    # Preload the root passed on the command line so the first query is instant.
    if len(sys.argv) > 1 and sys.argv[1]:
        root = os.path.realpath(os.path.expanduser(sys.argv[1]))
        content = sys.argv[2] if len(sys.argv) > 2 else "code"
        started = time.time()
        try:
            load_index(root, content)
        except Exception as exc:  # noqa: BLE001 - report to the client, keep serving
            log("preload failed: " + repr(exc))
            emit({"ready": False, "root": root, "error": repr(exc)})
        else:
            emit(
                {
                    "ready": True,
                    "root": root,
                    "content": content,
                    "ms": int((time.time() - started) * 1000),
                }
            )

    for raw in sys.stdin:
        raw = raw.strip()
        if not raw:
            continue
        try:
            request = json.loads(raw)
        except json.JSONDecodeError as exc:
            emit({"id": None, "ok": False, "error": f"bad json: {exc}"})
            continue

        if request.get("op") == "shutdown":
            break

        request_id = request.get("id")
        try:
            response = handle(request)
        except Exception as exc:  # noqa: BLE001 - never let one request kill the daemon
            log(traceback.format_exc())
            response = {"ok": False, "error": f"{type(exc).__name__}: {exc}"}
        response["id"] = request_id
        emit(response)


if __name__ == "__main__":
    try:
        main()
    except (BrokenPipeError, KeyboardInterrupt):
        pass
