#!/usr/bin/env python3
"""JSON-lines daemon relaying nvim queries to a shared semble MCP server.

Protocol (one JSON object per line, both directions), versioned by PROTOCOL:

    -> {"id": 1, "proto": 3, "op": "search", "root": "/abs/path", "query": "auth",
        "top_k": 20, "content": "code"}
    -> {"id": 2, "proto": 3, "op": "search", "roots": ["/a", "/b"], "query": "..."}
    -> {"id": 3, "proto": 3, "op": "related", "root": "/abs", "file": "src/a.py", "line": 42}
    -> {"op": "shutdown"}

    <- {"started": true, "proto": 3, "root": "...", "content": "code"}
    <- {"ready": true, "proto": 3, "root": "...", "content": "code"}
    <- {"id": 1, "ok": true, "results": [
          {"file_path", "abs_path", "root", "rel_path", "start_line", "end_line",
           "score", "content"}]}
    <- {"id": 1, "ok": false, "error": "..."}

The backend is ONE `semble --http` streamable-HTTP MCP server on localhost that
every agent shares (pi's MCP client points at the same URL), so a single warm
index serves both nvim and other agents. On startup the daemon probes the port
and, if nothing is listening, spawns the server DETACHED (it must survive nvim
exit); a server that is already up is simply connected to. The daemon itself
still exits when its editor dies (stdin EOF / reparenting), leaving the shared
server running for everyone else.

Content mode is a per-query tool parameter and the server indexes each requested
content type on demand, so code/docs/config/all all work. The server revalidates
its own indexes against file mtimes on every query (cooldown: at least 3x the
last build's duration), so external edits are picked up without any client-side
refresh; there is deliberately no `refresh` op anymore. The daemon itself only
needs the stdlib plus the `mcp` SDK (it no longer imports semble): the index
lives in the server process.
"""

from __future__ import annotations

import asyncio
import json
import os
import shutil
import socket
import subprocess
import sys
import threading
import time
import traceback

PROTOCOL = 3
CONTENT_TYPES = ("code", "docs", "config", "all")

# Host/port come from the client (argv); the defaults match pi's mcp.json entry.
HOST = os.environ.get("SEMBLE_NVIM_HOST", "127.0.0.1")
PORT = int(os.environ.get("SEMBLE_NVIM_PORT", "8000"))

CALL_TIMEOUT_S = 300.0  # a first index build on a big repo is slow; nvim caps at 60s
SERVER_START_TIMEOUT_S = 120.0  # a cold `uvx` resolution can take a while

backend: "McpBackend | None" = None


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
    Note this only retires the DAEMON; the shared HTTP server it spawned is
    detached and keeps serving other agents.
    """
    original = os.getppid()
    while True:
        time.sleep(interval)
        if os.getppid() != original:
            os._exit(0)


def port_open(timeout: float = 1.0) -> bool:
    try:
        with socket.create_connection((HOST, PORT), timeout):
            return True
    except OSError:
        return False


def server_argv() -> list[str] | None:
    """Command line that starts the shared HTTP server, preferred first.

    The `mcp` extra is mandatory: `semble --http` imports the MCP SDK itself.
    """
    uvx = shutil.which("uvx")
    if uvx:
        return [uvx, "--from", "semble[mcp]", "semble", "--http", "--port", str(PORT)]
    shim = shutil.which("semble")
    if shim:
        return [shim, "--http", "--port", str(PORT)]
    return None


def ensure_server(timeout: float = SERVER_START_TIMEOUT_S) -> bool:
    """Make sure the shared server is listening: reuse a running one, else spawn it.

    The spawn is detached (new session, all stdio to devnull) so the server
    outlives this daemon and nvim; losing the port check afterwards surfaces as
    a timeout, not a silent failure.
    """
    if port_open():
        return True
    argv = server_argv()
    if argv is None:
        return False
    log(f"starting shared server: {' '.join(argv)}")
    subprocess.Popen(
        argv,
        stdin=subprocess.DEVNULL,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
        start_new_session=True,
    )
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        time.sleep(0.5)
        if port_open():
            return True
    return False


class McpBackend:
    """One persistent MCP session over streamable HTTP, on a private event loop.

    The session is kept warm across queries (no re-handshake per call). If the
    server dies, the session is dropped and the next call reconnects; the caller
    is responsible for making sure the server is listening again.
    """

    def __init__(self, url: str) -> None:
        self.url = url
        self.loop: asyncio.AbstractEventLoop | None = None
        self.thread: threading.Thread | None = None
        self._loop_ready = threading.Event()
        self._session = None
        self._streams = None

    def start(self) -> None:
        if self.thread is not None:
            return
        self.thread = threading.Thread(target=self._run, name="mcp-loop", daemon=True)
        self.thread.start()
        self._loop_ready.wait(10)
        if self.loop is None:
            raise RuntimeError("mcp event loop did not start")

    def _run(self) -> None:
        self.loop = asyncio.new_event_loop()
        asyncio.set_event_loop(self.loop)
        self._loop_ready.set()
        self.loop.run_forever()

    async def _ensure_session(self):
        if self._session is not None:
            return self._session
        from mcp import ClientSession
        from mcp.client.streamable_http import streamable_http_client

        # streamable_http_client yields (read_stream, write_stream) in this SDK version
        streams = streamable_http_client(self.url)
        read, write = await streams.__aenter__()
        session = ClientSession(read, write)
        await session.__aenter__()
        await session.initialize()
        self._streams, self._session = streams, session
        return session

    async def _drop_session(self) -> None:
        session, streams = self._session, self._streams
        self._session = self._streams = None
        for obj in (session, streams):
            if obj is None:
                continue
            try:
                await obj.__aexit__(None, None, None)
            except BaseException:  # noqa: BLE001 - a broken session must not wedge the loop
                pass

    def connect(self):
        """Open (or reuse) the session; raises if the server cannot be reached."""
        if self.loop is None:
            raise RuntimeError("backend not started")
        return asyncio.run_coroutine_threadsafe(self._ensure_session(), self.loop).result(60)

    def call(self, tool: str, arguments: dict):
        if self.loop is None:
            raise RuntimeError("backend not started")

        async def _call():
            try:
                session = await self._ensure_session()
            except BaseException:
                await self._drop_session()
                raise
            try:
                return await session.call_tool(tool, arguments)
            except BaseException:
                await self._drop_session()
                raise

        future = asyncio.run_coroutine_threadsafe(_call(), self.loop)
        try:
            return future.result(CALL_TIMEOUT_S)
        except TimeoutError:
            future.cancel()
            raise


def mcp_tool(tool: str, arguments: dict) -> dict:
    """Call one tool and return its parsed JSON payload, retrying once after a
    server restart. Plain-text server errors (bad repo, index failure) raise."""

    def once():
        result = backend.call(tool, arguments)
        text = "".join(block.text for block in result.content if getattr(block, "text", None))
        try:
            data = json.loads(text)
        except json.JSONDecodeError:
            raise RuntimeError(text.strip() or f"semble returned no payload for {tool}")
        if not isinstance(data, dict):
            raise RuntimeError(f"unexpected {tool} payload: {text[:200]}")
        return data

    try:
        return once()
    except Exception:
        log("mcp call failed, re-establishing the server: " + traceback.format_exc())
        if not ensure_server(60):
            raise RuntimeError(f"semble HTTP server on {HOST}:{PORT} is not reachable")
        return once()


def serialize(results: list[dict], primary: str, repos: dict[str, str] | None) -> list[dict]:
    """Map MCP result rows onto the shape init.lua expects. Multi-repo payloads
    prefix file_path with the repo basename and carry a `repos` label -> path map;
    single-repo payloads are unprefixed."""
    out = []
    for item in results:
        file_path = item["file_path"]
        repo, rel = primary, file_path
        if repos:
            label, _, rest = file_path.partition("/")
            if label in repos:
                repo, rel = repos[label], rest
        out.append(
            {
                "file_path": file_path,
                "abs_path": os.path.join(repo, rel),
                "root": repo,
                "rel_path": rel,
                "start_line": item["start_line"],
                "end_line": item["end_line"],
                "score": float(item["score"]),
                "content": item.get("content") or "",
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


def do_search(roots: list[str], query: str, content: str, top_k: int) -> dict:
    arguments = {
        "query": query,
        "repo": roots if len(roots) > 1 else roots[0],
        "top_k": top_k,
        "content": content,
        # None = full chunk; the picker preview renders it verbatim
        "max_snippet_lines": None,
    }
    data = mcp_tool("search", arguments)
    error = data.get("error")
    if error == "No results found.":
        return {"ok": True, "results": []}
    if error:
        raise RuntimeError(error)
    return {"ok": True, "results": serialize(data.get("results") or [], roots[0], data.get("repos"))}


def do_related(root: str, path: str, line: int, content: str, top_k: int) -> dict:
    rel = resolve_rel(root, path)
    if rel == ".." or rel.startswith("../"):
        raise RuntimeError(f"{path} is outside {root}")
    arguments = {
        "file_path": rel,
        "line": line,
        "repo": root,
        "top_k": top_k,
        "content": content,
        "max_snippet_lines": None,
    }
    data = mcp_tool("find_related", arguments)
    error = data.get("error")
    if error and error.startswith("No related chunks"):
        return {"ok": True, "results": []}
    if error:
        raise RuntimeError(error)
    return {"ok": True, "results": serialize(data.get("results") or [], root, data.get("repos"))}


def handle(request: dict) -> dict:
    op = request.get("op")
    raw_roots = request.get("roots") or [request.get("root") or os.getcwd()]
    roots = [os.path.realpath(os.path.expanduser(r)) for r in raw_roots]
    root = roots[0]
    content = request.get("content") or "code"
    if content not in CONTENT_TYPES:
        content = "code"
    top_k = int(request.get("top_k") or 20)

    if op == "search":
        query = (request.get("query") or "").strip()
        if not query:
            return {"ok": True, "results": []}
        return do_search(roots, query, content, top_k)

    if op == "related":
        return do_related(root, request.get("file") or "", int(request.get("line") or 1), content, top_k)

    return {"ok": False, "error": f"unknown op: {op!r}"}


def main() -> None:
    global HOST, PORT, backend

    if len(sys.argv) > 3 and sys.argv[3]:
        HOST = sys.argv[3]
    if len(sys.argv) > 4 and sys.argv[4]:
        PORT = int(sys.argv[4])

    threading.Thread(target=watch_parent, name="watch-parent", daemon=True).start()

    root = (
        os.path.realpath(os.path.expanduser(sys.argv[1]))
        if len(sys.argv) > 1 and sys.argv[1]
        else None
    )
    content = sys.argv[2] if len(sys.argv) > 2 else "code"

    # Ack immediately so the client can tell "spawned" from "cannot spawn"; the
    # server startup + session handshake below blocks until the backend is usable.
    if root:
        emit({"started": True, "proto": PROTOCOL, "root": root, "content": content})
        started = time.time()
        try:
            import mcp  # noqa: F401 - fail loudly if this interpreter lacks the SDK
            if not ensure_server():
                raise RuntimeError(f"could not start the semble HTTP server on {HOST}:{PORT}")
            backend = McpBackend(f"http://{HOST}:{PORT}/mcp")
            backend.start()
            backend.connect()
        except Exception as exc:  # noqa: BLE001 - report to the client, keep serving
            log("startup failed: " + repr(exc))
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