# Answers "oculus-app-access approve" at a terminal, as a person would
import os, pty, sys

pid, fd = pty.fork()
if pid == 0:
    os.execvp("oculus-app-access", ["oculus-app-access", "approve", sys.argv[1]])
seen, sent = b"", False
try:
    while chunk := os.read(fd, 1024):
        seen += chunk
        if b"[y/N]" in seen and not sent:
            os.write(fd, b"y\n")
            sent = True
except OSError:
    pass
print(seen.decode(errors="replace"))
sys.exit(os.waitstatus_to_exitcode(os.waitpid(pid, 0)[1]))
