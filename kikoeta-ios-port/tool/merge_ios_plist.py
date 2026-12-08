#!/usr/bin/env python3
"""合并 iOS 必需配置到 app/ios/Runner/Info.plist。

幂等：重复执行不会产生重复键。

用法:
    python3 tool/merge_ios_plist.py app/ios/Runner/Info.plist
"""
from __future__ import annotations

import pathlib
import plistlib
import sys

REQUIRED: dict[str, object] = {
    "CFBundleDisplayName": "Kikoeta",
    # 后台播放：必须与 AVAudioSession.category = .playback 配合
    "UIBackgroundModes": ["audio"],
    # 沙盒内让「文件」App 能看到数据目录，方便放歌词 / 备份
    "UIFileSharingEnabled": True,
    "LSSupportsOpeningDocumentsInPlace": True,
    # 避免每次上传都问出口合规
    "ITSAppUsesNonExemptEncryption": False,
    # 局域网自建 kikoeru 站点 + 歌词库广播
    "NSLocalNetworkUsageDescription": "用于连接局域网内的自建 Kikoeru 站点与歌词库服务。",
    "NSPhotoLibraryAddUsageDescription": "用于把作品封面与插图保存到相册。",
}


def main() -> int:
    target = pathlib.Path(sys.argv[1] if len(sys.argv) > 1 else "app/ios/Runner/Info.plist")
    if not target.exists():
        print(f"[x] 找不到 {target}，请先执行 flutter create --platforms=ios .")
        return 1

    with target.open("rb") as fp:
        data = plistlib.load(fp)

    data.update(REQUIRED)

    # ATS：自建站多为 http，asmr.one 的图片也可能走 http
    ats = dict(data.get("NSAppTransportSecurity") or {})
    ats["NSAllowsArbitraryLoads"] = True
    ats["NSAllowsLocalNetworking"] = True
    data["NSAppTransportSecurity"] = ats

    with target.open("wb") as fp:
        plistlib.dump(data, fp, fmt=plistlib.FMT_XML, sort_keys=False)

    print(f"[+] 已合并 Info.plist: {target}")
    for key in REQUIRED:
        print(f"    - {key}")
    print("    - NSAppTransportSecurity")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
