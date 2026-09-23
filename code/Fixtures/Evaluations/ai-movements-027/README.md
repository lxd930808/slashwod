# AI 动作关联虚构评估

2026-09-21，百炼 qwen3.8-flash，parse-workout.zh v1.2.0。仅发送虚构课表与公开内置动作目录，没有用户数据或密钥。

bilingual.json 保留输入、原始模型 JSON、finish_reason。模型保留中文前蹲／挺举并关联目录 ID；Squat 保留两个候选；休息行不关联。生产校验器回放由 MovementAssociationTests 覆盖。单例成功不代表任意课表准确，用户确认及手动修正保留。
