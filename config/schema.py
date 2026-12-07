"""設定參數元資料結構，確保所有遊戲數值集中管理並標明狀態、用途、單位與來源。"""

from __future__ import annotations

from dataclasses import dataclass
from enum import Enum
from typing import Generic, TypeVar

T = TypeVar("T")


class ParamStatus(str, Enum):
    """參數定案狀態。"""

    SPEC_FIXED = "規格已定"
    PENDING = "待定"


@dataclass(frozen=True)
class ConfigParam(Generic[T]):
    """單一遊戲參數定義。

    Attributes:
        name: 參數唯一名稱。
        value: 參數值（若 status 為「待定」，此值僅為執行測試用的佔位值，不代表已獲批准）。
        status: 規格狀態（「規格已定」或「待定」）。
        purpose: 參數用途說明。
        unit: 數值單位。
        source: 規格來源（例如 `docs/design/economy_v7.md §4.3`）。
    """

    name: str
    value: T
    status: ParamStatus
    purpose: str
    unit: str
    source: str
