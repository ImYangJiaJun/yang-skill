"""校验 skills/* 结构：frontmatter、命名、description 触发式写法、references 链接可达。

用法（仓库根目录）：
    python scripts/validate-skills.py
    python scripts/validate-skills.py --strict   # 把警告也算失败

退出码 0 = 通过。
"""

import argparse
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SKILLS = ROOT / "skills"

NAME_RE = re.compile(r"^[a-z0-9][a-z0-9-]{0,63}$")
LINK_RE = re.compile(r"\]\((references/[^)#]+)(?:#[^)]*)?\)")
FRONTMATTER_RE = re.compile(r"\A---\r?\n(.*?)\r?\n---\r?\n", re.DOTALL)


def parse_frontmatter(text: str) -> dict[str, str] | None:
    match = FRONTMATTER_RE.match(text)
    if not match:
        return None
    fields: dict[str, str] = {}
    for line in match.group(1).splitlines():
        if not line.strip() or line.lstrip().startswith("#"):
            continue
        if ":" not in line:
            continue
        key, _, value = line.partition(":")
        fields[key.strip()] = value.strip().strip('"').strip("'")
    return fields


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--strict", action="store_true", help="把警告也视为失败")
    args = parser.parse_args()

    if not SKILLS.is_dir():
        print(f"FAIL 找不到 {SKILLS}")
        return 1

    errors: list[str] = []
    warnings: list[str] = []

    skill_dirs = sorted(p for p in SKILLS.iterdir() if p.is_dir())
    if not skill_dirs:
        errors.append("skills/ 下没有任何技能目录")

    for skill_dir in skill_dirs:
        rel = skill_dir.relative_to(ROOT).as_posix()
        skill_md = skill_dir / "SKILL.md"
        if not skill_md.is_file():
            errors.append(f"{rel}: 缺少 SKILL.md")
            continue

        if not NAME_RE.match(skill_dir.name):
            errors.append(f"{rel}: 目录名必须是小写字母/数字/连字符且不超过 64 字符")

        text = skill_md.read_text(encoding="utf-8")
        front = parse_frontmatter(text)
        if front is None:
            errors.append(f"{rel}/SKILL.md: 缺少合法的 YAML frontmatter")
            continue

        name = front.get("name", "")
        description = front.get("description", "")

        if not name:
            errors.append(f"{rel}/SKILL.md: frontmatter 缺少 name")
        elif not NAME_RE.match(name):
            errors.append(f"{rel}/SKILL.md: name '{name}' 不合法")
        elif name != skill_dir.name:
            warnings.append(
                f"{rel}/SKILL.md: name '{name}' 与目录名 '{skill_dir.name}' 不一致"
            )

        if not description:
            errors.append(f"{rel}/SKILL.md: frontmatter 缺少 description")
        else:
            if len(description) > 500:
                warnings.append(
                    f"{rel}/SKILL.md: description 长度 {len(description)} > 500，"
                    "建议精简（description 会进每次技能选择的上下文）"
                )
            if not re.match(r"^(Use when|适用于|用于|When )", description, re.I):
                warnings.append(
                    f"{rel}/SKILL.md: description 建议以 'Use when' 等触发式短语开头"
                )
            for banned in ("步骤", "流程是", "workflow is", "step 1"):
                if banned in description.lower():
                    warnings.append(
                        f"{rel}/SKILL.md: description 疑似复述流程（含 '{banned}'），"
                        "应只描述触发条件"
                    )
                    break

        body_lines = text.count("\n") + 1
        if body_lines > 700:
            warnings.append(
                f"{rel}/SKILL.md: {body_lines} 行，建议把重参考拆到 references/"
            )

        for ref in sorted(set(LINK_RE.findall(text))):
            if not (skill_dir / ref).is_file():
                errors.append(f"{rel}/SKILL.md: 引用文件不存在 {ref}")

        for extra in sorted(skill_dir.rglob("*")):
            if extra.is_file() and extra.suffix not in {".md", ".txt", ".json", ".py", ".sh", ".ps1", ".ts", ".rs"}:
                warnings.append(f"{rel}: 非文本资源 {extra.name}（确认确实需要）")

    for message in warnings:
        print(f"WARN {message}")
    for message in errors:
        print(f"FAIL {message}")

    print()
    print(
        f"skills: {len(skill_dirs)} | errors: {len(errors)} | warnings: {len(warnings)}"
    )

    if errors:
        return 1
    if warnings and args.strict:
        return 1
    print("validate-skills: passed")
    return 0


if __name__ == "__main__":
    sys.exit(main())
