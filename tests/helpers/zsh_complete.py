#!/usr/bin/python3
"""Press Tab in a real interactive zsh with nvcat's completion script loaded, and print what each line became.

Usage: zsh_complete.py SCRIPT LINE... Each output line is the command line after Tab."""

import fcntl
import os
import pty
import re
import select
import struct
import subprocess
import sys
import termios
import time

script, *typed = sys.argv[1:]
master, slave = pty.openpty()
fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 50, 200, 0, 0))


def session():
  os.setsid()
  fcntl.ioctl(slave, termios.TIOCSCTTY, 0)


process = subprocess.Popen(["zsh", "-f", "-i"], stdin=slave, stdout=slave, stderr=slave, preexec_fn=session,
                           env=dict(os.environ, TERM="xterm", PS1="READY> "))
os.close(slave)


def read_until(pattern, limit=30):
  """What zsh prints up to a match of pattern, which is returned; None when it does not come."""
  output, end = b"", time.monotonic() + limit
  while time.monotonic() < end:
    if select.select([master], [], [], 0.05)[0]:
      output += os.read(master, 65536)
      found = re.search(pattern, re.sub(r"\x1b\[[0-9;?]*[a-zA-Z]", "", output.decode(errors="replace")), re.M)
      if found:
        return found
  return None


# The widget prints the buffer itself, so nothing has to be scraped from redraws. zsh echoes this line, so what is waited for
# is not in it as such.
os.write(master, (f"bindkey -e; autoload -Uz compinit; compinit -u -D; source {script}; unsetopt zle_bracketed_paste; "
                  "nvcat_dump() { zle -I; print -r -- \"BUFFER\"=\"$BUFFER<\"; BUFFER=; }; zle -N nvcat_dump; "
                  "bindkey '^X' nvcat_dump; print SET\"\"UP\n").encode())
if not read_until("^SETUP\r?$[^$]*READY> "):
  process.kill()
  sys.exit("zsh did not start")
for line in typed:
  # zsh takes the keys in turn, so the widget runs when the completion is done, however long that took.
  os.write(master, line.encode() + b"\t\x18")
  found = read_until("BUFFER=(.*?)<\r?$")
  print(found[1] if found else "(nothing)")
process.kill()
process.wait()
