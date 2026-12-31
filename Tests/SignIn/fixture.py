"""Loopback-only sign-in fixture with two simulated website callback outcomes."""
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from threading import Thread
import subprocess, sys

work = "/work?item=721&from=album%2Fday&mode="
visits = []
page = """<!doctype html><meta charset=utf-8><title>作品</title>
<div role="dialog"><span>待确认</span><iframe src="/frame"></iframe></div>
<script>
const frame = document.querySelector('iframe');
addEventListener('message', event => {
  if (event.origin !== location.origin || event.source !== frame.contentWindow) return;
  if (event.data === 'ready') document.title = '待确认';
  if (event.data !== 'ok') return;
  if (new URLSearchParams(location.search).get('mode') === 'normal') {
    document.querySelector('[role=dialog]').remove();
    document.title = '正常回调已登录';
  } else {
    document.querySelector('span').textContent = document.title = '正在登录';
  }
});
</script>"""
frame = """<!doctype html><script>
addEventListener('message', async event => {
  if (event.origin !== location.origin || event.source !== parent || event.data !== 'confirm') return;
  const response = await fetch('/confirm', {method:'POST'});
  if (response.ok) parent.postMessage('ok', location.origin);
});
parent.postMessage('ready', location.origin);
</script>"""

class Site(BaseHTTPRequestHandler):
    def log_message(self, *args): pass
    def respond(self, text, signing_in=False):
        data = text.encode()
        self.send_response(200)
        self.send_header('Content-Type','text/html; charset=utf-8')
        self.send_header('Cache-Control','no-store')
        self.send_header('Content-Security-Policy',"default-src 'self'; script-src 'unsafe-inline'")
        if signing_in:
            self.send_header('Set-Cookie','fixture=accepted; SameSite=Strict; HttpOnly; Path=/')
        self.send_header('Content-Length',str(len(data)))
        self.end_headers()
        self.wfile.write(data)
    def do_GET(self):
        if self.path == '/frame':
            self.respond(frame)
        elif self.path in (work+'stuck', work+'normal'):
            signed = 'fixture=accepted' in self.headers.get('Cookie','')
            visits.append((self.path,signed))
            self.respond('<!doctype html><title>作品已登录</title>' if signed else page)
        else:
            self.send_error(404)
    def do_POST(self):
        if self.path == '/confirm': self.respond('ok',signing_in=True)
        else: self.send_error(404)

with ThreadingHTTPServer(('127.0.0.1',0),Site) as server:
    Thread(target=server.serve_forever,daemon=True).start()
    try:
        subprocess.run([sys.argv[1],'http://127.0.0.1:%d'%server.server_port],check=True,timeout=35)
        assert visits[:2] == [(work+'stuck', False),(work+'stuck', True)], visits
        assert (work+'normal',False) in visits, visits
        print("PASS same URL confirmed by loopback site, then fresh session")
    finally:
        server.shutdown()
