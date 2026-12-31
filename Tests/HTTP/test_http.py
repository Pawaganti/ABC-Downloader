"""Local integration tests for HTTPTransfer. Run with python3 Tests/HTTP/test_http.py."""
import hashlib
import http.server
import json
from pathlib import Path
import re
import socket
import subprocess
import tempfile
import threading
import time

HERE = Path(__file__).resolve().parent
SOURCE = HERE.parent.parent / 'Sources' / 'HTTPTransfer.swift'
PAYLOAD = hashlib.shake_128(b'random-access-download').digest(5 * 1024 * 1024 + 59)
LOCK = threading.Lock()
STATE = {'expected':PAYLOAD, 'tag':'"abc"', 'peak':0, 'live':0, 'logs':[], 'once':False, 'switch':False}


class Handler(http.server.BaseHTTPRequestHandler):
    protocol_version = 'HTTP/1.1'

    def log_message(self, *args):
        pass

    def do_GET(self):
        route = self.path
        data = STATE['expected']
        marker = STATE['tag']
        if route == '/zero':
            data = b''
        if route in ('/slow','/slow-single'):
            data = data[:400000]
        requested = self.headers.get('Range', '')
        with LOCK:
            STATE['logs'].append((route, requested, self.headers.get('If-Range'),
                                  self.headers.get('Authorization'), self.headers.get('X-Private'),
                                  self.headers.get('Cookie')))
        if route in ('/redirect','/redirect-cross'):
            self.send_response(302)
            self.send_header('Location', '/regular' if route == '/redirect'
                             else 'http://127.0.0.1:%d/regular' % other.server_port)
            self.send_header('Content-Length', '0')
            self.end_headers()
            return
        if route == '/fail' or (requested and route == '/bad-probe'):
            self.send_response(403)
            self.send_header('Content-Length', '0')
            self.end_headers()
            return
        if route == '/zero':
            self.send_response(416)
            self.send_header('Content-Length','0')
            self.send_header('Content-Range','bytes */0')
            self.end_headers()
            return
        segment = requested and requested != 'bytes=0-0'
        if segment and route == '/switch':
            with LOCK:
                STATE['expected'] = data = PAYLOAD[::-1]
                STATE['tag'] = marker = '"def"'
                requested = ''
        if segment and route == '/rate-retry':
            with LOCK:
                if not STATE['once']:
                    STATE['once'] = True
                    self.send_response(503)
                    self.send_header('Content-Length','0')
                    self.end_headers()
                    return
        if route in ('/single','/slow-single','/chunked'):
            requested = ''
        lower, upper = 0, len(data)
        if requested:
            match = re.fullmatch(r'bytes=(\d+)-(\d+)', requested)
            assert match, requested
            lower, upper = int(match[1]), int(match[2]) + 1
            self.send_response(206)
            self.send_header('Content-Range','bytes %d-%d/%d' % (lower + (1 if segment and route == '/wrong' else 0), upper-1, len(data)))
        else:
            self.send_response(200)
        self.send_header('Content-Type', 'application/octet-stream')
        if route == '/chunked':
            self.send_header('Transfer-Encoding', 'chunked')
        else:
            self.send_header('Content-Length', str(upper - lower))
        if route == '/last-modified':
            self.send_header('Last-Modified', 'Thu, 03 Dec 2026 10:00:00 GMT')
        elif route != '/no-tag':
            self.send_header('ETag',marker)
        if route == '/single':
            self.send_header('Content-Disposition','attachment; filename="../a;test.zip"')
        else:
            self.send_header('Content-Disposition',"attachment; filename=unsafe.zip; filename*=UTF-8''%2F%2E%2E%2F%E8%BD%AF%E4%BB%B6%20A.zip")
        self.end_headers()
        if segment:
            with LOCK:
                STATE['live'] += 1
                STATE['peak'] = max(STATE['peak'],STATE['live'])
        try:
            for i in range(lower,upper,32768):
                if segment:
                    time.sleep(.006)
                block = data[i:min(i + 32768, upper)]
                if route == '/chunked':
                    block = ('%x\r\n'%len(block)).encode()+block+b'\r\n'
                self.wfile.write(block)
                if segment and route == '/disconnect':
                    with LOCK:
                        if not STATE['once']:
                            STATE['once'] = True
                            self.close_connection = True
                            self.connection.shutdown(socket.SHUT_RDWR)
                            return
            if route == '/chunked':
                self.wfile.write(b'0\r\n\r\n')
        except (BrokenPipeError,ConnectionResetError):
            pass
        finally:
            if segment:
                with LOCK:
                    STATE['live'] -= 1


class Server(http.server.ThreadingHTTPServer):
    request_queue_size = 64

    def handle_error(self, request, client_address):
        import sys
        if sys.exc_info()[0] not in [BrokenPipeError,ConnectionResetError]:
            super().handle_error(request, client_address)


def run(route, folder, connections=4, cap=0, pause=0, expected=None):
    endpoint = 'http://127.0.0.1:%d/%s' % (server.server_port,route)
    out = subprocess.check_output([str(exe),endpoint,str(folder),str(connections),str(cap),str(pause)],timeout=30)
    row = json.loads(out.decode())
    print(route, row,flush=True)
    assert row['calls'] == 1
    if pause:
        assert row['result'] == 'paused', row
    elif route == 'fail':
        assert '403' in row['result']
    else:
        assert row['result'] == 'transfer.part', row
        result = folder / row['result']
        data = STATE['expected'] if expected is None else expected
        assert row['total'] == len(data)
        assert result.read_bytes() == data, route + ' corrupted bytes'
        if route != 'zero':
            assert row['mime'] == 'application/octet-stream'
            assert row['name'] == ('a;test.zip' if route == 'single' else '软件 A.zip')
    return row


if __name__ == '__main__':
    with tempfile.TemporaryDirectory(dir=HERE) as tmp:
        root = Path(tmp)
        exe = root/'probe'
        subprocess.run(['swiftc','-swift-version','5','-target','arm64-apple-macosx14.0',
                        str(SOURCE),str(HERE/'main.swift'),'-o',str(exe)], check=True)
        server = Server(('127.0.0.1',0), Handler)
        other = Server(('127.0.0.1',0), Handler)
        for s in (server,other):
            threading.Thread(target=s.serve_forever,daemon=True).start()
        normal = run('regular', root/'normal')
        assert normal['slices'] == 4 and STATE['peak'] >= 2
        parallel = run('regular', root/'maximum', connections=32)
        assert parallel['slices'] == 32
        dynamic = run('regular', root/'dynamic', connections=8, cap=-1)
        assert .32 < dynamic['elapsed'] < 2.5
        for route in ['redirect','redirect-cross','wrong','bad-probe','chunked','single','disconnect','rate-retry']:
            STATE['logs'] = []
            STATE['once'] = False
            run(route,root/route)
            if route == 'redirect-cross':
                assert all(all(v is None for v in row[3:]) for row in STATE['logs'] if row[0] == '/regular'),STATE['logs']
        run('zero',root/'zero',expected=b'')
        run('fail',root/'fail')
        run('regular',root/'pre',pause=-1)
        for route in ('regular','last-modified','no-tag','regular'):
            state = root/'paused'
            run(route,state,pause=32768)
            if route == 'regular' and STATE['switch']:
                STATE.update(expected=PAYLOAD[::-1],tag='"def"')
            STATE['logs'] = []
            row = run(route,state,connections=2)
            if route != 'no-tag' and not (route == 'regular' and STATE['switch']):
                assert row['initial'] > 0
                assert all(row[2] for row in STATE['logs'][1:])
            else:
                assert row['initial'] == 0
            if route == 'regular':
                STATE['switch'] = True
        STATE.update(expected=PAYLOAD,tag='"abc"')
        run('switch',root/'switch')
        for route in ('slow','slow-single'):
            result = run(route,root/route,cap=320000,expected=STATE['expected'][:400000])
            assert 1.1 < result['elapsed'] < 3
        run('regular',root/'corrupted',pause=32768)
        (root/'corrupted'/'resume-v1.json').write_text('broken checkpoint')
        assert run('regular',root/'corrupted')['initial'] == 0
        server.shutdown()
        other.shutdown()
        print('All HTTP integration checks passed.')
