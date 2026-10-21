#!/usr/bin/env python3
"""只调用同目录固定的虚构样例；--live 显式运行，两供应商同输入；默认离线重算报告。"""
import argparse
import hashlib
import json
import statistics
from datetime import datetime, timezone
from probe import CODE, HERE, ENDPOINT, MODEL, catalog, post

ROWS_PER_BATCH = 8
T1, T2, LEAD = .90, .04, .30
DUP, SEGMENT = .80, .50


def questions(sources, indices):
    template = json.loads((CODE / 'Prompts/jev-parse-workout.zh.json').read_text())
    result = {}
    for i in indices:
        for name in ['part', 'movement', 'bilingual_dup', 'new_segment']:
            q = dict(template[name])
            q['instructions'] = q['instructions'].replace('{{SOURCE_ID}}', json.dumps(sources[i]['id'], ensure_ascii=False))
            q['criteria'] = dict(q['criteria'])
            if name == 'movement':
                q['criteria'].update({m['id']: ' / '.join([m['chineseName'], m['englishName']] + m['aliases']) for m in catalog()})
            result[f'{name}_{i}'] = q
    return result


def movement_ids(answer, t1=T1, t2=T2, lead=LEAD):
    ranked = sorted(answer['probabilities'].items(), key=lambda x: (-x[1], x[0]))
    first, second = ranked[0], ranked[1]
    if first[0] == 'none' or first[1] <= answer['probabilities']['none']:
        return []
    if first[1] >= t1 and first[1] - second[1] >= lead:
        return [first[0]]
    candidates = sorted(k for k, v in ranked if k != 'none' and v + 1e-9 >= t2)
    return candidates if len(candidates) > 1 else []


def assemble(sources, answers, t1=T1, t2=T2, lead=LEAD):
    groups, movements, seen = [], [], set()
    for i, source in enumerate(sources):
        if source['occurrence'] in seen:
            continue
        seen.add(source['occurrence'])
        indices = [j for j, s in enumerate(sources) if s['occurrence'] == source['occurrence']]
        parts = [answers[f'part_{j}']['choice'] for j in indices]
        part = next((p for p in parts if p != 'omit'), None)
        if not part:
            continue
        same = [sources[j] for j in indices]
        if len(same) > 1:
            duplicate = all(s['text'] == source['text'] and s['unitStatus'] == source['unitStatus'] for s in same)
            if duplicate and all(answers[f'bilingual_dup_{j}']['noul'] >= DUP for j in indices):
                continue
            groups.append(dict(part=part, sourceIDs=[s['id'] for s in same], decision='duplicate' if duplicate else 'candidates'))
            if not duplicate:
                continue
        else:
            if answers[f'bilingual_dup_{i}']['noul'] >= DUP:
                continue
            new = answers[f'new_segment_{i}']['noul'] >= SEGMENT
            if groups and not new and groups[-1]['part'] == part and groups[-1]['decision'] == 'keep':
                groups[-1]['sourceIDs'].append(source['id'])
            else:
                groups.append(dict(part=part, sourceIDs=[source['id']], decision='keep'))
        ids = movement_ids(answers[f'movement_{i}'], t1, t2, lead)
        if ids:
            movements.append(dict(sourceID=source['id'], movementIDs=ids))
    return dict(version=1, groups=groups, movements=movements)


def live(case, provider):
    sources = case['sources']
    if provider == 'jev':
        calls, answers = [], {}
        for start in range(0, len(sources), ROWS_PER_BATCH):
            result = post(ENDPOINT, 'SLASHWOD_OPENROUTER_API_KEY', dict(model=MODEL,
                state={'sources': [{k: s[k] for k in ['id', 'occurrence', 'text']} for s in sources]},
                questions=questions(sources, range(start, min(start+ROWS_PER_BATCH, len(sources))))))
            calls.append(result)
            if result['status'] != 200:
                return dict(calls=calls, failure=True)
            batch_answers = result['response'].pop('answers')
            result['question_names'] = sorted(batch_answers)
            answers.update(batch_answers)
        return dict(calls=calls, answers=answers, output=assemble(sources, answers))
    template = (CODE / 'Prompts/parse-workout.zh.txt').read_text()
    schema = (CODE / 'Prompts/Schemas/parse-workout.schema.json').read_text()
    model = 'qwen3.8-max'
    result = post('https://dashscope.aliyuncs.com/compatible-mode/v1/chat/completions',
        'SLASHWOD_BAILIAN_API_KEY', dict(model=model, stream=False, enable_thinking=False,
            response_format={'type': 'json_object'}, messages=[
                dict(role='system', content=template.replace('{{OUTPUT_SCHEMA}}', schema)),
                dict(role='user', content=json.dumps(dict(sources=sources, movements=catalog()), ensure_ascii=False, sort_keys=True))]))
    record = dict(calls=[result])
    try:
        choice = result['response']['choices'][0]
        assert choice['finish_reason'] == 'stop'
        record['output'] = json.loads(choice['message']['content'])
    except (KeyError, ValueError, AssertionError):
        record['failure'] = True
    return record


def validated_output(output, sources):
    # 与 Swift WorkoutParseValidator 对照回放测试，拒绝后不算可用结果。
    ids = [sid for group in output['groups'] for sid in group['sourceIDs']]
    by_id = {s['id']: s for s in sources}
    assert output['version'] == 1 and output['groups'] and len(ids) == len(set(ids)) and set(ids) <= set(by_id)
    retained = set()
    for g in output['groups']:
        rows = [by_id[i] for i in g['sourceIDs']]
        assert rows and g['part'] in ['strengthAndSkill', 'wod', 'conditioning']
        occurrences = {s['occurrence'] for s in rows}
        assert {s['id'] for s in sources if s['occurrence'] in occurrences} == set(g['sourceIDs'])
        if g['decision'] == 'keep':
            assert len(occurrences) == len(rows)
            retained.update(g['sourceIDs'])
        elif g['decision'] == 'duplicate':
            assert len(rows) > 1 and len(occurrences) == 1
            assert all(s['text'] == rows[0]['text'] and s['unitStatus'] == rows[0]['unitStatus'] for s in rows)
            retained.add(rows[0]['id'])
        else:
            assert g['decision'] == 'candidates' and len(rows) > 1
    allowed = {m['id'] for m in catalog()}
    merged = {}
    for m in output['movements']:
        merged.setdefault(m['sourceID'], set()).update(m['movementIDs'])
    movements = [dict(sourceID=sid, movementIDs=sorted(ids)) for sid, ids in merged.items()
                 if sid in retained and ids and ids <= allowed]
    return dict(version=1, groups=output['groups'], movements=movements)


def included(output):
    return {s: g['part'] for g in output['groups'] for s in g['sourceIDs']}


def report(cases, records):
    summary = {}
    lines = ['# 053 虚构集对比', '', '只评价固定虚构课表；单轮调用，阈值在 calibration 子集选择，holdout 独立列出。', '',
             '| 指标 | Jev 1.13 | qwen3.8-max |', '| --- | --- | --- |']
    for provider in ['jev', 'qwen']:
        counts = {k: [0, 0] for k in ['classification', 'bilingual', 'segments', 'top1', 'none_recall', 'candidate_exact']}
        durations, costs, estimates, failures, details = [], [], [], [], []
        for case in cases:
            record = records[case['id']][provider]
            if provider == 'jev' and 'answers' in record:
                record['output'] = assemble(case['sources'], record['answers'])
            output = record.get('output', dict(groups=[], movements=[]))
            try:
                output = validated_output(output, case['sources'])
                record['validatorAccepted'] = True
            except (AssertionError, KeyError, TypeError):
                record['validatorAccepted'] = False
                output = dict(groups=[], movements=[])
            record['effectiveOutput'] = output
            actual, expected = included(output), included(case['expected'])
            movements = {m['sourceID']: m['movementIDs'] for m in output['movements']}
            errors = []
            def add(metric, okay):
                counts[metric][0] += bool(okay)
                counts[metric][1] += 1
            for s in case['sources']:
                correct = actual.get(s['id'], 'omit') == expected.get(s['id'], 'omit')
                add('classification', correct)
                if not correct:
                    errors.append('classification:' + s['id'])
            for s in case.get('bilingualIDs', []):
                add('bilingual', (s in actual) == (s in expected))
            # 每份课表的完整组边界/decision/source 顺序，非含糊的“段数相同”。
            segment_ok = output['groups'] == case['expected']['groups']
            add('segments', segment_ok)
            if not segment_ok:
                errors.append('segments')
            for source, ids in case['movementTruth'].items():
                predicted = movements.get(source, [])
                if len(ids) == 1:
                    add('top1', predicted == ids)
                elif not ids:
                    add('none_recall', not predicted)
                else:
                    add('candidate_exact', set(predicted) == set(ids))
                if set(predicted) != set(ids):
                    errors.append('movement:' + source)
            calls = record['calls']
            durations.append(sum(c['seconds'] for c in calls))
            if record.get('failure') or not record['validatorAccepted']:
                failures.append(case['id'])
            for c in calls:
                u = c.get('response', {}).get('usage', {})
                if u.get('cost') is not None:
                    costs.append(u['cost'])
                if provider == 'qwen' and u:
                    cached = u.get('prompt_tokens_details', {}).get('cached_tokens', 0)
                    estimates.append(((u['prompt_tokens']-cached)*12 + cached*1.5 + u['completion_tokens']*36)/1e6)
            details.append(dict(case=case['id'], split=case['split'], errors=errors))
        summary[provider] = dict(counts=counts, median_seconds=statistics.median(durations),
            total_seconds=sum(durations), usage_cost=sum(costs) if costs else None,
            cost_currency='USD' if provider == 'jev' else None, estimated_CNY=sum(estimates) if estimates else None,
            failures=failures, details=details)
    labels = dict(classification='最终来源分类（含省略）', bilingual='双语保留/去重', segments='整份课表分组完全匹配',
                  top1='明确动作唯一关联准确率', none_recall='none 召回率', candidate_exact='多动作/变式候选完全匹配')
    for metric, label in labels.items():
        values = []
        for provider in ['jev', 'qwen']:
            hit, total = summary[provider]['counts'][metric]
            values.append(f'{hit}/{total} ({hit/total:.1%})' if total else 'N/A')
        lines.append('| ' + label + ' | ' + ' | '.join(values) + ' |')
    lines += [f"| 校验通过课表 | {len(cases)-len(summary['jev']['failures'])}/{len(cases)} | {len(cases)-len(summary['qwen']['failures'])}/{len(cases)} |",
              f"| 课表总延迟中位数 | {summary['jev']['median_seconds']:.3f} s | {summary['qwen']['median_seconds']:.3f} s |",
              f"| usage.cost 总和 | ${summary['jev']['usage_cost'] or 0:.8f} USD | 未返回（不能当作零） |",
              f"| 按官方原价估算总额 | — | ¥{summary['qwen']['estimated_CNY'] or 0:.6f} CNY |", '',
              '百炼估算：北京输入 ¥12/M、缓存输入 ¥1.5/M、输出 ¥36/M；非账单，未计免费额度/优惠，不与美元直接相减。',
              '价格来源：https://help.aliyun.com/zh/model-studio/qwen3-8-max （2026-10-21 核查）。', '',
              '分类按校验后最终来源评分，含双语省略；校验拒绝的整份课表按空结果计错。top1 仅明确单动作，候选另列。none 计非动作行及未解决冲突，过滤模型给冲突候选的无效关联。',
              '分段按原始 groups 评分；现有 validator/UI 会把同类段落合为一个文本框，不新增界面分段。', '', '## 逐例错误', '']
    for provider in ['jev', 'qwen']:
        for d in summary[provider]['details']:
            lines.append(f"- {provider} / {d['case']} ({d['split']}): {', '.join(d['errors']) or '无'}")
    lines += ['', '## Holdout（4份，未用于阈值选择）', '']
    for provider in ['jev', 'qwen']:
        held = [c for c in cases if c['split'] == 'holdout']
        hit = total = top = top_total = 0
        for c in held:
            out = records[c['id']][provider]['effectiveOutput']
            actual, expected = included(out), included(c['expected'])
            for source in c['sources']:
                hit += actual.get(source['id'], 'omit') == expected.get(source['id'], 'omit')
                total += 1
            ms = {m['sourceID']: m['movementIDs'] for m in out['movements']}
            for sid, ids in c['movementTruth'].items():
                if len(ids) == 1:
                    top += ms.get(sid, []) == ids
                    top_total += 1
        lines.append(f'- {provider}: 分类 {hit}/{total}；明确动作唯一关联 {top}/{top_total}。')
    (HERE/'summary.json').write_text(json.dumps(summary, ensure_ascii=False, indent=2)+'\n')
    (HERE/'comparison.md').write_text('\n'.join(lines)+'\n')
    (HERE/'results.json').write_text(json.dumps(records, ensure_ascii=False, indent=2)+'\n')
    print('\n'.join(lines[:16]))


def calibrate(cases, records):
    table = []
    for t1 in [.70, .80, .85, .90, .95]:
        for t2 in [.02, .04, .05, .10, .15, .20]:
            for lead in [.20, .30, .40]:
                wrong_single, exact, total, extra_candidates, recovered = 0, 0, 0, 0, 0
                for case in cases:
                    if case['split'] != 'calibration':
                        continue
                    record = records[case['id']]['jev']
                    if 'answers' not in record:
                        continue
                    output = assemble(case['sources'], record['answers'], t1, t2, lead)
                    predictions = {m['sourceID']: m['movementIDs'] for m in output['movements']}
                    for sid, truth in case['movementTruth'].items():
                        predicted = predictions.get(sid, [])
                        total += 1
                        exact += set(predicted) == set(truth)
                        wrong_single += len(predicted) == 1 and predicted != truth
                        if len(predicted) > 1:
                            extra_candidates += len(set(predicted)-set(truth))
                            recovered += len(set(predicted)&set(truth))
                table.append(dict(T1=t1, T2=t2, lead=lead, wrong_single=wrong_single, extra_candidates=extra_candidates, recovered=recovered, exact=exact, total=total))
    (HERE/'calibration.json').write_text(json.dumps(table, indent=2)+'\n')


if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('--live', action='store_true')
    args = parser.parse_args()
    cases = json.loads((HERE/'cases.json').read_text())
    path = HERE/'results.json'
    records = {} if args.live else json.loads(path.read_text())
    if args.live:
        for case in cases:
            records[case['id']] = {}
            for provider in ['jev', 'qwen']:
                result = live(case, provider)
                records[case['id']][provider] = result
                path.write_text(json.dumps(records, ensure_ascii=False, indent=2)+'\n')
                print(case['id'], provider, 'failed' if result.get('failure') else 'ok', flush=True)
        hashes = {str(p.relative_to(CODE)): hashlib.sha256(p.read_bytes()).hexdigest() for p in
                  [HERE/'cases.json', HERE/'evaluate.py', HERE/'probe.py', CODE/'SlashWODCore/Sources/SlashWODCore/Abilities/Resources/movements.json', CODE/'Prompts/jev-parse-workout.zh.json', CODE/'Prompts/parse-workout.zh.txt', CODE/'Prompts/Schemas/parse-workout.schema.json']}
        (HERE/'run.json').write_text(json.dumps(dict(date=datetime.now(timezone.utc).isoformat(), models=[MODEL, 'qwen3.8-max'], rows_per_batch=ROWS_PER_BATCH, sha256=hashes), indent=2)+'\n')
    calibrate(cases, records)
    report(cases, records)
