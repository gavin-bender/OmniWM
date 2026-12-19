#!/usr/bin/env python3
"""Opt-in, capture-free static translation of named window IDs. Restores verified originals."""
import argparse
import contextlib
import json
import math
from pathlib import Path
import signal
import struct
import subprocess
import sys
import tempfile
import time

from probe import request


MIN_VISIBLE = 40


def require_batch():
    reply = request(1)
    version = reply.split(b'\0', 1)[0].decode('ascii', errors='replace')
    if (len(reply) != 12 or reply[:7] != b'2.1.46\0' or reply[-1:] != b'\n'
            or not int.from_bytes(reply[7:11], 'little') & 0x10000):
        raise RuntimeError(f'Dock helper {version} does not advertise the supported batch-transform protocol. No windows moved.')


def frame_at(window, origin):
    matrix = window.get('transform')
    return (matrix is not None and len(matrix) == 6 and matrix[:4] == [1, 0, 0, 1]
            and all(abs(a + b) <= .5 for a, b in zip(matrix[4:], origin)))


def send_batch(entries, restoring=False):
    body = bytearray(struct.pack('<I', len(entries)))
    for entry in entries:
        x, y = entry['base'][:2] if restoring else entry['target']
        body += struct.pack('<Ifff', entry['id'], x, y, 1)
    return request(0x16, body) == b'\0'


def matching_windows(snapshot, entries, *, require_same_frame=True):
    lookup = {w['id']: w for w in snapshot['windows']}
    windows = [lookup.get(entry['id']) for entry in entries]
    if any(window is None or not window.get('base') or any(window.get(key) != entry[key] for key in ('pid', 'bundle'))
           for window, entry in zip(windows, entries)):
        raise RuntimeError('A window disappeared, changed owner, or has no readable physical frame')
    if require_same_frame and any(window['base'] != entry['base'] for window, entry in zip(windows, entries)):
        raise RuntimeError('A window changed its physical frame')
    return windows


def restore(observe, entries):
    ids = [entry['id'] for entry in entries]
    windows = matching_windows(observe(ids), entries, require_same_frame=False)
    if not all(frame_at(window, window['base'][:2]) or frame_at(window, entry['target'])
               for window, entry in zip(windows, entries)):
        raise RuntimeError('Unrecognized transform; refusing to reset another window effect')
    # Window management may legitimately have moved the base frame during the probe.
    # Remove only our drawing offset; don't move a window back to its old workspace.
    resets = [dict(entry, base=window['base']) for window, entry in zip(windows, entries)]
    try:
        send_batch(resets, restoring=True)
    except OSError:
        pass  # It might have been applied before the reply was lost.
    for _ in range(6):
        time.sleep(.035)
        windows = matching_windows(observe(ids), entries, require_same_frame=False)
        if all(frame_at(window, window['base'][:2]) for window in windows):
            return
    raise RuntimeError('Could not confirm restoration')


def plan(snapshot, ids, target_y):
    entries = []
    lookup = {w['id']: w for w in snapshot['windows']}
    for wid in ids:
        window = lookup.get(wid)
        if not window or not window.get('base') or not frame_at(window, window['base'][:2]):
            raise RuntimeError(f'Window {wid} is not visible with an untransformed baseline')
        x, y, width, height = window['base']
        if (not all(math.isfinite(v) for v in (x, y, width, height)) or y < 0
                or min(x + width, snapshot['screen'][0]) - max(0, x) < MIN_VISIBLE
                or min(y + height, snapshot['screen'][1]) - y < MIN_VISIBLE
                or height + target_y < MIN_VISIBLE):
            raise RuntimeError(f'Window {wid} must remain partly visible on the main display')
        if any(ox < x + width and ox + ow > x and oy < y + height and oy + oh > target_y
               for ox, oy, ow, oh in snapshot['otherDisplays']):
            raise RuntimeError(f'Window {wid} would cross onto a second display')
        entries.append({key: window[key] for key in ('id', 'pid', 'bundle', 'base')} | {'target': [x, target_y]})
    return entries


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    modes = parser.add_mutually_exclusive_group(required=True)
    modes.add_argument('--check', action='store_true', help='Read the helper capability only; does not move windows')
    modes.add_argument('--windows', nargs='+', type=int, metavar='ID')
    modes.add_argument('--restore', type=Path, metavar='JOURNAL')
    parser.add_argument('--observer', type=Path, help='Path to the prebuilt Geometry.swift executable')
    parser.add_argument('--target-y', type=int, default=-120)
    args = parser.parse_args()
    require_batch()
    if args.check:
        print('Dock helper advertises batch transforms. No windows moved.')
        return
    if args.observer is None:
        parser.error('--observer is required with --windows or --restore')
    if args.windows and (not (1 <= len(args.windows) <= 8) or len(set(args.windows)) != len(args.windows)
                         or not all(0 < wid < 2**32 for wid in args.windows) or not (-1000 <= args.target_y < 0)):
        parser.error('choose 1–8 distinct window IDs and a target Y between -1000 and -1')
    with contextlib.ExitStack() as stack:
        observer = subprocess.Popen([str(args.observer.resolve()), '--transforms'], stdin=subprocess.PIPE,
                                    stdout=subprocess.PIPE, text=True)
        stack.callback(observer.wait, timeout=2)
        stack.callback(observer.stdout.close)
        stack.callback(observer.stdin.close)

        def observe(ids=()):
            print('ids ' + ' '.join(map(str, ids)) if ids else '', file=observer.stdin, flush=True)
            return json.loads(observer.stdout.readline())

        if args.restore:
            restore(observe, json.loads(args.restore.read_text()))
            args.restore.unlink()
            print('Original geometry restored.')
            return
        entries = plan(observe(), args.windows, args.target_y)
        with tempfile.NamedTemporaryFile(mode='w', prefix='omni-batch-', suffix='.json', delete=False) as f:
            json.dump(entries, f)
            journal = Path(f.name)
        print(f'Recovery journal: {journal}', flush=True)
        try:
            acknowledged = send_batch(entries)
            samples = []
            time.sleep(.10)
            for _ in range(24):
                windows = matching_windows(observe(args.windows), entries)
                samples.append(all(window.get('onScreen') and frame_at(window, entry['target'])
                                   for window, entry in zip(windows, entries)))
                time.sleep(.035)
            print(f'Translated at unit scale with unchanged physical frames: {sum(samples)}/{len(samples)} '
                  f'samples; acknowledged={acknowledged}')
            if not all(samples):
                raise RuntimeError('Translation did not stay at the requested position')
        finally:
            restore(observe, entries)
            journal.unlink()
        print('Original geometry restored.')


if __name__ == '__main__':
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(143))
    try:
        main()
    except (OSError, ValueError, RuntimeError, subprocess.SubprocessError) as e:
        sys.exit(str(e))
