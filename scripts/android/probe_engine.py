#!/usr/bin/env python3
"""One focused question: does the engine answer on this emulator, on screen?

Runs instead of the robot when .probe-engine exists in the repo root. It opens the app, asks the engine to test
itself from the lobby, then starts a game with the player on Black so the engine (White) has to move first, and
records the screen before and after that move. Everything it concludes is printed as PROBE lines so the job log
carries the answer without the screenshots.
"""
import re
import subprocess
import sys
import time

PKG = sys.argv[1] if len(sys.argv) > 1 else ""
PERSONA = sys.argv[2] if len(sys.argv) > 2 else "probe"
PLAY = re.compile(r"play the computer|العب مع الكمبيوتر|اللعب مع الكمبيوتر|ضد الكمبيوتر", re.I)
TEST_ENGINE = re.compile(r"test the engine|اختبر المحرك|اختبار المحرك", re.I)
SIDE = re.compile(r"^(white|black|random|أبيض|ابيض|أسود|اسود|عشوائي)$", re.I)
BLACK = re.compile(r"^(black|أسود|اسود)$", re.I)


def adb(*a, timeout=45):
    try:
        return subprocess.run(["adb"] + list(a), capture_output=True, text=True, timeout=timeout).stdout
    except subprocess.TimeoutExpired:
        print("PROBE adb timeout: %r" % (a,))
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
    try:
        subprocess.run("mkdir -p results/%s && timeout 45 adb exec-out screencap -p > results/%s/%s.png"
                       % (PERSONA, PERSONA, name), shell=True, timeout=60)
    except subprocess.TimeoutExpired:
        print("PROBE screenshot timeout: %s" % name)


def screen(ns, tag):
    lines = [(box(n)[1] if box(n) else 0, label(n)) for n in ns if label(n)]
    lines.sort()
    print("PROBE %s: %d nodes, %d with text" % (tag, len(ns), len(lines)))
    for y, t in lines[:30]:
        print("PROBE %s  y=%-5d %s" % (tag, y, t[:110]))


def main():
    adb("shell", "am", "force-stop", PKG)
    adb("shell", "monkey", "-p", PKG, "-c", "android.intent.category.LAUNCHER", "1")
    time.sleep(12)
    x = dump()
    ns = nodes(x)
    screen(ns, "start")
    shot("10-lobby")

    # 1) the engine's own self-test, from the lobby: the simplest proof the engine starts inside the app
    te = [n for n in ns if TEST_ENGINE.search(label(n))]
    print("PROBE test-engine control: %r" % [(label(n), n.get("bounds")) for n in te])
    if te:
        tap(te[0])
        time.sleep(12)
        x = dump()
        screen(nodes(x), "after-test-engine")
        shot("11-engine-test")

    # 2) the player on Black, so the engine has White and must move first without a drag on the board
    x = dump()
    ns = nodes(x)
    sides = sorted([n for n in ns if SIDE.match(label(n)) and box(n)], key=lambda n: box(n)[1])
    print("PROBE side values on screen: %r" % [(label(n), box(n)) for n in sides])
    if sides:
        tap(sides[0])
        x = dump()
        ns2 = nodes(x)
        opts = [n for n in ns2 if BLACK.match(label(n)) and box(n)]
        print("PROBE black option: %r" % [(label(n), box(n)) for n in opts])
        if opts:
            tap(opts[0])
            time.sleep(2)
            screen(nodes(dump()), "after-black")

    # 3) start the game and watch the board
    x = dump()
    ns = nodes(x)
    btn = [n for n in ns if PLAY.search(label(n)) and box(n)]
    print("PROBE play control: %r" % [(label(n), n.get("bounds")) for n in btn])
    if not btn:
        print("PROBE_FAILED no play-the-computer control on the lobby")
        return 1
    tap(btn[0])
    for i, wait in enumerate((6, 10, 15)):
        time.sleep(wait)
        shot("12-board-%d" % i)
        screen(nodes(dump()), "board+%ds" % (6 + 10 * i if i else 6))
    print("PROBE_DONE")
    return 0


if __name__ == "__main__":
    sys.exit(main())
