#!/usr/bin/env python3
"""Wait for the app's first real frame, then keep a picture of it.

A blank shell and a shell that has not drawn yet look the same in a screenshot taken too early: on 1.0.86 the
app stayed at 18 nodes (the eight tab labels, no app bar, no body) for a full minute, while a healthy screen
carries hundreds. So the run waits here until the tree grows past that bare shell, or 30 s pass, and records
which of the two it saw. It never fails the job: a screen that stays empty is a finding, not a harness error.
"""
import re
import subprocess
import sys
import time

PKG = sys.argv[1] if len(sys.argv) > 1 else ""
BARE = 18          # the empty shell: status bar is not in the tree, eight tabs are
LIMIT_S = 30


def adb(*args):
    return subprocess.run(["adb"] + list(args), capture_output=True, text=True).stdout


def dump():
    for _ in range(4):
        adb("shell", "uiautomator", "dump", "/sdcard/window_dump.xml")
        xml = adb("shell", "cat", "/sdcard/window_dump.xml")
        if "<hierarchy" in xml:
            return xml
        time.sleep(1)
    return ""


def count(xml):
    return sum(1 for tag in re.findall(r"<node[^>]*>", xml) if 'package="%s"' % PKG in tag)


def main():
    started = time.time()
    nodes = 0
    xml = ""
    while time.time() - started < LIMIT_S:
        xml = dump()
        nodes = count(xml)
        if nodes > BARE:
            break
        time.sleep(2)
    waited = int(time.time() - started)
    subprocess.run("mkdir -p results && adb exec-out screencap -p > results/%s/00-first-frame.png"
                   % (sys.argv[2] if len(sys.argv) > 2 else "first-frame"), shell=True)
    if nodes > BARE:
        print("first frame: %d nodes after %d s" % (nodes, waited))
        return 0
    print("FIRST_FRAME_EMPTY %d nodes after %d s: the app drew its shell and nothing else" % (nodes, waited))
    return 0


if __name__ == "__main__":
    sys.exit(main())
