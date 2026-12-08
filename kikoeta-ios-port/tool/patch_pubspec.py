#!/usr/bin/env python3
"""把 iOS 本地插件作为 path 依赖写入 app/pubspec.yaml（幂等）。

用法:
    python3 tool/patch_pubspec.py app/pubspec.yaml
"""
from __future__ import annotations

import pathlib
import sys

DEPS = [
    ("kikoeta_ios_audio", "  kikoeta_ios_audio:\n    path: plugins/kikoeta_ios_audio\n"),
    ("kikoeta_ios_files", "  kikoeta_ios_files:\n    path: plugins/kikoeta_ios_files\n"),
]
ANCHOR = "  kikoeta_core:\n    path: rust_builder\n"


def main() -> int:
    target = pathlib.Path(sys.argv[1] if len(sys.argv) > 1 else "app/pubspec.yaml")
    text = target.read_text(encoding="utf-8")
    original = text

    for name, dep in DEPS:
        if name in text:
            print(f"[=] pubspec.yaml 已包含 {name}，跳过")
            continue
        if ANCHOR in text:
            text = text.replace(ANCHOR, ANCHOR + dep, 1)
        else:
            # 兜底：插到 dependencies: 之后
            marker = "dependencies:\n"
            if marker not in text:
                print("[x] 未找到 dependencies 段，请手动添加")
                return 1
            text = text.replace(marker, marker + dep, 1)
        print(f"[+] 已写入 path 依赖: {name}")

    if text != original:
        target.write_text(text, encoding="utf-8")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
