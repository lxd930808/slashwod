"""评估入口的隐私白名单、课表真值与失败中止回归；均为虚构数据，无网络或密钥。"""
import importlib.util
import json
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch
import evaluate

spec = importlib.util.spec_from_file_location('real_evaluation', Path(__file__).with_name('evaluate-real.py'))
real = importlib.util.module_from_spec(spec)
spec.loader.exec_module(real)


class EvaluationTests(unittest.TestCase):
    def test_backup_extracts_only_ordered_confirmed_text_and_deduplicates(self):
        content = {p: dict(text=t, unitStatus='notApplicable', private='fictional-private') for p, t in [
            ('conditioning', '平板支撑30秒'), ('wod', 'AMRAP 8\n10 Burpees'), ('strengthAndSkill', '前蹲3次\n  ')]}
        training = dict(startSnapshot=dict(content=content, abilities='fictional-private'), heartRate='fictional-private')
        data = dict(personalProfile='fictional-private', contents=dict(trainings=[training, training],
            capabilities='fictional-private'), pendingDraft='fictional-private')
        plans = real.extract(SimpleNamespace(read_text=lambda: json.dumps(data)))
        self.assertEqual(len(plans), 1)
        self.assertEqual([s['text'] for s in plans[0]['sources']], ['前蹲3次', 'AMRAP 8', '10 Burpees', '平板支撑30秒'])
        self.assertEqual(list(plans[0]['truth'].values()), ['strengthAndSkill', 'wod', 'wod', 'conditioning'])
        self.assertNotIn('fictional-private', json.dumps(plans))

    def test_live_batches_only_text_and_public_catalog_and_validates_answers(self):
        sources = [dict(id=str(i), occurrence=str(i), text='前蹲3次', unitStatus='notApplicable',
                        personalProfile='fictional-private') for i in range(9)]
        sent = []
        def post(endpoint, key_name, body):
            sent.append(body)
            answers = {}
            for key, q in body['questions'].items():
                if q['type'] == 'noul':
                    answers[key] = dict(type='noul', noul=0)
                else:
                    choice = 'keep' if 'keep' in q['criteria'] else ('none' if 'none' in q['criteria'] else 'strengthAndSkill')
                    answers[key] = dict(type='choice', choice=choice, confidence=1,
                        probabilities={k: int(k == choice) for k in q['criteria']})
            return dict(status=200, seconds=0, response=dict(answers=answers))
        with patch.object(evaluate, 'post', post):
            result = evaluate.live(dict(sources=sources, abilities='fictional-private'), 'jev')
        self.assertNotIn('failure', result)
        self.assertEqual(len(sent), 1)
        for body in sent:
            self.assertEqual(set(body['state']), {'sources', 'segments'})
            self.assertEqual(len(body['state']['sources']), 9)
            self.assertTrue(all(set(s) == {'id', 'occurrence', 'text'} for s in body['state']['sources']))
            self.assertNotIn('fictional-private', json.dumps(body))
        with patch.object(evaluate, 'post', return_value=dict(status=200, seconds=0, response=dict(answers={}))) as mocked:
            failed = evaluate.live(dict(sources=sources), 'jev')
        self.assertTrue(failed['failure'])
        self.assertNotIn('output', failed)
        self.assertEqual(mocked.call_count, 1)

    def test_qwen_request_is_existing_whitelist_and_uses_short_deadline(self):
        sources = [dict(id='a', occurrence='a', text='前蹲3次', unitStatus='notApplicable', personalProfile='fictional-private')]
        sent = []
        def post(endpoint, key_name, body, timeout):
            sent.append((body, timeout))
            return dict(status=503, seconds=0)
        with patch.object(evaluate, 'post', post):
            result = evaluate.live(dict(sources=sources, abilities='fictional-private'), 'qwen')
        self.assertTrue(result['failure'])
        body, timeout = sent[0]
        self.assertEqual(timeout, 15)
        request = json.loads(body['messages'][1]['content'])
        self.assertEqual(set(request), {'sources', 'movements'})
        self.assertEqual(set(request['sources'][0]), {'id', 'occurrence', 'text', 'unitStatus'})
        self.assertNotIn('fictional-private', json.dumps(body))
        self.assertEqual(request['movements'], evaluate.catalog())

    def test_question_budget_and_merge_match_swift_rules(self):
        sources = [dict(id=str(i), occurrence=str(i), text='前蹲3次', unitStatus='notApplicable') for i in range(1024)]
        batches = list(evaluate.row_batches(sources))
        self.assertEqual(batches, [range(1023), range(1023, 1024)])
        self.assertTrue(all(len(evaluate.questions(sources, rows)) <= 2048 for rows in batches))
        allowed = evaluate.catalog()[0]['id']
        grouping = dict(version=1, groups=[dict(part='wod', sourceIDs=['0'], decision='keep')], movements=[])
        qwen = dict(version=1, groups=[dict(part='conditioning', sourceIDs=['0','1'], decision='keep')],
            movements=[dict(sourceID='0', movementIDs=[allowed]), dict(sourceID='1', movementIDs=[allowed])])
        merged = evaluate.merge(grouping, qwen, sources)
        self.assertEqual(merged['groups'], grouping['groups'])
        self.assertEqual(merged['movements'], qwen['movements'][:1])
        qwen['groups'][0]['sourceIDs'] = ['invented']
        self.assertEqual(evaluate.merge(grouping, qwen, sources), grouping)



if __name__ == '__main__':
    unittest.main()
