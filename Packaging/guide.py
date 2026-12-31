from pathlib import Path
from base64 import b64encode
import sys
root=Path(__file__).resolve().parents[1]/'Extension/Chromium'
html=(root/'help.html').read_text()
for css in ['popup.css','help.css']:
 html=html.replace('<link rel="stylesheet" href="'+css+'">','<style>\n'+(root/css).read_text()+'\n</style>')
html=html.replace('src="icon48.png"', 'src="data:image/png;base64,'+b64encode((root/'icon48.png').read_bytes()).decode()+'"')
html=html.replace('浏览器扩展安装说明','安装ABC下载和浏览器扩展').replace('第一次使用时，先在 Mac 上安装应用，再按浏览器选择步骤。','应用 1.5.2 · 扩展 1.3.0 · 适用于配备 Apple 芯片、运行 macOS 14 或更高版本的 Mac。仅使用下载管理器时，完成第 1 步即可。')
html=html.replace('请保留整个文件夹。','请保留整个文件夹。磁盘映像里的「浏览器扩展」可作手动备份，请勿直接从磁盘映像加载。')
html=html.replace('</main>','''<p style="margin-top:18px;font-size:12px">本机签名版本，未经 Apple 公证。浏览器安装参考
<a href="https://developer.chrome.com/docs/extensions/get-started/tutorial/hello-world">Chrome</a> ·
<a href="https://learn.microsoft.com/en-us/microsoft-edge/extensions-chromium/getting-started/extension-sideloading">Edge</a> ·
<a href="https://extensionworkshop.com/documentation/develop/temporary-installation-in-firefox/">Firefox</a></p></main>''')
Path(sys.argv[1]).write_text(html)
