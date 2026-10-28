"""虚构的已知恒定区间，不读取训练库，不验证真实传感器或生理效度。"""

def peak(intervals, seconds):
    # 独立展开已知时间区间为一秒格，比较每个连续窗口的最低值。
    timeline = []
    for duration, bpm in intervals:
        timeline.extend([bpm] * duration)
    return max(min(timeline[start:start + seconds])
               for start in range(len(timeline) - seconds + 1))

cases = {
    "10秒尖峰": ([(5, 130), (10, 210), (15, 130)], (210, 130)),
    "15秒平台": ([(5, 130), (15, 210), (10, 130)], (210, 210)),
    "1秒孤立尖峰": ([(5, 130), (1, 210), (24, 130)], (130, 130)),
}
for name, (intervals, expected) in cases.items():
    actual = tuple(peak(intervals, duration) for duration in (10, 15))
    assert actual == expected, (name, actual)
    print(f"{name}: 10秒={actual[0]} bpm，15秒={actual[1]} bpm")
