#!/usr/bin/env python3
"""Explicit opt-in, synthetic-only evaluation. One attempt per selected sample; no retries.
Reads ignored local configuration without printing/storing credentials. Run with sample 1..4.
"""
import json
import pathlib
import re
import sys
import urllib.request
import urllib.error

OUT = pathlib.Path(__file__).resolve().parent
CODE = OUT.parents[2]
SAMPLES = [
    ("后蹲用了 70kg，最后一组只做了 3 个；硬拉降到 90", "后蹲 5x5 @80kg；硬拉 3x5 @100kg", "kg"),
    ("前蹲实际用了 65lb，做了4组，每组4次", "前蹲 5x5 @70kg\n硬拉 3x5 @90", "kg"),
    ("后蹲按75%做了3组，每组5次", "后蹲 5x5 @80%", "lb"),
    ("前蹲最后一组只做了3次，其他照课表", "前蹲 5x5 @60kg\n硬拉 3x5 @90kg", "kg"),
]

def main():
    index = int(sys.argv[1])
    if index not in range(1, 5):
        raise SystemExit("Select synthetic sample 1..4")
    config = {}
    for filename in ["AI.xcconfig", "Secrets.xcconfig"]:
        for line in (CODE / "Config" / filename).read_text().splitlines():
            match = re.match(r"\s*(SLASHWOD_BAILIAN_(?:API_KEY|MODEL))\s*=\s*(.*?)\s*$", line)
            if match:
                config[match[1]] = match[2]
    key = config.get("SLASHWOD_BAILIAN_API_KEY", "")
    if not key or key == "LOCAL_ONLY_REPLACE_ME" or "$(" in key:
        raise SystemExit("Missing local configuration (not printed)")
    model = config.get("SLASHWOD_BAILIAN_MODEL", "qwen3.8-flash")
    catalog = json.loads((CODE / "SlashWODCore/Sources/SlashWODCore/Abilities/Resources/movements.json").read_text())
    notes, course, unit = SAMPLES[index - 1]
    payload = dict(notes=notes, course=course, defaultWeightUnit=unit, movements=[
        dict(id=m["id"]["rawValue"], chineseName=m["chineseName"], englishName=m["englishName"], aliases=m["aliases"])
        for m in catalog if "strength" in m["capability"]
    ])
    schema = (CODE / "Prompts/Schemas/parse-strength-log.schema.json").read_text()
    template = (CODE / "Prompts/parse-strength-log.zh.txt").read_text()
    assert template.count("{{OUTPUT_SCHEMA}}") == 1
    body = dict(model=model, stream=False, enable_thinking=False, response_format=dict(type="json_object"), messages=[
        dict(role="system", content=template.replace("{{OUTPUT_SCHEMA}}", schema)),
        dict(role="user", content=json.dumps(payload, ensure_ascii=False))
    ])
    (OUT / f"sample-{index}-input.json").write_text(json.dumps(payload, ensure_ascii=False, indent=2) + "\n")
    request = urllib.request.Request("https://dashscope.aliyuncs.com/compatible-mode/v1/chat/completions",
        data=json.dumps(body).encode(), headers={"Authorization": "Bearer " + key, "Content-Type": "application/json"})
    class NoRedirect(urllib.request.HTTPRedirectHandler):
        def redirect_request(self, req, fp, code, msg, headers, newurl):
            return None
    try:
        with urllib.request.build_opener(NoRedirect).open(request, timeout=65) as response:
            raw = response.read(2_097_153)
            status = response.status
        (OUT / f"sample-{index}-raw.json").write_bytes(raw)
        envelope = json.loads(raw)
        content = envelope["choices"][0]["message"]["content"]
        (OUT / f"sample-{index}-output.json").write_text(content + "\n")
        print(f"sample {index}: HTTP {status}; model={model}; finish={envelope['choices'][0]['finish_reason']}")
    except urllib.error.HTTPError as error:
        raise SystemExit(f"sample {index}: HTTP {error.code}; no retry") from None
    except Exception as error:
        raise SystemExit(f"sample {index}: {type(error).__name__}; no retry") from None

if __name__ == "__main__":
    main()
