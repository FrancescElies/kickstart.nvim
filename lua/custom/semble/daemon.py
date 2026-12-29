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

CONTENT_TYPES = ("code", "docs", "config", "all")

_indexes: dict[tuple[str, str], object] = {}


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
        load_index(root, content)
        return {"ok": True, "results": []}

    index = load_index(root, content)
    top_k = int(request.get("top_k") or 20)

    if op == "search":
        query = (request.get("query") or "").strip()
        if not query:
            return {"ok": True, "results": []}
        return {"ok": True, "results": serialize(index.search(query, top_k=top_k))}

    if op == "related":
        seed = seed_chunk(
            index, root, request.get("file") or "", int(request.get("line") or 1)
        )
        if seed is None:
            return {"ok": False, "error": "nothing to use as a seed at that location"}
        return {"ok": True, "results": serialize(index.find_related(seed, top_k=top_k))}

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
