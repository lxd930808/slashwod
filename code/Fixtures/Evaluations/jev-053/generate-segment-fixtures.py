#!/usr/bin/env python3
"""只从只读参考脚本抽取 v2 函数和常量，不执行其中真实数据读取或网络调用。"""
import argparse
import ast
import hashlib
import json
import re
from pathlib import Path
from segments import normalize, segment_indices
from probe import HERE

parser = argparse.ArgumentParser()
parser.add_argument('--reference', type=Path, required=True)
args = parser.parse_args()
raw = args.reference.read_bytes()
module = ast.parse(raw)
names = {'TITLE', 'FORMAT', 'END'}
selected = [n for n in module.body if
            (isinstance(n, ast.Assign) and any(isinstance(t, ast.Name) and t.id in names for t in n.targets))
            or (isinstance(n, ast.FunctionDef) and n.name == 'segments_rule2')]
assert len(selected) == 4
ns = {'re': re, 'records': {'fictional': {'jev': {'answers': {}}}}}
exec(compile(ast.Module(body=selected, type_ignores=[]), '<reference-v2>', 'exec'), ns)

cases = []
def add(name, lines, note=''):
    canonical = [normalize(t) for t in lines]
    plan = dict(id='fictional', sources=[dict(id=str(i), text=t) for i, t in enumerate(canonical)])
    expected = [[int(i) for i in rows] for rows in ns['segments_rule2'](plan)]
    assert segment_indices([dict(text=t) for t in lines]) == expected, name
    cases.append(dict(id=name, lines=lines, referenceLines=canonical, expected=expected, note=note))

titles = ['WOD', 'WOD 2:', '力量', '力量与技巧：', '技巧', '辅助训练', '辅助', '素质练习', '素质',
          'ACCESSORIES', 'strength', 'skill', 'conditioning', 'metcon', '测试']
formats = ['AMRAP 7', '训练 EMOM 9', '计时完成', '3轮', '3 轮完成', '1 round', '4 rounds',
           '5 rounas tor time', '2 rouna', '6分钟循环', '21-15-9', '15 - 12 - 9 - 6',
           '4组', '4 組：每组3次', '5组, 每组4次', '3组，休息60秒', 'For Time', 'f0r t1me', 't0r tlme']
endings = ['时间上限12分钟', '关门时间 9分钟', '限时10分钟', 'TimeCap 8', 'TIME CAP 7', 'TC: 6']
for i, title in enumerate(titles):
    add(f'title-{i}', ['前蹲3次', title, '划船200米'])
for i, fmt in enumerate(formats):
    add(f'format-{i}', ['前蹲3次', fmt, '划船200米'])
for i, end in enumerate(endings):
    add(f'end-{i}', ['AMRAP 8', '划船200米', end, '平板支撑30秒', '休息30秒'])
add('modifiers', ['力量', '前蹲3次', 'EVERY 2 MINS', '15分钟窗口内', '时限内完成', '10 min window', '12 mins window', '后蹲3次'])
add('negative-structures', ['前蹲3次', '5组每组3次', '21-15', '3 roundstone', 'WOD 的说明', '技能：前蹲', '热身'])
add('consecutive-starts', ['前蹲3次', 'WOD 1', 'EMOM 12', '3轮', '21-15-9', '波比跳', '力量', '技巧', '硬拉3次'])
add('end-and-consecutive-start', ['AMRAP 8', '波比跳', 'TC: 8', 'WOD', 'EMOM 6', '划船200米'])
add('start-is-also-end', ['前蹲3次', 'AMRAP 8 限时8分钟', '波比跳', '划船200米'], '记录参考行为：上一行已是段开头，结束信号不在紧接行重复切段。')
add('normalization', ['前蹲3次', '  ＷＯＤ　２ ：  ', 'ＥＭＯＭ　８', '波比跳', 'ＴＣ ： ８', '平板支撑30秒'])
add('unheaded-english-wod-current-behavior', ['测试 1RM', 'Back Squat', 'Find a heavy single', '10 Burpees', '200 m Run'],
    '记录现状：英文 WOD 没有开头行时并入前一力量段；不能为通过测试改变 v2 规则。')
add('empty', [])
path = HERE/'segment-cases.json'
path.write_text(json.dumps(dict(referenceSHA256=hashlib.sha256(raw).hexdigest(),
    provenance='只执行参考 segments_rule2 与 TITLE/FORMAT/END；仅虚构输入。归一化样例先使用 referenceLines 再交参考函数。',
    cases=cases), ensure_ascii=False, indent=2)+'\n')
print(f'{len(cases)} fictional cases generated and Python mirror matched')
