#!/usr/bin/env python3
"""已确认课表评估；备份只读，输出固定在当前 worktree 的 Git 忽略目录。"""
import argparse
import json
import statistics
from collections import Counter
import subprocess
from datetime import datetime, timezone
from pathlib import Path
import evaluate
from probe import CODE
from segments import segment_indices, is_title

PARTS = ['strengthAndSkill', 'wod', 'conditioning']
OUT = CODE.parent / '手机导出数据/eval-053/round3'


def extract(backup):
    # 只提取参考 run_real.py 指定的已确认训练快照文字和本地评分所需类别。
    # 不复制整个备份或 snapshot，不传 personalProfile、能力、心率、热量或建议。
    data = json.loads(backup.read_text())
    plans, seen = [], set()
    for training in data['contents']['trainings']:
        content = training['startSnapshot']['content']
        key = tuple(content.get(p, {}).get('text', '') for p in PARTS)
        if key in seen:
            continue
        seen.add(key)
        sources, truth = [], {}
        for part in PARTS:
            value = content.get(part)
            if not value:
                continue
            for line in value['text'].splitlines():
                if line.strip():
                    sid = str(len(sources))
                    sources.append(dict(id=sid, occurrence=sid, text=line.strip(), unitStatus=value['unitStatus']))
                    truth[sid] = part
        if sources:
            plans.append(dict(id=f'plan{len(plans):02d}', sources=sources, truth=truth))
    return plans


def report(plans, records):
    correct = wrong = omitted = segment_correct = valid = rows_total = segments_total = associated = unique = candidates = 0
    durations, costs = [], []
    omission_reasons = Counter()
    for plan in plans:
        record = records[plan['id']]['jev']
        sources = plan['sources']
        segments = segment_indices(sources)
        segments_total += len(segments)
        by_row = {row: i for i, rows in enumerate(segments) for row in rows}
        try:
            output = evaluate.validated_output(record['output'], sources)
            record['validatorAccepted'] = True
            valid += 1
        except (AssertionError, KeyError, TypeError):
            output = dict(groups=[], movements=[])
            record['validatorAccepted'] = False
        record['effectiveOutput'] = output
        actual = evaluate.included(output)
        for i, source in enumerate(sources):
            truth = plan['truth'][source['id']]
            predicted = actual.get(source['id'], 'omit')
            rows_total += 1
            correct += predicted == truth
            omitted += predicted == 'omit'
            if predicted == 'omit':
                answers = record.get('answers', {})
                reason = ('pureTitle' if is_title(source['text']) else
                          'lineOmit' if answers.get(f'omit_{i}', {}).get('choice') == 'omit' else
                          'bilingual' if answers.get(f'bilingual_dup_{i}', {}).get('noul', 0) >= evaluate.DUP else
                          'segmentOmitOrFailure')
                omission_reasons[reason] += 1
            wrong += predicted != 'omit' and predicted != truth
            # 与参考 98.8% 同口径：段答案直接沿用到各行，尚未逐行省略/双语去重。
            segment_correct += record.get('answers', {}).get(f'segment_{by_row[i]}', {}).get('choice') == truth
        for movement in output['movements']:
            associated += 1
            unique += len(movement['movementIDs']) == 1
            candidates += len(movement['movementIDs']) > 1
        durations.append(sum(c['seconds'] for c in record['calls']))
        costs.extend(c.get('response', {}).get('usage', {}).get('cost', 0) or 0 for c in record['calls'])
    return dict(plans=len(plans), rows=rows_total, segments=segments_total, validatorAccepted=valid,
        final=dict(correct=correct, wrong=wrong, omitted=omitted, accuracy=correct/rows_total, omissionReasons=dict(omission_reasons)),
        segmentOnly=dict(correct=segment_correct, accuracy=segment_correct/rows_total),
        movementCounts=dict(associated=associated, unique=unique, candidates=candidates, truthAvailable=False),
        jevMedianSeconds=statistics.median(durations), costUSD=sum(costs),
        historical=dict(jevLineAccuracy=.788, referenceV2Accuracy=.988, qwenAccuracy=.761))


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('backup', type=Path, help='只读备份 JSON 路径；不接受密钥参数')
    parser.add_argument('--live', action='store_true', help='显式发送提取的课表文字及公开动作目录；否则只重算已有响应')
    args = parser.parse_args()
    if not OUT.resolve().is_relative_to(CODE.parent.resolve()):
        raise RuntimeError('输出目录不得指向 worktree 外')
    subprocess.run(['git', 'check-ignore', '--quiet', str(OUT/'records.json')], cwd=CODE.parent, check=True)
    OUT.mkdir(parents=True, exist_ok=True)
    plans = extract(args.backup)
    if not plans:
        raise RuntimeError('备份没有可评估的已确认课表')
    path = OUT/'records.json'
    if args.live:
        (OUT/'plans.json').write_text(json.dumps(plans, ensure_ascii=False, indent=2)+'\n')
        records = {}
        for plan in plans:
            result = evaluate.live_pair(dict(sources=plan['sources']))
            records[plan['id']] = result
            path.write_text(json.dumps(records, ensure_ascii=False, indent=2)+'\n')
            print(plan['id'], 'failed' if result['jev'].get('failure') else 'ok', flush=True)
        (OUT/'run.json').write_text(json.dumps(dict(date=datetime.now(timezone.utc).isoformat(),
            sha256=evaluate.input_hashes(), questions_per_batch=evaluate.QUESTIONS_PER_BATCH, qwen_timeout_seconds=evaluate.QWEN_TIMEOUT), indent=2)+'\n')
    else:
        if plans != json.loads((OUT/'plans.json').read_text()):
            raise RuntimeError('输入课表与既有评估不同；请显式重新评估')
        records = json.loads(path.read_text())
    for plan in plans:
        evaluate.apply_merge(plan, records[plan['id']])
    hybrid = evaluate.association_summary(plans, records)
    summary = report(plans, records)
    summary['hybrid'] = hybrid
    path.write_text(json.dumps(records, ensure_ascii=False, indent=2)+'\n')
    (OUT/'summary.json').write_text(json.dumps(summary, ensure_ascii=False, indent=2)+'\n')
    print(json.dumps(summary, ensure_ascii=False, indent=2))


if __name__ == '__main__':
    main()
