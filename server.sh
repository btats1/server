#!/bin/bash
# BTATS server: phone (RTMP) -> page with game video + alert -> TikTok
# Ubuntu 24.04, x86_64. Run as root:  bash server.sh
set -e

if [ "$1" != run ]; then
  apt-get update
  apt-get install -y xvfb pulseaudio pulseaudio-utils ffmpeg python3 curl openssl
  curl -fsSLo /tmp/chrome.deb https://dl.google.com/linux/direct/google-chrome-stable_current_amd64.deb
  apt-get install -y /tmp/chrome.deb
  id btats >/dev/null 2>&1 || useradd -m btats
  curl -fsSL https://github.com/bluenviron/mediamtx/releases/download/v1.22.1/mediamtx_v1.22.1_linux_amd64.tar.gz | tar -xz -C /usr/local/bin mediamtx
  if command -v ufw >/dev/null; then ufw allow 1935/tcp; ufw allow 8899/tcp; fi
  install -m 755 "$0" /home/btats/server.sh
  exec runuser -u btats -- bash /home/btats/server.sh run
fi

cd /home/btats
[ -f phone.key ] || openssl rand -hex 8 > phone.key
PHONE_KEY=$(cat phone.key)
read -rp  "TikTok/Restream Server URL: " TT_URL
read -rsp "Stream Key (paste ONCE, hidden): " TT_KEY; echo
[ -f layout.json ] || echo '[]' > layout.json

cat > mtx.yml <<YML
rtsp: false
webrtc: false
srt: false
moq: false
rtmp: true
rtmpAddress: :1935
hls: true
hlsAddress: 127.0.0.1:8888
paths:
  live/$PHONE_KEY:
YML

cat > page.html <<HTML
<!doctype html><body style="margin:0;background:#000;overflow:hidden">
<iframe allow="autoplay" style="position:absolute;border:0;width:1920px;height:1080px"
  src="http://127.0.0.1:8888/live/$PHONE_KEY/?controls=false&muted=false&autoplay=true"></iframe>
<script>
const boxes = new Map();
async function update() {
  const list = await (await fetch('/layout', { cache: 'no-store' })).json();
  for (const [id, f] of boxes) if (!list.some((o) => o.id + o.url === id)) { f.remove(); boxes.delete(id); }
  for (const o of list) {
    let f = boxes.get(o.id + o.url);
    if (!f) {
      f = document.createElement('iframe'); f.allow = 'autoplay'; f.src = o.url;
      document.body.append(f); boxes.set(o.id + o.url, f);
    }
    const w = o.w * 1920, h = o.h * 1080, s = Math.min(w / 1280, h / 720);
    f.style.cssText = 'position:absolute;border:0;width:1280px;height:720px;background:transparent;color-scheme:dark;transform-origin:0 0;' +
      'left:' + (o.x * 1920 + (w - 1280 * s) / 2) + 'px;top:' + (o.y * 1080 + (h - 720 * s) / 2) + 'px;transform:scale(' + s + ');clip-path:inset(' + [o.ct, o.cr, o.cb, o.cl].map((c) => c * 100 + '%').join(' ') + ')';
  }
}
setInterval(() => update().catch(() => {}), 500);
// remove the frosted-glass blur some alert pages draw behind themselves
setInterval(() => { for (const f of document.querySelectorAll('iframe')) { try {
  const d = f.contentDocument;
  if (d && d.head && !d.getElementById('btats')) {
    const st = d.createElement('style'); st.id = 'btats';
    st.textContent = '*,*::before,*::after{backdrop-filter:none!important;-webkit-backdrop-filter:none!important}';
    d.head.append(st);
  }
} catch (e) {} } }, 500);
</script>
HTML

cat > web.py <<'WEB'
import http.server, json, sys
from urllib.parse import urlparse, parse_qs
KEY = sys.argv[1]
class H(http.server.BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def send(self, code, data=b'', kind='text/html'):
        self.send_response(code)
        self.send_header('Content-Type', kind)
        self.send_header('Content-Length', str(len(data)))
        self.end_headers()
        self.wfile.write(data)
    def do_GET(self):
        name = {'/': 'page.html', '/layout': 'layout.json'}.get(self.path)
        if not name: return self.send(404)
        self.send(200, open(name, 'rb').read(), 'application/json' if name.endswith('json') else 'text/html')
    def do_POST(self):
        u = urlparse(self.path)
        size = int(self.headers.get('Content-Length', 0))
        if u.path != '/layout' or parse_qs(u.query).get('key') != [KEY] or size > 100000:
            return self.send(403)
        try:
            items = json.loads(self.rfile.read(size))
            clean = [{'id': str(o['id']), 'url': str(o['url']), **{k: float(o[k]) for k in 'xywh'}, **{k: float(o.get(k, 0)) for k in ('cl', 'cr', 'ct', 'cb')}}
                     for o in items if str(o['url']).startswith('https://')]
        except Exception:
            return self.send(400)
        with open('layout.json', 'w') as f: json.dump(clean, f)
        print('Layout updated:', len(clean), 'box(es)', flush=True)
        self.send(200)
http.server.ThreadingHTTPServer(('0.0.0.0', 8899), H).serve_forever()
WEB

export XDG_RUNTIME_DIR=/tmp/btats-run DISPLAY=:99
mkdir -p -m 700 "$XDG_RUNTIME_DIR"
trap 'kill 0' EXIT
mediamtx mtx.yml &
python3 web.py "$PHONE_KEY" &
Xvfb :99 -screen 0 1280x720x24 -nocursor &
pulseaudio --start --exit-idle-time=-1
pactl load-module module-null-sink sink_name=mix >/dev/null
pactl set-default-sink mix

echo
if grep -qi microsoft /proc/version; then IP="<Windows IPv4 from ipconfig>"; else IP=$(curl -4 -s https://ifconfig.me); fi
echo "IN THE APP ->  Server URL: rtmp://$IP:1935/live"
echo "               Stream Key: $PHONE_KEY"
echo "Waiting for the phone..."
until curl -sfL "http://127.0.0.1:8888/live/$PHONE_KEY/index.m3u8" >/dev/null; do sleep 2; done

google-chrome --kiosk --test-type --disable-web-security --disable-site-isolation-trials --disable-features=IsolateOrigins,site-per-process --window-size=1920,1080 --force-device-scale-factor=0.6667 --window-position=0,0 --no-first-run \
  --autoplay-policy=no-user-gesture-required --user-data-dir=/home/btats/chrome \
  "http://127.0.0.1:8899/" >chrome.log 2>&1 &
sleep 8
echo "Sending to TikTok. Press Ctrl+C to stop."
ffmpeg -loglevel warning -stats \
  -thread_queue_size 512 -f x11grab -draw_mouse 0 -video_size 1280x720 -framerate 30 -i :99 \
  -thread_queue_size 512 -f pulse -i mix.monitor \
  -c:v libx264 -preset superfast -b:v 3500k -maxrate 3500k -bufsize 7000k -pix_fmt yuv420p -g 60 \
  -af aresample=async=1000 -c:a aac -b:a 160k -ar 44100 -f flv "${TT_URL%/}/$TT_KEY"
