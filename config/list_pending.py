"""列出所有狀態為「待定」的參數與其佔位值。

用法：
    python3 -m config.list_pending
"""

from __future__ import annotations

from config.economy_params import get_pending_params


def format_pending_report() -> str:
    """產生確定性排序的待定參數清單文字。"""
    pending = get_pending_params()
    lines: list[str] = [
        "=== 《白銀世紀》待定參數清單（佔位值僅供測試運行，不代表已批准） ===",
        f"共 {len(pending)} 項待定參數：",
        "",
    ]
    for param in pending:
        lines.append(f"- {param.name}")
        lines.append(f"    狀態  : {param.status.value}")
        lines.append(f"    佔位值: {param.value}")
        lines.append(f"    單位  : {param.unit}")
        lines.append(f"    用途  : {param.purpose}")
        lines.append(f"    來源  : {param.source}")
    return "\n".join(lines)


def main() -> None:
    print(format_pending_report())


if __name__ == "__main__":
    main()
