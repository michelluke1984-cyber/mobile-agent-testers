#!/usr/bin/env python3
"""One focused question: does the Skills screen keep its bar (and its way back) while the server is offline?

Runs instead of the robot when .probe-skills exists in the repo root. It opens the app, walks the eight tabs,
and for each one records whether the offline banner is showing and whether an AppBar back control is on screen.
On the Skills screen it taps that back control and says whether it went anywhere.

Everything it concludes is printed as PROBE lines so the job log carries the answer without the screenshots.
"""
import re
import subprocess
import sys
import time

PKG = sys.argv[1] if len(sys.argv) > 1 else ""
PERSONA = sys.argv[2] if len(sys.argv) > 2 else "probe"
AR = re.compile(r"[\u0600-\u06FF]")
BANNER = re.compile(r"reach the server|السيرفر|الاتصال", re.I)
BACK = re.compile(r"^(back|رجوع|عودة)$", re.I)
TABNAMES = ["Play", "Review", "Archive", "Academy", "Training", "Friends", "Plan", "Progress",
            "لعب", "مراجعة", "أرشيف", "أكاديمية", "تدريب", "الأصدقاء", "الاشتراك", "تقدمي"]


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
        subprocess.run("mkdir -p results/%s && timeout 45 adb exec-out screencap -p > results/%s/%s.png" % (PERSONA, PERSONA, name), shell=True, timeout=60)
    except subprocess.TimeoutExpired:
        print("PROBE screenshot timeout: %s" % name)


def main():
    adb("shell", "am", "force-stop", PKG)
    adb("shell", "monkey", "-p", PKG, "-c", "android.intent.category.LAUNCHER", "1")
    time.sleep(10)
    x = dump()
    ns = nodes(x)
    print("PROBE start: %d nodes" % len(ns))

    tabs = [n for n in ns if n.get("clickable") == "true" and box(n) and box(n)[1] > 1900
            and label(n) in TABNAMES]
    tabs.sort(key=lambda n: box(n)[0])
    print("PROBE tabs: %r" % [label(t) for t in tabs])
    if len(tabs) < 8:
        print("PROBE_FAILED could not find the eight tabs")
        return 1

    # every tab: banner shown? back control present?
    started = time.time()
    for i, t in enumerate(tabs):
        if time.time() - started > 150:
            print("PROBE_TIMEOUT stopped after 150 s")
            break
        name = label(t)
        tap(t)
        x = dump()
        ns = nodes(x)
        banner = [label(n) for n in ns if BANNER.search(label(n))]
        back = [n for n in ns if BACK.match(label(n))]
        title = [label(n) for n in ns if n.get("content-desc") and box(n) and box(n)[1] < 300
                 and not BACK.match(label(n)) and not BANNER.search(label(n))]
        print("PROBE tab %d %-12s banner=%s back=%s topbar=%r"
              % (i, name, "yes" if banner else "no", "yes" if back else "no", title[:4]))
    print("PROBE tabs done")

    # The pushed Skills route (My games > Skills): this is the screen that must keep its bar while it loads.
    # The Skills record is pushed from the chip row on the Training tab; the My games tab is empty offline.
    tap(tabs[4])
    x = dump()
    ns = nodes(x)
    chip = [n for n in ns if n.get("clickable") == "true" and label(n) in ("Skills", "\u0627\u0644\u0645\u0647\u0627\u0631\u0627\u062a")]
    print("PROBE skills chip on Training: %r" % [(label(n), n.get("bounds")) for n in chip])
    if not chip:
        print("PROBE_FAILED no Skills chip on the Training tab")
        return 1
    tap(chip[0])
    time.sleep(2)
    x = dump()
    ns = nodes(x)
    banner = [label(n) for n in ns if BANNER.search(label(n))]
    back = [n for n in ns if BACK.match(label(n))]
    titles = [label(n) for n in ns if label(n) and box(n) and box(n)[1] < 320][:5]
    print("PROBE skills route: banner=%s back=%s titles=%r" % ("yes" if banner else "no", "yes" if back else "NO", titles))
    shot("10-skills")
    if back:
        tap(back[0])
        time.sleep(2)
        y = dump()
        ns2 = nodes(y)
        still_back = [n for n in ns2 if BACK.match(label(n))]
        still_banner = [label(n) for n in ns2 if BANNER.search(label(n))]
        print("PROBE after back: back gone=%s banner=%s" % ("yes" if not still_back else "no", "yes" if still_banner else "no"))
        print("PROBE_BACK_%s" % ("WORKED" if not still_back else "FAILED"))
        shot("11-after-back")
    else:
        print("PROBE_BACK_FAILED no back control on the Skills route")
    print("PROBE_DONE")
    return 0


if __name__ == "__main__":
    sys.exit(main())
