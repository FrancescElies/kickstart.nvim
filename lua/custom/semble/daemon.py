#!/usr/bin/env python3
"""JSON-lines daemon around a warm semble index, for the Neovim integration.

Protocol (one JSON object per line, both directions), versioned by PROTOCOL:

    -> {"id": 1, "proto": 2, "op": "search", "root": "/abs/path", "query": "auth",
        "top_k": 20, "content": "code", "auto_refresh": true}
    -> {"id": 2, "proto": 2, "op": "search", "roots": ["/a", "/b"], "query": "..."}
    -> {"id": 3, "proto": 2, "op": "related", "root": "/abs", "file": "src/a.py", "line": 42}
    -> {"id": 4, "proto": 2, "op": "refresh", "root": "/abs/path", "content": "code"}
    -> {"op": "shutdown"}

    <- {"started": true, "proto": 2, "root": "...", "content": "code"}
    <- {"ready": true, "proto": 2, "root": "...", "ms": 1234}
    <- {"id": 1, "ok": true, "refreshed": false, "results": [
          {"file_path", "abs_path", "root", "start_line", "end_line", "score",
           "content", "language"}]}
    <- {"id": 1, "ok": false, "error": "..."}

Keeping the process alive avoids paying the ~2.4s CLI startup (interpreter +
embedding model) on every query: a warm query takes ~5-10ms. The daemon exits
when stdin reaches EOF or its parent dies, so a killed editor leaves no orphan behind.
"""

from __future__ import annotations

import json
import os
import sys
import threading
import time
import traceback
from pathlib import Path

PROTOCOL = 2
CONTENT_TYPES = ("code", "docs", "config", "all")

_indexes: dict[tuple[str, str], object] = {}
_merged: dict[tuple[tuple[str, ...], str], tuple[object, dict[str, str]]] = {}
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


def watch_parent(interval: float = 2.0) -> None:
    """Exit when the editor dies, even by SIGKILL.

    The main loop stops on stdin EOF, but a forked child of the editor (LSP server,
    picker job, ...) can hold the write end of our stdin pipe open, so EOF never
    arrives and the daemon would linger. Reparenting is the reliable signal.
    """
    original = os.getppid()
    while True:
        time.sleep(interval)
        if os.getppid() != original:
            os._exit(0)


def content_types(content: str):
    from semble import ContentType

    if content == "all":
        return (ContentType.CODE, ContentType.DOCS, ContentType.CONFIG)
    return ContentType(content)


def load_index(root: str, content: str):
    key = (root, content)
    cached = _indexes.get(key)
    if cached is not None:
        return cached

    from semble import SembleIndex

    index = SembleIndex.from_path(root, content=content_types(content))
    _indexes[key] = index
    return index


def load_merged(roots: list[str], content: str):
    """Search several repos as one corpus; result paths are prefixed with the repo name."""
    from semble import SembleIndex

    key = (tuple(roots), content)
    cached = _merged.get(key)
    if cached is not None:
        return cached

    # merge() takes (source path, index) pairs and derives the label from the source
    # basename, so pass the roots, not labels; `merged.sources` maps label -> source.
    pairs = [(root, load_index(root, content)) for root in roots]
    merged = SembleIndex.merge(pairs)
    result = (merged, dict(merged.sources))
    _merged[key] = result
    return result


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
    if now - _last_check.get(key, 0.0) < _CHECK_INTERVAL_S:
        return index, False
    _last_check[key] = now
    if index_is_stale(index, root):
        _indexes.pop(key, None)
        _merged.clear()
        index = load_index(root, content)
        return index, True
    return index, False


def split_path(file_path: str, root: str, sources: dict[str, str] | None):
    """Return (repo root, repo-relative path, absolute path) for a chunk path."""
    if sources:
        label, _, rest = file_path.partition("/")
        if label in sources:
            repo = sources[label]
            return repo, rest, os.path.join(repo, rest)
        # merged indexes expose unprefixed paths only when a repo has no label match
        for repo in sources.values():
            candidate = os.path.join(repo, file_path)
            if os.path.exists(candidate):
                return repo, file_path, candidate
    return root, file_path, os.path.join(root, file_path)


def serialize(results, root: str, sources: dict[str, str] | None = None) -> list[dict]:
    out = []
    for result in results:
        chunk = result.chunk
        repo, rel, absolute = split_path(chunk.file_path, root, sources)
        out.append(
            {
                "file_path": chunk.file_path,
                "abs_path": absolute,
                "root": repo,
                "rel_path": rel,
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
    raw_roots = request.get("roots") or [request.get("root") or os.getcwd()]
    roots = [os.path.realpath(os.path.expanduser(r)) for r in raw_roots]
    root = roots[0]
    content = request.get("content") or "code"
    if content not in CONTENT_TYPES:
        content = "code"

    if op == "refresh":
        for r in roots:
            _indexes.pop((r, content), None)
            _last_check.pop((r, content), None)
            load_index(r, content)
        _merged.clear()
        return {"ok": True, "results": []}

    auto_refresh = request.get("auto_refresh", True)
    top_k = int(request.get("top_k") or 20)

    if len(roots) > 1:
        index, sources = load_merged(roots, content)
        refreshed = False
        if auto_refresh:
            for r in roots:
                key = (r, content)
                now = time.monotonic()
                if now - _last_check.get(key, 0.0) < _CHECK_INTERVAL_S:
                    continue
                _last_check[key] = now
                if index_is_stale(_indexes[(r, content)], r):
                    _indexes.pop(key, None)
                    refreshed = True
            if refreshed:
                _merged.clear()
                index, sources = load_merged(roots, content)
        if op == "search":
            query = (request.get("query") or "").strip()
            if not query:
                return {"ok": True, "results": []}
            return {
                "ok": True,
                "refreshed": refreshed,
                "results": serialize(index.search(query, top_k=top_k), root, sources),
            }
        return {"ok": False, "error": f"unsupported op for several roots: {op!r}"}

    if auto_refresh:
        index, refreshed = fresh_index(root, content)
    else:
        index, refreshed = load_index(root, content), False

    if op == "search":
        query = (request.get("query") or "").strip()
        if not query:
            return {"ok": True, "results": []}
        return {
            "ok": True,
            "refreshed": refreshed,
            "results": serialize(index.search(query, top_k=top_k), root),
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
            "results": serialize(index.find_related(seed, top_k=top_k), root),
        }

    return {"ok": False, "error": f"unknown op: {op!r}"}


def main() -> None:
    threading.Thread(target=watch_parent, name="watch-parent", daemon=True).start()

    root = (
        os.path.realpath(os.path.expanduser(sys.argv[1]))
        if len(sys.argv) > 1 and sys.argv[1]
        else None
    )
    content = sys.argv[2] if len(sys.argv) > 2 else "code"

    # Ack immediately so the client can tell "spawned" from "cannot spawn"; the index
    # build below blocks, and the client shows a progress notification meanwhile.
    if root:
        emit({"started": True, "proto": PROTOCOL, "root": root, "content": content})
        started = time.time()
        try:
            load_index(root, content)
        except Exception as exc:  # noqa: BLE001 - report to the client, keep serving
            log("preload failed: " + repr(exc))
            emit({"ready": False, "proto": PROTOCOL, "root": root, "error": repr(exc)})
        else:
            emit(
                {
                    "ready": True,
                    "proto": PROTOCOL,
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
        proto = request.get("proto")
        if proto is not None and proto != PROTOCOL:
            emit(
                {
                    "id": request_id,
                    "ok": False,
                    "error": f"protocol mismatch: daemon {PROTOCOL}, client {proto} (restart nvim)",
                }
            )
            continue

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
