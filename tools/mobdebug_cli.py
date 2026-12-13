#!/usr/bin/env python3
"""Minimal mobdebug CLI client (host/controller side).

mobdebug protocol: the debugged app calls start() which CONNECTS to this
listener; the target then suspends on the next line and answers commands:
    STEP/OVER/OUT/RUN/DONE (bare), SETB/DELB <file> <line>, SETW <expr>,
    EXEC <lua-chunk>
Responses:
    202 Paused <file> <line>      -- suspended
    200 OK <len>\\n<body>          -- expression result
    401 Error in Expression <len>\\n<body>
    400 Bad Request

Usage: mobdebug_cli.py [port]      (default 8172)
Commands:
    (Enter)        same as `over`
    s/step, o/over, r/run, out
    e <expr>       eval Lua expression in the current frame
    b <file> <ln>  set breakpoint   (file as reported in Paused lines)
    d <file> <ln>  delete breakpoint
    q              detach (DONE)
"""
import socket
import sys
import threading

ALIASES = {
    "s": "STEP", "step": "STEP",
    "o": "OVER", "over": "OVER",
    "out": "OUT",
    "r": "RUN", "run": "RUN",
    "q": "DONE", "done": "DONE",
}


def recv_line(sock):
    buf = b""
    while not buf.endswith(b"\n"):
        chunk = sock.recv(4096)
        if not chunk:
            return None
        buf += chunk
    return buf.decode("utf-8", "replace").rstrip("\n")


def read_response(sock, line):
    code, _, rest = line.partition(" ")
    if code in ("200", "401"):
        tokens = rest.split()
        # formats: "200 OK <len>" (EXEC) and "200 OK"/"200 OK <extra>"
        length = 0
        for tok in tokens:
            if tok.isdigit():
                length = int(tok)
        if length:
            body = b""
            while len(body) < length:
                body += sock.recv(4096)
            print(f"  {code}: {body.decode('utf-8', 'replace')}")
        else:
            print(f"  {code}: {rest}")
    elif code == "202":
        print(f"  -- Paused at {rest}")
    else:
        print(f"  <- {line}")


def main():
    port = int(sys.argv[1]) if len(sys.argv) > 1 else 8172
    server = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    server.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    server.bind(("127.0.0.1", port))
    server.listen(1)
    print(f"listening on 127.0.0.1:{port}, waiting for the target...", flush=True)
    conn, addr = server.accept()
    print(f"target connected from {addr}", flush=True)

    stop = threading.Event()

    def reader():
        while not stop.is_set():
            line = recv_line(conn)
            if line is None:
                print("\n[target disconnected]", flush=True)
                stop.set()
                return
            read_response(conn, line)

    threading.Thread(target=reader, daemon=True).start()

    first = True
    while not stop.is_set():
        try:
            raw = input()
        except EOFError:
            break
        cmd = raw.strip()
        if first:
            # target starts paused via step_into; acknowledge implicitly
            first = False
        if not cmd:
            continue
        parts = cmd.split(None, 1)
        key = parts[0].lower()
        if key in ALIASES:
            conn.sendall((ALIASES[key] + "\n").encode())
            if ALIASES[key] == "DONE":
                break
        elif key == "e" and len(parts) == 2:
            expr = parts[1]
            conn.sendall(f"EXEC {expr}\n".encode())
        elif key == "b" and len(parts) == 2:
            f, _, ln = parts[1].rpartition(" ")
            conn.sendall(f"SETB {f.strip()} {ln.strip()}\n".encode())
        elif key == "d" and len(parts) == 2:
            f, _, ln = parts[1].rpartition(" ")
            conn.sendall(f"DELB {f.strip()} {ln.strip()}\n".encode())
        else:
            print("  unknown command; try: s/o/r/out, e <expr>, b <file> <ln>, d <file> <ln>, q")
    stop.set()
    try:
        conn.close()
    except OSError:
        pass


if __name__ == "__main__":
    main()
