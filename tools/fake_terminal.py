#!/usr/bin/env python3
"""A fake terminal for testing kittygraphics without a real one.

Runs a command (R, or tmux running R) in a pseudo terminal, plays the part of
a terminal that implements the Kitty graphics protocol, types the lines of a
script into it, and reports what it received: the answers it gave to queries,
the images that were transmitted and the placeholder cells that were printed.

    fake_terminal.py [options] SCRIPT -- COMMAND [ARG ...]

With --expect-* options the exit status tells whether the expectations held.
"""
import argparse
import base64
import fcntl
import os
import pty
import re
import select
import struct
import sys
import termios
import time
import zlib

APC = re.compile(rb'\x1b_G([^;\x1b]*)(?:;([^\x1b]*))?\x1b\\')
PLACEHOLDER = '\U0010EEEE'
CELLS = re.compile(r'\x1b\[38;(2;\d+;\d+;\d+|5;\d+)m((?:%s[̀-\U0001D244]{0,3})+)'
                   % PLACEHOLDER)


def parse_args():
    p = argparse.ArgumentParser(description=__doc__.split('\n')[0])
    p.add_argument('script', help='file with the lines to type')
    p.add_argument('command', nargs='+', help='command to run in the terminal')
    p.add_argument('--graphics', choices=['local', 'remote', 'none'], default='local',
                   help='local: shared memory is readable; remote: it is not, '
                        'as over ssh; none: no graphics protocol (default: local)')
    p.add_argument('--rows', type=int, default=40)
    p.add_argument('--columns', type=int, default=100)
    p.add_argument('--cell', default='10x20', metavar='WxH',
                   help='size of a cell in pixels (default: 10x20)')
    p.add_argument('--no-winsize-pixels', action='store_true',
                   help='report no pixel size with the window size, as ConPTY does')
    p.add_argument('--answer', default='16t,14t,18t', metavar='LIST',
                   help='size queries to answer, comma separated; "" for none '
                        '(default: 16t,14t,18t)')
    p.add_argument('--delay', type=float, default=0, metavar='SECONDS',
                   help='wait this long before answering a size query')
    p.add_argument('--paste', action='store_true',
                   help='type the whole script at once, without waiting for the '
                        'command to become idle between lines')
    p.add_argument('--idle', type=float, default=4, metavar='SECONDS',
                   help='silence that counts as idle (default: 4)')
    p.add_argument('--timeout', type=float, default=180, metavar='SECONDS')
    p.add_argument('--show-text', action='store_true',
                   help='print the text the command wrote, placeholders as #')
    p.add_argument('--expect-images', type=int, metavar='N')
    p.add_argument('--expect-transmission', choices=['shm', 'direct'])
    p.add_argument('--expect-text', action='append', default=[], metavar='REGEX',
                   help='text the command must write; may be given more than once')
    return p.parse_args()


class Terminal:
    def __init__(self, args):
        self.args = args
        self.cell = tuple(int(x) for x in args.cell.lower().split('x'))
        self.answer = {x for x in args.answer.split(',') if x}
        self.log = []          # what happened, in order
        self.images = []       # (keys, number of bytes, problem or None)
        self.text = b''        # everything that is not an escape sequence we handle
        self.pending = None    # (keys, chunks) of a chunked transmission
        self.fd = None

    # -- escape sequences ------------------------------------------------------

    def reply(self, data):
        os.write(self.fd, data.encode())

    def size_queries(self):
        w, h = self.cell
        rows, cols = self.args.rows, self.args.columns
        return {
            b'\x1b[16t': ('16t', '\x1b[6;%d;%dt' % (h, w)),
            b'\x1b[14t': ('14t', '\x1b[4;%d;%dt' % (h * rows, w * cols)),
            b'\x1b[18t': ('18t', '\x1b[8;%d;%dt' % (rows, cols)),
            b'\x1b[c': ('da', '\x1b[?62;4c'),
        }

    def graphics(self, keys, payload):
        payload = payload or b''
        k = dict(x.split('=', 1) for x in keys.decode().split(',') if x)
        if self.pending is not None and 'a' not in k:
            self.pending[1].append(payload)
            if k.get('m', '0') == '0':
                first, chunks = self.pending
                self.pending = None
                self.inline(first, b''.join(chunks))
            return
        if self.args.graphics == 'none':
            return
        action = k.get('a', 't')
        medium = k.get('t', 'd')
        if action == 'q':
            message = 'OK'
            if medium == 's':
                message = 'OK' if self.read_shm(payload) is not None else 'ENOENT:not found'
            self.reply('\x1b_Gi=%s;%s\x1b\\' % (k['i'], message))
            self.log.append('query t=%s -> %s' % (medium, message))
        elif action == 'T':
            if medium == 's':
                data = self.read_shm(payload)
                self.image(k, data, None if data is not None else 'shared memory not readable')
            elif k.get('m', '0') == '1':
                self.pending = (k, [payload])
            else:
                self.inline(k, payload)
        else:
            self.log.append('command %s' % keys.decode())

    def read_shm(self, payload):
        """Read and remove a shared memory object, as the protocol asks."""
        if self.args.graphics != 'local':
            return None
        path = '/dev/shm' + base64.b64decode(payload).decode()
        try:
            with open(path, 'rb') as f:
                data = f.read()
            os.unlink(path)
            return data
        except OSError:
            return None

    def inline(self, k, encoded):
        data = base64.b64decode(encoded)
        if k.get('o') == 'z':
            data = zlib.decompress(data)
        self.image(k, data, None)

    def image(self, k, data, problem):
        if problem is None and k['f'] == '32' and len(data) != int(k['s']) * int(k['v']) * 4:
            problem = 'expected %d bytes' % (int(k['s']) * int(k['v']) * 4)
        if problem is None and k['f'] == '100' and data[:8] != b'\x89PNG\r\n\x1a\n':
            problem = 'not a PNG'
        self.images.append((k, 0 if data is None else len(data), problem))
        image_id = int(k['i'])
        self.log.append('image id=%d (high byte %d, low %d) %s %sx%s px in %sx%s cells, %s%s' % (
            image_id, image_id >> 24, image_id & 0xFFFFFF,
            'shm' if k.get('t') == 's' else 'direct', k.get('s', '?'), k.get('v', '?'),
            k.get('c', '?'), k.get('r', '?'),
            'placeholder' if k.get('U') == '1' else 'cursor',
            '' if problem is None else ' PROBLEM: ' + problem))

    # -- main loop -------------------------------------------------------------

    def consume(self, buf):
        """Handle the escape sequences in buf; return what is left unparsed."""
        queries = self.size_queries()
        while True:
            m = APC.search(buf)
            first = None
            for sequence, (name, answer) in queries.items():
                at = buf.find(sequence)
                if at >= 0 and (first is None or at < first[0]):
                    first = (at, sequence, name, answer)
            if first and (not m or first[0] < m.start()):
                at, sequence, name, answer = first
                self.text += buf[:at]
                buf = buf[at + len(sequence):]
                if name == 'da' or name in self.answer:
                    if name != 'da':
                        time.sleep(self.args.delay)
                        self.log.append('size query %s answered' % name)
                    self.reply(answer)
                continue
            if not m:
                return buf
            self.text += buf[:m.start()]
            buf = buf[m.end():]
            self.graphics(m.group(1), m.group(2))

    def run(self):
        args = self.args
        lines = open(args.script).read().splitlines()
        pid, self.fd = pty.fork()
        if pid == 0:
            os.execvp(args.command[0], args.command)
        pixels = (0, 0) if args.no_winsize_pixels else (
            args.columns * self.cell[0], args.rows * self.cell[1])
        fcntl.ioctl(self.fd, termios.TIOCSWINSZ,
                    struct.pack('HHHH', args.rows, args.columns, *pixels))
        buf = b''
        sent = 0
        start = last = time.time()
        if args.paste:
            os.write(self.fd, ''.join(line + '\r' for line in lines).encode())
            sent = len(lines)
        while time.time() - start < args.timeout:
            readable, _, _ = select.select([self.fd], [], [], 0.2)
            if readable:
                try:
                    data = os.read(self.fd, 65536)
                except OSError:
                    break
                if not data:
                    break
                buf = self.consume(buf + data)
                last = time.time()
            elif time.time() - last > args.idle:
                if sent >= len(lines):
                    break
                os.write(self.fd, (lines[sent] + '\r').encode())
                sent += 1
                last = time.time()
        self.text += buf
        try:
            os.close(self.fd)
        except OSError:
            pass

    # -- report ----------------------------------------------------------------

    def report(self):
        args = self.args
        text = self.text.decode('utf-8', 'replace')
        for entry in self.log:
            print(entry)
        cells = {}
        for m in CELLS.finditer(text):
            cells.setdefault(m.group(1), []).append(m.group(2).count(PLACEHOLDER))
        for colour, rows in cells.items():
            print('placeholders colour %s: %d rows of %s cells'
                  % (colour, len(rows), '/'.join(str(n) for n in sorted(set(rows)))))
        if args.show_text:
            print('--- text ---')
            print(re.sub(PLACEHOLDER + r'[̀-\U0001D244]*', '#', text))

        failures = []
        for k, size, problem in self.images:
            if problem is not None:
                failures.append('image %s: %s' % (k['i'], problem))
        if args.expect_images is not None and len(self.images) != args.expect_images:
            failures.append('expected %d images, got %d' % (args.expect_images, len(self.images)))
        if args.expect_transmission is not None:
            got = {'shm' if k.get('t') == 's' else 'direct' for k, _, _ in self.images}
            if got != {args.expect_transmission}:
                failures.append('expected transmission %s, got %s'
                                % (args.expect_transmission, sorted(got) or 'none'))
        plain = re.sub(r'\x1b\[[0-9;?]*[A-Za-z]|\x1b\(B', '', text)
        for pattern in args.expect_text:
            if not re.search(pattern, plain):
                failures.append('text not found: %s' % pattern)
        left = [f for f in os.listdir('/dev/shm') if f.startswith('kg-')] \
            if os.path.isdir('/dev/shm') else []
        if left:
            failures.append('shared memory objects left behind: %s' % ', '.join(left))
        for failure in failures:
            print('FAILED: ' + failure)
        return 1 if failures else 0


def main():
    terminal = Terminal(parse_args())
    terminal.run()
    sys.exit(terminal.report())


if __name__ == '__main__':
    main()
