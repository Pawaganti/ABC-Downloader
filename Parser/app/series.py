"""Carry the playlist position through selection, parallel parsing and restart."""
import os
import re
import unicodedata


def integer(value):
    try:
        n = int(value)
        return n if 0 < n <= 9999999 else 0
    except (TypeError, ValueError, OverflowError):
        return 0


def component(title, limit=150):
    text = unicodedata.normalize('NFC', str(title or ''))
    text = re.sub(r'[\x00-\x1f\x7f/\\:*?"<>|]+', ' ', text)
    text = ' '.join(text.split()).strip(' .')
    return text.encode()[:limit].decode('utf8', 'ignore').strip(' .') or '未命名合集'


def name(col):
    src = next((x for x in col.get('sources', []) if x.get('key') == col.get('source')), {})
    title = src.get('title') or col.get('title') or col.get('uploader') or src.get('label')
    if str(title).startswith('Uploads from '):
        title = title[len('Uploads from '):]
    return component(title)


def episodes(col, entries=None):
    entries = col.get('entries') or [] if entries is None else entries
    folder = name(col)
    nums = [integer(e.get('no')) or integer(e.get('position')) or i for i, e in enumerate(entries, 1)]
    width = max(2, len(str(max(nums, default=1))))
    labels = set()
    result = []
    for i, (e, n) in enumerate(zip(entries, nums), 1):
        prefix = f'第{n:0{width}d}集'
        if integer(e.get('p')):
            prefix += f' P{integer(e["p"]):02d}'
        if prefix in labels:
            prefix += f' ({i})'
        labels.add(prefix)
        result.append(dict(e, series={'folder':folder, 'prefix':prefix}))
    return result


def valid(item):
    if not isinstance(item, dict) or not isinstance(item.get('folder'), str):
        return None
    if item['folder'] != component(item['folder']) or not re.fullmatch(
            r'第[0-9]{2,7}集(?: P[0-9]{2,7})?(?: \([0-9]+\))?', str(item.get('prefix', ''))):
        return None
    return {'folder':item['folder'], 'prefix':item['prefix']}


def title(video):
    data = valid(getattr(video, 'series', None))
    return data['prefix'] + ' ' + video.title if data else video.title


def template(task, tmpl):
    data = valid(getattr(task.video, 'series', None))
    if not data:
        return tmpl
    folder = os.path.join(task.out_dir, data['folder'])
    if os.path.islink(folder):
        raise ValueError('合集目录不能是符号链接，请更换保存位置。')
    # Keep each numbered collection directly under the chosen base directory.
    return os.path.join(data['folder'].replace('%','%%'), data['prefix'] + ' ' + tmpl)
