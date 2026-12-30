"""
charselect_watch.py v1.4.0 - MuleLogger character-select screen watcher (Windows).

Tells MuleLogger (v2.45.0+) when the FFXI character list is drawn and ready
for keys, by looking at the game window's pixels.

How it talks to ML (no keys are typed into the game):
  ML writes  MuleLogger/data/charselect_request.txt  ("<id>") right after a logout.
  This writes MuleLogger/data/charselect_ready.txt   ("<id> <seconds>") once the
  window matches the calibrated "ready" picture.

Setup (once):
  py -m pip install mss numpy pywin32
  py charselect_watch.py list                 # FFXI windows found (index, title, size)
  (log out to the character list and let it finish loading; keep the mouse
   off the window)
  py charselect_watch.py calibrate [--window N]
     - for its 15 seconds, press Down every second or so to move the
       highlight over several characters (5-6 is plenty). Everything that
       changes with the selection (highlight bar, character model, name
       panel) is then ignored; the rest of the screen (frame, background,
       buttons) is what "ready" is matched on - one calibration covers
       every character.
Run (leave it open while ML runs):
  py charselect_watch.py watch [--window N] [--verbose] [--record]
     --record saves every wait's frames to data/charselect_rec_*.npz (for tuning)
MuleLogger v2.47.0+ starts "watch" by itself (pyw, no window) whenever it
logs a character out and the watcher isn't running; its output then goes to
data/charselect_watch.log. It closes itself once no FFXI window is open.
Check what it sees right now (score; lower = more like "ready"):
  py charselect_watch.py test [--window N]

Needs the game window visible on screen (windowed / borderless; another window
on top of it, or exclusive full screen, = it sees the wrong pixels).
"""
import argparse
import ctypes
import json
import os
import sys
import time

VERSION = '1.4.0'
HERE = os.path.dirname(os.path.abspath(__file__))
DATA = os.path.normpath(os.path.join(HERE, '..', 'data'))
REQUEST = os.path.join(DATA, 'charselect_request.txt')
READY = os.path.join(DATA, 'charselect_ready.txt')
CALIB = os.path.join(DATA, 'charselect_calibration.json')
PREVIEW = os.path.join(DATA, 'charselect_calibration.png')
ALIVE = os.path.join(DATA, 'charselect_watch_alive.txt')   # v1.3.0: "<epoch> <pid>" every 2s while watching
LOGFILE = os.path.join(DATA, 'charselect_watch.log')

GRID_W, GRID_H = 192, 108        # the window is shrunk to this many cells (gray) - v1.2.0: was 96x54
PIXEL_TOLERANCE = 25             # a cell this far (0-255) from the calibration = different
CALIB_SECONDS = 15               # calibration length (move the selection during it)
STEADY_SHARE = 0.85              # v1.2.0: a cell is 'steady' if it matched in this share of calibration frames

try:
    import numpy as np
    import mss
    import mss.tools
    import win32gui
except ImportError as e:
    sys.exit('Missing package (%s). Install with:  py -m pip install mss numpy pywin32' % e)


def dpi_aware():
    try:
        ctypes.windll.shcore.SetProcessDpiAwareness(2)
    except Exception:
        try:
            ctypes.windll.user32.SetProcessDPIAware()
        except Exception:
            pass


def ffxi_windows():
    found = []

    def cb(hwnd, _):
        if win32gui.IsWindowVisible(hwnd) and win32gui.GetClassName(hwnd) == 'FFXiClass':
            found.append(hwnd)
    win32gui.EnumWindows(cb, None)
    return found


def client_box(hwnd):
    left, top, right, bottom = win32gui.GetClientRect(hwnd)
    x, y = win32gui.ClientToScreen(hwnd, (left, top))
    return {'left': x, 'top': y, 'width': right - left, 'height': bottom - top}


def pick_window(index, title):
    wins = ffxi_windows()
    if not wins:
        sys.exit('No FFXI window (class FFXiClass) found.')
    if title:
        for h in wins:
            if title.lower() in win32gui.GetWindowText(h).lower():
                return h
        sys.exit('No FFXI window with "%s" in its title.' % title)
    if index >= len(wins):
        sys.exit('Only %d FFXI window(s) - use list.' % len(wins))
    return wins[index]


def grab(sct, hwnd):
    box = client_box(hwnd)
    if box['width'] < 50 or box['height'] < 50:
        return None, None
    shot = sct.grab(box)
    img = np.frombuffer(shot.bgra, dtype=np.uint8).reshape(shot.height, shot.width, 4)[:, :, :3].astype(np.float32)
    gray = img.mean(axis=2)
    h, w = gray.shape
    ch, cw = h // GRID_H, w // GRID_W
    gray = gray[:ch * GRID_H, :cw * GRID_W]
    small = gray.reshape(GRID_H, ch, GRID_W, cw).mean(axis=(1, 3))
    return small, shot


# v1.4.0: only the character LIST panel (bottom right) is compared, by
# shape (correlation), not by brightness. The rest of the screen - the 3D
# scene, its sky / night background, the console overlay - changes with the
# selected character and the time of day: v1.3.0 scored a ready screen as
# 0.17 or 0.95 against the calibration (2 recordings from 12/2), so ~40% of
# the waits got no "ready" in time. The list correlates 0.86-0.97 once it is
# drawn, about 0 while loading - in both recordings, ready ~4s after logout.
LIST_REGION = (0.82, 0.995, 0.79, 0.95)   # x0, x1, y0, y1 as parts of the window
DEFAULT_THRESHOLD = 0.2                   # score = 1 - correlation; ready at <= 0.2


def region_slices(shape, region):
    h, w = shape
    x0, x1, y0, y1 = region
    return slice(int(y0 * h), int(y1 * h) + 1), slice(int(x0 * w), int(x1 * w) + 1)


def score(small, calib):
    ref = np.array(calib['ref'], dtype=np.float32)
    ys, xs = region_slices(ref.shape, tuple(calib.get('region') or LIST_REGION))
    a = small[ys, xs].astype(np.float32)
    b = ref[ys, xs]
    a = a - a.mean()
    b = b - b.mean()
    d = float(np.sqrt((a * a).sum() * (b * b).sum()))
    if d <= 0:
        return 1.0
    return 1.0 - float((a * b).sum()) / d   # 0 = same shape as the calibrated list


def load_calib():
    if not os.path.exists(CALIB):
        sys.exit('No calibration yet - run:  py charselect_watch.py calibrate')
    with open(CALIB) as f:
        return json.load(f)


def cmd_list(_):
    for i, h in enumerate(ffxi_windows()):
        b = client_box(h)
        print('%d: "%s"  %dx%d at %d,%d' % (i, win32gui.GetWindowText(h), b['width'], b['height'], b['left'], b['top']))


def cmd_calibrate(a):
    hwnd = pick_window(a.window, a.title)
    frames = []
    shot = None
    with (mss.MSS() if hasattr(mss, 'MSS') else mss.mss()) as sct:
        print('Calibrating for %ds - press Down every second or so to move the highlight over several characters...' % a.seconds)
        end = time.time() + a.seconds
        while time.time() < end:
            small, shot = grab(sct, hwnd)
            if small is not None:
                frames.append(small)
            time.sleep(0.1)
    if len(frames) < 5:
        sys.exit('Could not capture the window.')
    stack = np.stack(frames)
    ref = np.median(stack, axis=0)
    # v1.2.0: a cell is kept if it matched the median in STEADY_SHARE of the
    # frames (v1.1.0 needed every frame: the fade between characters and the
    # moving clouds/model left 0% of Mark's screen steady). The highlight
    # sits on any one row only a short while, so the list itself stays in.
    near = np.abs(stack - ref) < PIXEL_TOLERANCE
    mask = near.mean(axis=0) >= STEADY_SHARE
    np.savez_compressed(os.path.join(DATA, 'charselect_calibration_frames.npz'), frames=stack.astype(np.uint8))
    os.makedirs(DATA, exist_ok=True)
    with open(CALIB, 'w') as f:
        json.dump({'version': VERSION, 'ref': ref.round(1).tolist(), 'mask': mask.tolist(),
                   'threshold': a.threshold, 'window_title': win32gui.GetWindowText(hwnd)}, f)
    mss.tools.to_png(shot.rgb, shot.size, output=PREVIEW)
    print('Saved %s (%d%% of the screen steady; the parts that changed with the selection are ignored).' % (CALIB, int(mask.mean() * 100)))
    if mask.mean() < 0.03:
        print('WARNING: under 3%% steady - was the screen still loading, or the mouse over it? Calibrate again.')
    print('Picture it matched against: %s' % PREVIEW)
    print('Threshold %.2f - check with:  py charselect_watch.py test  (ready screen should score well under it).' % a.threshold)


def cmd_test(a):
    calib = load_calib()
    hwnd = pick_window(a.window, a.title)
    thr = a.threshold if a.threshold_given else DEFAULT_THRESHOLD
    with (mss.MSS() if hasattr(mss, 'MSS') else mss.mss()) as sct:
        for _ in range(10):
            small, _shot = grab(sct, hwnd)
            if small is not None:
                s = score(small, calib)
                print('score %.3f  (%s, threshold %.2f)' % (s, 'READY' if s <= thr else 'not ready', thr))
            time.sleep(0.5)


def read_request():
    try:
        with open(REQUEST) as f:
            return (f.readline() or '').strip() or None
    except OSError:
        return None


def alive_age():
    try:
        with open(ALIVE) as f:
            return time.time() - float(f.read().split()[0])
    except (OSError, ValueError, IndexError):
        return None


def heartbeat(state):
    now = time.time()
    if now - state.get('beat', 0) >= 2:
        try:
            with open(ALIVE, 'w') as f:
                f.write('%d %d\n' % (now, os.getpid()))
        except OSError:
            pass
        state['beat'] = now


def game_gone(state):
    # v1.3.0: True once no FFXI window has been open for --exit-after seconds
    now = time.time()
    if now - state.get('wincheck', 0) < 5:
        return False
    state['wincheck'] = now
    if ffxi_windows():
        state['gone_since'] = None
        return False
    state['gone_since'] = state.get('gone_since') or now
    return now - state['gone_since'] >= a_exit_after[0]


a_exit_after = [60]


def cmd_watch(a):
    age = alive_age()
    if age is not None and age < 6:
        print('%s  another watcher is already running - exiting.' % time.strftime('%Y-%m-%d %H:%M:%S'))
        return
    calib = load_calib()
    thr = a.threshold if a.threshold_given else DEFAULT_THRESHOLD
    hwnd = pick_window(a.window, a.title)
    a_exit_after[0] = a.exit_after
    print('%s  charselect_watch v%s - watching "%s" (threshold %.2f).' % (time.strftime('%Y-%m-%d %H:%M:%S'), VERSION, win32gui.GetWindowText(hwnd), thr))
    done = None
    st = {}
    try:
        _watch_loop(a, calib, thr, hwnd, done, st)
    finally:
        try:
            os.remove(ALIVE)
        except OSError:
            pass


def files_changed(st):
    now = time.time()
    if now - st.get('filecheck', 0) < 5:
        return False
    st['filecheck'] = now
    sig = []
    for f in (os.path.abspath(__file__), CALIB):
        try:
            sig.append(os.path.getmtime(f))
        except OSError:
            sig.append(0)
    if 'files_sig' not in st:
        st['files_sig'] = sig
        return False
    return sig != st['files_sig']


def _watch_loop(a, calib, thr, hwnd, done, st):
    with (mss.MSS() if hasattr(mss, 'MSS') else mss.mss()) as sct:
        while True:
            heartbeat(st)
            if game_gone(st):
                print('%s  no FFXI window for %ds - exiting.' % (time.strftime('%Y-%m-%d %H:%M:%S'), a.exit_after))
                return
            # v1.4.0: this file or the calibration changed (an update) - exit;
            # MuleLogger starts the new one at the next logout.
            if files_changed(st):
                print('%s  charselect_watch.py or the calibration changed - exiting so the new one starts.' % time.strftime('%Y-%m-%d %H:%M:%S'))
                return
            req = read_request()
            if not req or req == done:
                time.sleep(0.25)
                continue
            started = time.time()
            rec_frames, rec_times = [], []
            print('%s  ML is waiting at character select (%s)...' % (time.strftime('%H:%M:%S'), req))
            matched_since = None
            last_print = 0
            while read_request() == req:
                heartbeat(st)
                if not win32gui.IsWindow(hwnd):
                    if not ffxi_windows():
                        time.sleep(0.5)
                        if time.time() - started > a.timeout:
                            done = req
                            break
                        continue
                    hwnd = pick_window(a.window, a.title)
                small, _shot = grab(sct, hwnd)
                now = time.time()
                if small is not None:
                    s = score(small, calib)
                    if a.record:
                        rec_frames.append(small.astype(np.uint8))
                        rec_times.append(now - started)
                    if a.verbose and now - last_print >= 1:
                        print('  %.1fs  score %.3f' % (now - started, s))
                        last_print = now
                    if s <= thr:
                        matched_since = matched_since or now
                        if now - matched_since >= a.hold:
                            with open(READY, 'w') as f:
                                f.write('%s %.1f\n' % (req, now - started))
                            print('  READY at %.1fs (score %.3f)' % (now - started, s))
                            done = req
                            break
                    else:
                        matched_since = None
                if now - started > a.timeout:
                    print('  no match within %ds - ML uses its normal wait.' % a.timeout)
                    done = req
                    break
                time.sleep(0.1)
            else:
                done = req   # ML stopped waiting (request file removed)
            if a.record and rec_frames:
                out = os.path.join(DATA, 'charselect_rec_%s.npz' % time.strftime('%Y%m%d_%H%M%S'))
                np.savez_compressed(out, frames=np.stack(rec_frames), times=np.array(rec_times))
                print('  recorded %d frames -> %s' % (len(rec_frames), out))


def main():
    dpi_aware()
    ap = argparse.ArgumentParser(description='MuleLogger character-select screen watcher')
    ap.add_argument('mode', choices=['list', 'calibrate', 'test', 'watch'])
    ap.add_argument('--window', type=int, default=0, help='FFXI window index from "list" (default 0)')
    ap.add_argument('--title', default='', help='pick the FFXI window whose title contains this')
    ap.add_argument('--threshold', type=float, default=None, help='max score (1 - list correlation) that counts as ready (default 0.2)')
    ap.add_argument('--hold', type=float, default=0.5, help='seconds it must keep matching (default 0.5)')
    ap.add_argument('--seconds', type=int, default=CALIB_SECONDS, help='calibration length (default 15)')
    ap.add_argument('--timeout', type=int, default=90, help='give up on one wait after this many seconds')
    ap.add_argument('--record', action='store_true', help='save each wait\'s frames to data/charselect_rec_*.npz')
    ap.add_argument('--exit-after', type=int, default=60, help='watch: exit once no FFXI window has been open this long (s)')
    ap.add_argument('--log', action='store_true', help='write output to data/charselect_watch.log (automatic under pyw)')
    ap.add_argument('--verbose', action='store_true', help='print the score every second while ML waits')
    a = ap.parse_args()
    # v1.3.0: started by MuleLogger through pyw = no console: log to a file
    if a.log or sys.stdout is None:
        os.makedirs(DATA, exist_ok=True)
        try:
            if os.path.getsize(LOGFILE) > 1000000:
                os.replace(LOGFILE, LOGFILE + '.old')
        except OSError:
            pass
        f = open(LOGFILE, 'a', buffering=1)
        sys.stdout = sys.stderr = f
    a.threshold_given = a.threshold is not None
    if a.threshold is None:
        a.threshold = DEFAULT_THRESHOLD
    {'list': cmd_list, 'calibrate': cmd_calibrate, 'test': cmd_test, 'watch': cmd_watch}[a.mode](a)


if __name__ == '__main__':
    main()
