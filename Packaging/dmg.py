import os
root = os.path.abspath(defines["stage"])
app = os.path.join(root, 'ABC下载.app')
files = [app, os.path.join(root, '安装说明.html'), os.path.join(root, '浏览器扩展')]
symlinks = {'Applications': '/Applications'}
window_rect = ((180, 130), (720, 486))
icon_locations = {'ABC下载.app': (178, 169), 'Applications': (542, 169),
                  '安装说明.html': (178, 392), '浏览器扩展': (542, 392)}
icon_size = 78
text_size = 13
hide_extensions = ['安装说明.html']
background = os.path.join(root, 'installer.png')
icon = os.path.join(app, 'Contents/Resources/AppIcon.icns')
format = 'UDZO'
filesystem = 'HFS+'
show_toolbar = False
show_status_bar = False
show_tab_view = False
show_pathbar = False
show_sidebar = False
default_view = 'icon-view'
