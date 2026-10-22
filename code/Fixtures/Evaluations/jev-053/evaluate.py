#!/usr/bin/env python3
"""第 3 轮固定虚构集；--live 并行调用 Jev 分类和 qwen 关联。默认离线报告。"""
import argparse
import hashlib
import json
import statistics
from datetime import datetime, timezone
import math
import time
from concurrent.futures import ThreadPoolExecutor
from segments import segment_indices, state_segments, is_title
from probe import CODE, HERE, ENDPOINT, MODEL, catalog, post

QUESTIONS_PER_BATCH = 2048
QWEN_TIMEOUT = 15
DUP = .80
ROUND3 = HERE / "round3"


def questions(sources, indices):
    template = json.loads((CODE / 'Prompts/jev-parse-workout.zh.json').read_text())
    result = {}
    for i, rows in enumerate(segment_indices(sources)):
        if rows[0] in indices:
            q = dict(template['segment'])
            q['instructions'] = q['instructions'].replace('{{SEGMENT_ID}}', str(i))
            result[f'segment_{i}'] = q
    for i in indices:
        for name in ['omit', 'bilingual_dup']:
            q = dict(template[name])
            q['instructions'] = q['instructions'].replace('{{SOURCE_ID}}', json.dumps(sources[i]['id'], ensure_ascii=False))
            q['criteria'] = dict(q['criteria'])
            result[f'{name}_{i}'] = q
    return result


def assemble(sources, answers):
    groups, movements, seen = [], [], set()
    by_row = {row: i for i, rows in enumerate(segment_indices(sources)) for row in rows}
    last_kept_segment = None
    for i, source in enumerate(sources):
        if source['occurrence'] in seen:
            continue
        seen.add(source['occurrence'])
        indices = [j for j, s in enumerate(sources) if s['occurrence'] == source['occurrence']]
        parts = ['omit' if is_title(sources[j]['text']) or answers[f'omit_{j}']['choice'] == 'omit'
                 else answers[f'segment_{by_row[j]}']['choice'] for j in indices]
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
            if groups and last_kept_segment == by_row[i] and groups[-1]['part'] == part and groups[-1]['decision'] == 'keep':
                groups[-1]['sourceIDs'].append(source['id'])
            else:
                groups.append(dict(part=part, sourceIDs=[source['id']], decision='keep'))
            last_kept_segment = by_row[i]
    return dict(version=1, groups=groups, movements=movements)


def row_batches(sources):
    # 与 Swift 一致：2048 已实测可用，4096 超 token 限额；非 API 固定题数上限。
    starts = {rows[0] for rows in segment_indices(sources)}
    start = count = 0
    for row in range(len(sources)):
        added = 2 + (row in starts)
        if count + added > QUESTIONS_PER_BATCH:
            yield range(start, row)
            start, count = row, 0
        count += added
    if start < len(sources):
        yield range(start, len(sources))


def merge(grouping, qwen, sources):
    result = dict(version=grouping['version'], groups=grouping['groups'], movements=[])
    try:
        effective = validated_output(qwen, sources)
    except (AssertionError, KeyError, TypeError, ValueError):
        return result
    keep = {sid for group in grouping['groups'] if group['decision'] == 'keep' for sid in group['sourceIDs']}
    by_id = {row['sourceID']: row for row in effective['movements']}
    result['movements'] = [by_id[s['id']] for s in sources if s['id'] in keep and s['id'] in by_id]
    return result


def live_pair(case):
    start = time.monotonic()
    with ThreadPoolExecutor(max_workers=2) as pool:
        jev = pool.submit(live, case, 'jev')
        qwen = pool.submit(live, case, 'qwen')
        records = dict(jev=jev.result(), qwen=qwen.result())
    records['jev']['parallelSeconds'] = time.monotonic() - start
    apply_merge(case, records)
    return records


def apply_merge(case, records):
    jev, qwen = records['jev'], records['qwen']
    if 'answers' in jev and not jev.get('failure'):
        grouping = assemble(case['sources'], jev['answers'])
        # 超过 App 的总期限不能预填；成功但晚到的响应仍可用于本地基线统计。
        usable = not qwen.get('failure') and sum(c['seconds'] for c in qwen['calls']) <= QWEN_TIMEOUT
        jev['qwenWithinDeadline'] = usable
        jev['output'] = merge(grouping, qwen.get('output') if usable else None, case['sources'])


def association_summary(cases, records):
    matched = total = kept_matched = kept_total = dropped_omitted = dropped_nonkeep = 0
    durations, jev_cost, qwen_cost = [], [], []
    degraded = 0
    for case in cases:
        pair = records[case['id']]
        outputs = {}
        for provider in ['jev', 'qwen']:
            record = pair[provider]
            try:
                effective = validated_output(record.get('output'), case['sources'])
                record['validatorAccepted'] = True
            except (AssertionError, KeyError, TypeError, ValueError):
                effective = dict(groups=[], movements=[])
                record['validatorAccepted'] = False
            record['effectiveOutput'] = effective
            outputs[provider] = effective
        jev, qwen = outputs['jev'], outputs['qwen']
        jm = {m['sourceID']: set(m['movementIDs']) for m in jev['movements']}
        qm = {m['sourceID']: set(m['movementIDs']) for m in qwen['movements']}
        keep = {sid for g in jev['groups'] if g['decision'] == 'keep' for sid in g['sourceIDs']}
        included_ids = set(included(jev))
        for sid in set(jm) | set(qm):
            total += 1
            matched += jm.get(sid, set()) == qm.get(sid, set())
        for sid in set(qm) & keep:
            kept_total += 1
            kept_matched += jm.get(sid, set()) == qm[sid]
        dropped_omitted += len(set(qm) - included_ids)
        dropped_nonkeep += len((set(qm) & included_ids) - keep)
        degraded += not pair['jev'].get('qwenWithinDeadline', False) or not pair['qwen']['validatorAccepted']
        durations.append(pair['jev']['parallelSeconds'])
        jev_cost.extend(c.get('response', {}).get('usage', {}).get('cost', 0) or 0 for c in pair['jev']['calls'])
        for c in pair['qwen']['calls']:
            u = c.get('response', {}).get('usage', {})
            if u:
                cached = u.get('prompt_tokens_details', {}).get('cached_tokens', 0)
                qwen_cost.append(((u['prompt_tokens']-cached)*12 + cached*1.5 + u['completion_tokens']*36)/1e6)
    return dict(associationAgreement=dict(matched=matched, total=total),
        keepAssociationAgreement=dict(matched=kept_matched, total=kept_total),
        droppedByJevOmission=dropped_omitted, droppedByNonKeep=dropped_nonkeep,
        qwenDegradedPlans=degraded, parallelMedianSeconds=statistics.median(durations),
        jevCostUSD=sum(jev_cost), qwenEstimatedCNY=sum(qwen_cost))


def validate_answers(answers, batch):
    # 与 Swift 同样严格检查回答，不能把缺题/非法概率当作成功。
    assert set(answers) == set(batch)
    def probability(value):
        return isinstance(value, (int, float)) and math.isfinite(value) and 0 <= value <= 1
    for key, q in batch.items():
        a = answers[key]
        assert a['type'] == q['type']
        if q['type'] == 'noul':
            assert probability(a['noul'])
        else:
            ps = a['probabilities']
            assert set(ps) == set(q['criteria']) and all(probability(v) for v in ps.values())
            assert probability(a['confidence']) and abs(sum(ps.values()) - 1) <= .02
            assert ps[a['choice']] == max(ps.values())


def live(case, provider):
    sources = case['sources']
    if provider == 'jev':
        calls, answers = [], {}
        for indices in row_batches(sources):
            batch = questions(sources, indices)
            result = post(ENDPOINT, 'SLASHWOD_OPENROUTER_API_KEY', dict(model=MODEL,
                state={'sources': [{k: s[k] for k in ['id', 'occurrence', 'text']} for s in sources],
                       'segments': state_segments(sources)}, questions=batch))
            calls.append(result)
            if result['status'] != 200:
                return dict(calls=calls, failure=True)
            batch_answers = result['response'].pop('answers', {})
            try:
                validate_answers(batch_answers, batch)
            except (AssertionError, KeyError, TypeError, ValueError):
                return dict(calls=calls, failure=True, reason='invalid_response')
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
                dict(role='user', content=json.dumps(dict(sources=[{k: s[k] for k in ['id', 'occurrence', 'text', 'unitStatus']} for s in sources], movements=catalog()), ensure_ascii=False, sort_keys=True))]), timeout=QWEN_TIMEOUT)
    record = dict(calls=[result])
    try:
        choices = result['response']['choices']
        assert len(choices) == 1
        choice = choices[0]
        assert choice['finish_reason'] == 'stop' and len(choice['message']['content'].encode()) <= 1_048_576
        record['output'] = json.loads(choice['message']['content'])
    except (KeyError, ValueError, AssertionError):
        record['failure'] = True
    return record


def validated_output(output, sources):
    # 与 Swift WorkoutParseValidator 对照回放测试，拒绝后不算可用结果。
    assert isinstance(output, dict)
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


def report(cases, records, output_directory=ROUND3):
    summary = {}
    lines = ['# 053 虚构集对比', '', '第 3 轮：Jev 分类 + qwen 关联，并行实际调用。qwen 列是同次独立完整解析的基线，不重复计费。', '',
             '| 指标 | Jev 1.13 | qwen3.8-max |', '| --- | --- | --- |']
    for case in cases:
        apply_merge(case, records[case['id']])
    hybrid = association_summary(cases, records)
    for provider in ['jev', 'qwen']:
        counts = {k: [0, 0] for k in ['classification', 'bilingual', 'segments', 'top1', 'none_recall', 'candidate_exact']}
        durations, costs, estimates, failures, details = [], [], [], [], []
        for case in cases:
            record = records[case['id']][provider]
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
            durations.append(record['parallelSeconds'] if provider == 'jev' else sum(c['seconds'] for c in calls))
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
              '价格来源：https://help.aliyun.com/zh/model-studio/qwen3-8-max （2026-10-22 核查）。', '',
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
    summary['hybrid'] = hybrid
    lines += ['', '## 合并一致率与并行指标', '', '```json', json.dumps(hybrid, ensure_ascii=False, indent=2), '```', '',
        '一致率按至少一侧有关联的来源行计，另列 Jev keep 内一致率；省略丢弃和 duplicate/candidates 丢弃分别统计。无动作人工真值的真实集不宣称准确率。']
    (output_directory/'summary.json').write_text(json.dumps(summary, ensure_ascii=False, indent=2)+'\n')
    (output_directory/'comparison.md').write_text('\n'.join(lines)+'\n')
    (output_directory/'results.json').write_text(json.dumps(records, ensure_ascii=False, indent=2)+'\n')
    print('\n'.join(lines[:16]))



def input_hashes():
    paths = [HERE/'cases.json', HERE/'evaluate.py', HERE/'evaluate-real.py', HERE/'segments.py', HERE/'probe.py',
             CODE/'SlashWODCore/Sources/SlashWODCore/Abilities/Resources/movements.json',
             CODE/'Prompts/jev-parse-workout.zh.json', CODE/'Prompts/segment-rules.zh.json',
             CODE/'Prompts/parse-workout.zh.txt', CODE/'Prompts/Schemas/parse-workout.schema.json']
    return {str(p.relative_to(CODE)): hashlib.sha256(p.read_bytes()).hexdigest() for p in paths}


if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('--live', action='store_true')
    args = parser.parse_args()
    cases = json.loads((HERE/'cases.json').read_text())
    ROUND3.mkdir(exist_ok=True)
    path = ROUND3/'results.json'
    records = {} if args.live else json.loads(path.read_text())
    if args.live:
        for case in cases:
            records[case['id']] = live_pair(case)
            path.write_text(json.dumps(records, ensure_ascii=False, indent=2)+'\n')
            print(case['id'], 'complete', flush=True)
        (ROUND3/'run.json').write_text(json.dumps(dict(date=datetime.now(timezone.utc).isoformat(),
            model=MODEL, qwen='qwen3.8-max，同次并行请求完整返回作为基线', questions_per_batch=QUESTIONS_PER_BATCH,
            qwen_timeout_seconds=QWEN_TIMEOUT, bilingual=DUP, sha256=input_hashes()), indent=2)+'\n')
    report(cases, records)
