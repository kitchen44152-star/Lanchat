#!/usr/bin/env python3
# UI driver for the Lanchat emulator QA job.
# usage: ui2.py SERIAL COMMAND [args]
# commands: texts | nodes | tap TEXT [IDX] | tapexact TEXT | tapdesc DESC | edit | type TEXT
#           waittext TEXT [SECONDS] | exists TEXT | toggle [IDX] | tapxy X Y | scroll N
import subprocess, sys, re, time, xml.etree.ElementTree as ET

ser = sys.argv[1]
cmd = sys.argv[2]


def adb(*a):
    try:
        return subprocess.run(['adb', '-s', ser, *a], capture_output=True, text=True, timeout=60).stdout
    except Exception:
        return ''


def dump():
    for _ in range(3):
        adb('shell', 'uiautomator', 'dump', '/sdcard/u.xml')
        xml = adb('exec-out', 'cat', '/sdcard/u.xml')
        try:
            return ET.fromstring(xml)
        except Exception:
            time.sleep(2)
    return None


def nodes(root):
    if root is None:
        return []
    return list(root.iter('node'))


def label(n):
    return ((n.get('text') or '') + ' ' + (n.get('content-desc') or '')).strip()


def tapnode(n):
    m = re.findall(r'\d+', n.get('bounds') or '')
    if len(m) < 4:
        return False
    x = (int(m[0]) + int(m[2])) // 2
    y = (int(m[1]) + int(m[3])) // 2
    adb('shell', 'input', 'tap', str(x), str(y))
    print('TAPPED', label(n), x, y)
    return True


if cmd == 'texts':
    for n in nodes(dump()):
        t = (n.get('text') or n.get('content-desc') or '').strip()
        if t:
            print(t.replace('\n', ' | '))

elif cmd == 'nodes':
    for n in nodes(dump()):
        print(n.get('class'), '|', n.get('text'), '|', n.get('content-desc'),
              '| checkable=', n.get('checkable'), '| checked=', n.get('checked'), '|', n.get('bounds'))

elif cmd == 'tap':
    want = sys.argv[3].lower()
    idx = int(sys.argv[4]) if len(sys.argv) > 4 else 0
    hits = [n for n in nodes(dump()) if want in label(n).lower() and n.get('bounds')]
    if len(hits) <= idx:
        print('NOTFOUND', want)
        sys.exit(1)
    sys.exit(0 if tapnode(hits[idx]) else 1)

elif cmd == 'tapexact':
    want = sys.argv[3]
    for n in nodes(dump()):
        if want in (n.get('text'), n.get('content-desc')) and n.get('bounds'):
            sys.exit(0 if tapnode(n) else 1)
    print('NOTFOUND', want)
    sys.exit(1)

elif cmd == 'tapdesc':
    want = sys.argv[3]
    for n in nodes(dump()):
        if (n.get('content-desc') or '') == want and n.get('bounds'):
            sys.exit(0 if tapnode(n) else 1)
    print('NODESC', want)
    sys.exit(1)

elif cmd == 'edit':
    for n in nodes(dump()):
        if 'EditText' in (n.get('class') or ''):
            sys.exit(0 if tapnode(n) else 1)
    print('NOEDIT')
    sys.exit(1)

elif cmd == 'type':
    adb('shell', 'input', 'text', sys.argv[3].replace(' ', '%s'))

elif cmd == 'exists':
    want = sys.argv[3].lower()
    found = any(want in label(n).lower() for n in nodes(dump()))
    print('YES' if found else 'NO')
    sys.exit(0 if found else 1)

elif cmd == 'waittext':
    want = sys.argv[3].lower()
    limit = int(sys.argv[4]) if len(sys.argv) > 4 else 60
    end = time.time() + limit
    while time.time() < end:
        if any(want in label(n).lower() for n in nodes(dump())):
            print('FOUND', want)
            sys.exit(0)
        time.sleep(2)
    print('ABSENT', want)
    sys.exit(1)

elif cmd == 'toggle':
    idx = int(sys.argv[3]) if len(sys.argv) > 3 else 0
    for _ in range(3):
        adb('shell', 'input', 'swipe', '540', '800', '540', '1800', '200')
        time.sleep(0.4)
    time.sleep(1)
    hits = [n for n in nodes(dump()) if n.get('checkable') == 'true']
    tries = 0
    while len(hits) <= idx and tries < 2:
        adb('shell', 'input', 'swipe', '540', '1700', '540', '800', '300')
        time.sleep(1.5)
        hits = [n for n in nodes(dump()) if n.get('checkable') == 'true']
        tries += 1
    if len(hits) <= idx:
        print('NOTOGGLE', len(hits))
        sys.exit(1)
    print('BEFORE', hits[idx].get('checked'))
    tapnode(hits[idx])
    time.sleep(2)
    hits = [n for n in nodes(dump()) if n.get('checkable') == 'true']
    if len(hits) > idx:
        print('AFTER', hits[idx].get('checked'))

elif cmd == 'tapxy':
    adb('shell', 'input', 'tap', sys.argv[3], sys.argv[4])
    print('TAPXY', sys.argv[3], sys.argv[4])

elif cmd == 'scroll':
    n = int(sys.argv[3]) if len(sys.argv) > 3 else 1
    for _ in range(n):
        adb('shell', 'input', 'swipe', '540', '1800', '540', '700', '300')
        time.sleep(1)
    print('SCROLLED', n)

else:
    print('UNKNOWN', cmd)
    sys.exit(2)
