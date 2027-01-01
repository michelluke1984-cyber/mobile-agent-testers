#!/usr/bin/env python3
"""What the academy actually puts on the screen, step by step, for the device case that keeps failing there.

The case taps a course card and then looks for the key `lesson-title`, which it never finds. A key is not visible
to uiautomator, but the screen is: this walks the same path with taps by label and prints every text the screen
carries at each step, with its position, so the next step is a fact and not a guess. Screenshots are kept too.

Runs inside the device-test job when .probe-academy exists in the repo root.
"""
import re
import subprocess
import sys
import time

PKG = sys.argv[1] if len(sys.argv) > 1 else ""
PERSONA = sys.argv[2] if len(sys.argv) > 2 else "probe"
ACADEMY = re.compile(r"^(academy|أكاديمية|الأكاديمية)$", re.I)
LESSON = re.compile(r"lesson|درس|دروس|course|كورس|وحدة", re.I)


def adb(*a, timeout=45):
    try:
        return subprocess.run(["adb"] + list(a), capture_output=True, text=True, timeout=timeout).stdout
    except subprocess.TimeoutExpired:
        print("ACADEMY adb timeout: %r" % (a,))
        return ""


def dump():
    for _ in range(5):
        adb("shell", "uiautomator", "dump", "/sdcard/w.xml")
        x = adb("shell", "cat", "/sdcard/w.xml")
        if "<hierarchy" in x:
            return x
        time.sleep(1)
    return ""


def nodes(x):
    return [dict(re.findall(r'([\w-]+)="([^"]*)"', t)) for t in re.findall(r"<node[^>]*>", x)]


def box(n):
    m = re.match(r"\[(\d+),(\d+)\]\[(\d+),(\d+)\]", n.get("bounds", ""))
    return tuple(int(v) for v in m.groups()) if m else None


def label(n):
    return ((n.get("text") or "") + " " + (n.get("content-desc") or "")).strip()


def tap(n):
    b = box(n)
    if not b:
        return False
    adb("shell", "input", "tap", str((b[0] + b[2]) // 2), str((b[1] + b[3]) // 2))
    time.sleep(2)
    return True


def shot(name):
    subprocess.run("mkdir -p results/%s && timeout 45 adb exec-out screencap -p > results/%s/%s.png"
                   % (PERSONA, PERSONA, name), shell=True, timeout=60)


def screen(tag):
    ns = nodes(dump())
    lines = sorted((box(n)[1] if box(n) else 0, label(n), box(n)) for n in ns if label(n))
    print("ACADEMY %s: %d nodes, %d with text" % (tag, len(ns), len(lines)))
    for y, t, b in lines[:40]:
        print("ACADEMY %s  y=%-5d %-40s %r" % (tag, y, t[:40], b))
    hits = [(t, b) for y, t, b in lines if LESSON.search(t)]
    print("ACADEMY %s lesson-ish: %r" % (tag, hits[:12]))
    shot(tag)
    return lines


def main():
    adb("shell", "am", "force-stop", PKG)
    adb("shell", "monkey", "-p", PKG, "-c", "android.intent.category.LAUNCHER", "1")
    time.sleep(12)
    ns = nodes(dump())
    tabs = [n for n in ns if ACADEMY.match(label(n)) and box(n)]
    print("ACADEMY academy tab: %r" % [(label(n), box(n)) for n in tabs])
    if not tabs:
        print("ACADEMY_FAILED no academy tab on the shell")
        return 1
    tap(tabs[0])
    time.sleep(3)
    lines = screen("30-academy-list")

    # the first card under the header: the tallest text node in the content area, below the app bar
    cards = [(y, t, b) for y, t, b in lines if b and b[1] > 300 and b[3] < 1900 and len(t) > 3
             and not ACADEMY.match(t)]
    print("ACADEMY cards on the list: %r" % [(t[:30], b) for y, t, b in cards[:8]])
    if not cards:
        print("ACADEMY_FAILED the academy list has no card to tap")
        return 1
    y, t, b = cards[0]
    adb("shell", "input", "tap", str((b[0] + b[2]) // 2), str((b[1] + b[3]) // 2))
    time.sleep(3)
    lines = screen("31-after-course-tap")

    # is anything below the fold? scroll the content up once and look again
    adb("shell", "input", "swipe", "540", "1600", "540", "700", "400")
    time.sleep(2)
    lines = screen("32-after-scroll")

    lesson = [(y, t, b) for y, t, b in lines if LESSON.search(t) and b]
    if lesson:
        y, t, b = lesson[0]
        adb("shell", "input", "tap", str((b[0] + b[2]) // 2), str((b[1] + b[3]) // 2))
        time.sleep(3)
        screen("33-after-lesson-tap")
    else:
        print("ACADEMY: no lesson-ish text even after the scroll")
    print("ACADEMY_DONE")
    return 0


if __name__ == "__main__":
    sys.exit(main())
