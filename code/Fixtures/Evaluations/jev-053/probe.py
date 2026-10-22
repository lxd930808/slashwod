#!/usr/bin/env python3
"""053 虚构课表的真实接口探针；不输出请求头、凭证或原始错误正文。"""
import json
import re
import time
import ssl
import urllib.request
import urllib.error
from pathlib import Path

HERE = Path(__file__).resolve().parent
CODE = HERE.parents[2]
ENDPOINT = 'https://openrouter.ai/api/alpha/decisions'
MODEL = 'typesafe/jev-1.13'


def config(name):
    # 仅此文件；不接受环境变量、命令行密钥或其他目录 fallback。
    text = (CODE / 'Config/Secrets.xcconfig').read_text()
    match = re.search(r'^\s*' + re.escape(name) + r'\s*=\s*(.*?)\s*$', text, re.M)
    if not match or not match[1] or match[1] == 'LOCAL_ONLY_REPLACE_ME':
        raise RuntimeError('本机配置缺少所需项：' + name)
    return match[1]


def catalog():
    rows = json.loads((CODE / 'SlashWODCore/Sources/SlashWODCore/Abilities/Resources/movements.json').read_text())
    return [dict(id=r['id']['rawValue'], chineseName=r['chineseName'], englishName=r['englishName'], aliases=r['aliases'])
            for r in rows if not r.get('recordingRestriction')]


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


def post(endpoint, key_name, body, timeout=60):
    req = urllib.request.Request(endpoint, data=json.dumps(body, ensure_ascii=False).encode(),
                                 headers={'Authorization': 'Bearer ' + config(key_name), 'Content-Type': 'application/json'})
    start = time.monotonic()
    try:
        with urllib.request.build_opener(NoRedirect(), urllib.request.HTTPSHandler(context=ssl.create_default_context(cafile="/etc/ssl/cert.pem"))).open(req, timeout=timeout) as response:
            raw = response.read(2_097_153)
            if len(raw) > 2_097_152:
                return dict(status='oversized', seconds=time.monotonic()-start)
            result = json.loads(raw)
            # 保留成功决策与 usage；从不保存服务错误，避免错误回显请求头。
            if 'error' in result:
                return dict(status='provider_error', seconds=time.monotonic()-start)
            return dict(status=200, seconds=time.monotonic()-start, response=result)
    except urllib.error.HTTPError as error:
        raw = error.read(8192)
        # 只保留已知错误类型，不打印或落盘任何供应商错误正文。
        limit = 'max_tokens_exceeded' if b'max_tokens_exceeded' in raw else None
        return dict(status=error.code, seconds=time.monotonic()-start, limit=limit)
    except Exception:
        return dict(status='transport_error', seconds=time.monotonic()-start)


def probe(count):
    choices = {m['id']: ' / '.join([m['chineseName'], m['englishName']] + m['aliases']) for m in catalog()}
    choices['none'] = '没有匹配动作；只有次数、标题、休息或条件。'
    questions = {'movement': dict(type='choice', instructions='来源 s1 是什么动作？只依据课表原文选择。', criteria=choices)}
    for i in range(count - 1):
        questions['part_' + str(i)] = dict(type='choice', instructions='来源 s1 应归入哪一类正式训练？', criteria={
            'strengthAndSkill': '力量和技巧练习', 'wod': '计时或计分的 WOD', 'conditioning': '单独的素质补充训练', 'omit': '标题、状态栏、热身'})
    result = post(ENDPOINT, 'SLASHWOD_OPENROUTER_API_KEY', dict(model=MODEL,
                  state={'sources': [dict(id='s1', occurrence='s1', text='力量：前蹲 4组×4次 50 kg，组间休息90秒')]}, questions=questions))
    if 'response' in result:
        response = result['response']
        answers = response['answers']
        counts = {}
        for name, answer in answers.items():
            if name.startswith('part_'):
                choice = answer['choice']
                counts[choice] = counts.get(choice, 0) + 1
        result['response'] = dict(model=response['model'], usage=response['usage'],
            answered=len(answers), movement=answers.get('movement'), part_choice_counts=counts)
    result['question_count'] = count
    result['choice_count'] = len(choices)
    return result


if __name__ == '__main__':
    import argparse
    parser = argparse.ArgumentParser()
    parser.add_argument('counts', nargs='*', type=int, default=[2, 32, 64, 128])
    args = parser.parse_args()
    path = HERE / 'probe-results.json'
    results = json.loads(path.read_text()) if path.exists() else []
    for count in args.counts:
        result = probe(count)
        results.append(result)
        path.write_text(json.dumps(results, ensure_ascii=False, indent=2) + '\n')
        summary = {k: v for k, v in result.items() if k != 'response'}
        response = result.get('response', {})
        summary['usage'] = response.get('usage')
        summary['answered'] = response.get('answered', 0)
        print(json.dumps(summary, ensure_ascii=False), flush=True)
