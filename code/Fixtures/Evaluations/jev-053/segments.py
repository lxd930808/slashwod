"""Swift JevSegmenter 的离线镜像；词表与 App 共用，参考差异由固定虚构集回放检查。"""
import json
import re
import unicodedata
from probe import CODE


def normalize(text):
    return ' '.join(unicodedata.normalize('NFKC', text).lower().split())


def rules():
    return json.loads((CODE / 'Prompts/segment-rules.zh.json').read_text())


def pattern(word):
    return r'\s*'.join(re.escape(p) for p in normalize(word).split())


def is_title(text, vocabulary=None):
    vocabulary = vocabulary or rules()
    for word in vocabulary['段标题']:
        word = normalize(word).strip(': ')
        suffix = r'\s*\d*' if word == 'wod' else ''
        if re.search('^' + pattern(word) + suffix + r'\s*:?$', normalize(text)):
            return True
    return False


def segment_indices(sources, vocabulary=None):
    vocabulary = vocabulary or rules()
    fixed = (r'\d+\s*(轮|rounds?\b|rounas?\b)|\d+\s*分钟循环'
             r'|^\d+(\s*-\s*\d+){2,}$|^\d+\s*[组組]\s*([:,].*)?$|[ft][o0]r\s*t[i1l]me')
    endings = []
    for word in vocabulary['段结尾']:
        word = normalize(word)
        endings.append('^' + pattern(word[:-1].strip()) + r'\s*:' if word.endswith(':') else pattern(word))
    result, previous_start, previous_end = [], False, False
    for i, source in enumerate(sources):
        text = normalize(source['text'])
        start = bool(is_title(text, vocabulary) or re.search(fixed, text)
                     or any(re.search(pattern(w), text) for w in vocabulary['训练格式']) or previous_end)
        if not result or (start and not previous_start):
            result.append([])
        result[-1].append(i)
        previous_start, previous_end = start, bool(re.search('|'.join(endings), text))
    return result


def state_segments(sources):
    return [dict(segment=str(i), sourceIDs=[sources[j]['id'] for j in rows])
            for i, rows in enumerate(segment_indices(sources))]
