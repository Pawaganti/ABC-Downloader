"""Offline component check in a fresh temporary home, with synthetic media."""
import os
import tempfile


def run():
    # No previously saved accounts, history, or URL arguments are used.
    with tempfile.TemporaryDirectory(prefix='abc-check-') as home:
        os.environ.update(QT_QPA_PLATFORM='offscreen',HOME=home,NO_PROXY='127.0.0.1,localhost')
        import sys, traceback, time, subprocess, json
        from pathlib import Path
        from threading import Thread
        from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
        from . import abc_mac
        abc_mac.configure()
        from . import gui, core
        from PySide6.QtCore import QTimer
        import zxingcpp, segno, yt_dlp, yt_dlp_ejs, curl_cffi
        samples = Path(home)/'test'
        samples.mkdir()
        subprocess.run([str(abc_mac.HELPERS/'ffmpeg'),'-nostdin','-v','error','-f','lavfi','-i',
                        'color=size=320x180:rate=24:duration=2','-f','lavfi','-i','sine=duration=2',
                        '-c:v','libx264','-preset','ultrafast','-g','24','-c:a','aac','-f','hls',
                        '-hls_time','1','-hls_playlist_type','vod','test.m3u8'],cwd=samples,check=True,timeout=15)
        class Handler(SimpleHTTPRequestHandler):
            def __init__(self, *args, **kwargs):
                super().__init__(*args,directory=str(samples),**kwargs)
            def log_message(self,*args): pass
        with ThreadingHTTPServer(('127.0.0.1',0),Handler) as server:
            Thread(target=server.serve_forever,daemon=True).start()
            app=gui.setup_app(['ABC下载'])
            def hook(*errors):
                traceback.print_exception(*errors)
                os._exit(3)
            sys.excepthook=hook
            win=gui.MainWindow()
            win.settings.notify_done=False
            win.settings.save_subs=False
            win._check_core_update=lambda:None
            win.show()
            began=time.monotonic()
            completed=[]
            def poll():
                if time.monotonic()-began>45 or win.pan.error:
                    raise RuntimeError('Drive or playback check timed out '+win.pan.error)
                if not win.pan.tasks_loaded: return
                if not win.rows:
                    if not win.pan.detect('https://pan.quark.cn/s/123456789abc'):
                        raise RuntimeError('Offline share detection failed')
                    if not abc_mac.ICON.is_file() or (hasattr(win.hero_spark, '_logo') and win.hero_spark._logo.isNull()):
                        raise RuntimeError('Missing icon')
                    win.composer.edit.setPlainText(f'http://127.0.0.1:{server.server_port}/test.m3u8')
                    win._parse_input()
                    return
                token,row=next(iter(win.rows.items()))
                if row.state=='error': raise RuntimeError(row.error)
                if row.state!='ok' or not row.combo:return
                if not win.manager.tasks:
                    if not win._download_row(token,quiet=True): raise RuntimeError('No selection')
                    return
                task=win.manager.tasks[0]
                if task.status==core.FAILED:raise RuntimeError(task.error)
                if task.status!=core.DONE:return
                path=Path(task.filepath)
                if path.suffix!='.mp4' or Path(home) not in path.parents:raise RuntimeError('Invalid output')
                probe = subprocess.check_output([str(abc_mac.HELPERS/'ffprobe'),'-v','error','-show_entries',
                        'stream=codec_type,width,height','-of','json',str(path)],timeout=8)
                streams=json.loads(probe)['streams']
                if {s['codec_type'] for s in streams}!={'video','audio'}: raise RuntimeError('Bad remux')
                completed.append(True)
                print('PASS bundled Qt GUI, QR imports, drive engine, offline detection, parsing and HLS -> MP4 with audio and video',flush=True)
                timer.stop()
                win.close()
            timer=QTimer(win,interval=200)
            timer.timeout.connect(poll)
            timer.start()
            app.exec()
            server.shutdown()
            return 0 if completed else 4
