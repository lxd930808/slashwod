import itertools
import json
from pathlib import Path


def deviations(case):
    result = []
    for field, baseline in [("hrv", 50), ("sleep", 8), ("resting", 55)]:
        current = case[field]
        reference = None if current is None else (23 * baseline + 7 * current) / 30
        delta = None if current is None else (current - reference) / reference
        result.append(-delta if field == "resting" and delta is not None else delta)
    return result


def classify(case, moderate, severe, votes, load_limit):
    signals = deviations(case)
    limits = [moderate, moderate, moderate / 2]
    severe_limits = [severe, severe, severe / 2]
    adverse = sum(value is not None and value <= -limit for value, limit in zip(signals, limits))
    large = any(value is not None and value <= -limit for value, limit in zip(signals, severe_limits))
    load_delta = (case["weeklyLoad"] - 100) / 100
    if adverse >= votes or large or load_delta >= load_limit:
        return "reduced"
    if all(value is not None for value in signals) and adverse == 0 and -0.3 <= load_delta <= 0.1:
        return "high"
    return "normal"


def main():
    root = Path(__file__).resolve().parents[1]
    cases = json.loads((root / "Fixtures/Readiness/threshold-cases.json").read_text())
    candidates = list(itertools.product([0.05, 0.10, 0.15], [0.15, 0.20, 0.30], [1, 2], [0.20, 0.30, 0.50]))
    print("虚构数据工程行为试验；不验证生理学有效性")
    for candidate in candidates:
        matched = sum(classify(case, *candidate) == case["expected"] for case in cases)
        if matched == len(cases):
            print("全匹配候选:", candidate, f"{matched}/{len(cases)}")
    selected = (0.10, 0.20, 2, 0.30)
    print("选定: moderate=10% severe=20% votes=2 load=30%; 静息阈值减半")
    for case in cases:
        actual = classify(case, *selected)
        print(case["name"], actual, "PASS" if actual == case["expected"] else "FAIL")
        assert actual == case["expected"]
    print(f"{len(cases)} cases passed; {len(candidates)} candidates evaluated")


if __name__ == "__main__":
    main()
