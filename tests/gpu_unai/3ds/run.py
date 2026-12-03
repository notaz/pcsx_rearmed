#!/usr/bin/env python3
"""Upload a large .3dsx through 3dsrunner and stream its output.

  run.py <path/to/3dsrun> <app.3dsx> [args...]

Same as "3dsrun -a $THREEDS_ADDR app.3dsx args..", but without 3dsrun's
10s upload timeout (the romfs with all dumps is ~48MB).
"""
import importlib.machinery, importlib.util, os, socket, struct, sys, time

loader = importlib.machinery.SourceFileLoader("r3dsrun", sys.argv[1])
spec = importlib.util.spec_from_loader("r3dsrun", loader)
r = importlib.util.module_from_spec(spec)
loader.exec_module(r)

addr = os.environ.get("THREEDS_ADDR", "127.0.0.1")
path, args = sys.argv[2], sys.argv[3:]
data = open(path, "rb").read()
name = os.path.basename(path).encode()
argblob = b"".join(a.encode() + b"\0" for a in args)
t = time.monotonic()
s = socket.create_connection((addr, r.PORT), timeout=60)
s.sendall(b"3DSRU" + struct.pack("<III", len(name), len(argblob), len(data))
          + name + argblob)
for i in range(0, len(data), 1 << 20):
    s.sendall(data[i:i + (1 << 20)])
st = r.recv_all(s, 1)[0]
msg = r.recv_all(s, r.recv_all(s, 1)[0]).decode(errors="replace")
s.close()
if st != 0:
    sys.exit("upload rejected: " + msg)
t = time.monotonic() - t
print(f"[run] uploaded {len(data) >> 10} KiB in {t:.1f}s "
      f"({len(data) / t / 1024:.0f} KiB/s)", file=sys.stderr)
ls, argv0 = r.connect_log(addr, 60, msg)
sys.exit(r.stream_log(ls, True))
