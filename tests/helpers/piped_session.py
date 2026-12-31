"""Run a shell pipeline that ends in nvcat on a 12x60 terminal: piped_session.py PIPELINE STEPS. STEPS is a JSON list of [text, keys]: wait
until text has been drawn since the keys before, then send keys. Prints the pipeline's whole output and exits with its status, or with 1,
naming the step, when a text does not come within 15 s."""

import fcntl
import json
import os
import pty
import re
import select
import struct
import sys
import termios
import time

pipeline, steps = sys.argv[1], json.loads(sys.argv[2])
started, start = os.pipe()
pid, terminal = pty.fork()
if pid == 0:
  os.read(started, 1)  # Until the terminal has its size.
  for name in ("NVIM", "FZF_PREVIEW_LINES", "FZF_PREVIEW_COLUMNS"):
    os.environ.pop(name, None)
  os.environ.update(TERM="xterm-256color", COLORTERM="truecolor")
  os.execvp("bash", ["bash", "-c", pipeline])
fcntl.ioctl(terminal, termios.TIOCSWINSZ, struct.pack("HHHH", 12, 60, 0, 0))
os.write(start, b"1")
SEQUENCE = re.compile(rb"\x1b\][^\x07\x1b]*(?:\x07|\x1b\\)|\x1b\[[0-?]*[ -/]*[@-~]|\x1b.")
output, since = b"", 0
deadline = time.monotonic() + 15
while True:
  if steps and steps[0][0].encode() in SEQUENCE.sub(b"", output[since:]):
    since = len(output)
    os.write(terminal, steps.pop(0)[1].encode())
    deadline = time.monotonic() + 15
  if not select.select([terminal], [], [], 0.1)[0]:
    if time.monotonic() > deadline:
      sys.exit(f"timed out waiting for {steps[0][0] if steps else 'the end'!r}\n{SEQUENCE.sub(b'', output[since:]).decode(errors='replace')[-1500:]}")
    continue
  try:
    data = os.read(terminal, 65536)
  except OSError:
    break
  output += data
  if b"\x1b[c" in data:  # As every terminal answers, so that nothing waits for it.
    os.write(terminal, b"\x1b[?62;c")
if steps:
  sys.exit(f"ended before {steps[0][0]!r}\n{SEQUENCE.sub(b'', output[since:]).decode(errors='replace')[-1500:]}")
sys.stdout.buffer.write(output)
sys.exit(os.waitstatus_to_exitcode(os.waitpid(pid, 0)[1]))
