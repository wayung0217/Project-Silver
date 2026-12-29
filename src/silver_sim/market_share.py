"""《白銀世紀》G38 W1A 模組 C：市佔率統計與天下大戶／霸主／獨佔封號引擎（純整數零浮點）。

職責：
- 解析並嚴格驗證 `economy_rules.json["market_share_titles"]`。
- 每日結算後（`on_day_end` / `recompute`）依各城啟用中之實體工坊額定日產能
  （`full_output_qty.raw`）統計三層級（城市、通商圈、天下）市佔基點 bps。
- 封存工坊（`is_mothballed`）與施工中工地計為 0 產能與 0 座。
- 公營（`city`、`city_lord`、`city_treasury`、`gov` 等）與官督商號計入分母，但永不獲頒封號。
- 並列第一（含民營對民營、民營對公營）一律從缺，不發封號。
- 提供三級戰爭迷霧揭露判定與 JSON-safe 存讀檔介面。
"""

from __future__ import annotations

from collections.abc import Iterable, Mapping, Sequence
from dataclasses import dataclass
from typing import Any

from silver_sim.ledger import AccountId, AccountType

BPS_SCALE = 10000
MAX_BPS = 10000
SAVE_VERSION = 1


def _require_strict_int(value: Any, field_name: str) -> int:
    if isinstance(value, bool) or not isinstance(value, int):
        raise ValueError(f"{field_name} 須為整數，實際為 {type(value).__name__} ({value!r})")
    return value


def _require_non_empty_str(value: Any, field_name: str) -> str:
    if not isinstance(value, str) or not value.strip():
        raise ValueError(f"{field_name} 須為非空字串")
    return value


@dataclass(frozen=True)
class MarketShareTitlesConfig:
    """`economy_rules.json["market_share_titles"]` 嚴格解析後之封號與揭露門檻設定。"""

    city_min_share_bps: int
    city_min_workshops: int
    circle_min_share_bps: int
    circle_min_workshops: int
    circle_reveal_min_explored_ports: int
    world_min_share_bps: int
    world_min_workshops: int
    world_reveal_min_explored_ports: int
    default_merchant_title: str
    world_good_titles: Mapping[str, str]

    def __post_init__(self) -> None:
        for bps_name, bps_val in (
            ("city_min_share_bps", self.city_min_share_bps),
            ("circle_min_share_bps", self.circle_min_share_bps),
            ("world_min_share_bps", self.world_min_share_bps),
        ):
            _require_strict_int(bps_val, f"rules.market_share_titles.{bps_name}")
            if not (0 <= bps_val <= MAX_BPS):
                raise ValueError(
                    f"rules.market_share_titles.{bps_name} 須介於 [0, {MAX_BPS}]，實際為 {bps_val}"
                )
        for cnt_name, cnt_val in (
            ("city_min_workshops", self.city_min_workshops),
            ("circle_min_workshops", self.circle_min_workshops),
            ("circle_reveal_min_explored_ports", self.circle_reveal_min_explored_ports),
            ("world_min_workshops", self.world_min_workshops),
            ("world_reveal_min_explored_ports", self.world_reveal_min_explored_ports),
        ):
            _require_strict_int(cnt_val, f"rules.market_share_titles.{cnt_name}")
            if cnt_val < 1:
                raise ValueError(
                    f"rules.market_share_titles.{cnt_name} 須 >= 1，實際為 {cnt_val}"
                )
        _require_non_empty_str(
            self.default_merchant_title,
            "rules.market_share_titles.default_merchant_title",
        )
        if not isinstance(self.world_good_titles, Mapping) or not self.world_good_titles:
            raise ValueError("rules.market_share_titles.world_good_titles 須為非空 JSON 物件")
        copied_titles: dict[str, str] = {}
        for gid_raw, title_raw in self.world_good_titles.items():
            gid = _require_non_empty_str(
                gid_raw, "rules.market_share_titles.world_good_titles key"
            )
            title = _require_non_empty_str(
                title_raw, f"rules.market_share_titles.world_good_titles.{gid}"
            )
            copied_titles[gid] = title
        object.__setattr__(self, "world_good_titles", copied_titles)


def parse_market_share_titles_config(
    raw: Mapping[str, Any] | None,
) -> MarketShareTitlesConfig:
    """嚴格解析 `market_share_titles` 設定字典；缺少或型別錯誤一律拋出 ValueError。"""
    if not isinstance(raw, Mapping):
        raise ValueError("rules.market_share_titles 須為 JSON 物件")

    def _req_int(key: str) -> int:
        if key not in raw:
            raise ValueError(f"rules.market_share_titles.{key} 缺少必填參數")
        return _require_strict_int(raw[key], f"rules.market_share_titles.{key}")

    def _req_str(key: str) -> str:
        if key not in raw:
            raise ValueError(f"rules.market_share_titles.{key} 缺少必填參數")
        return _require_non_empty_str(raw[key], f"rules.market_share_titles.{key}")

    raw_titles = raw.get("world_good_titles")
    if not isinstance(raw_titles, Mapping):
        raise ValueError("rules.market_share_titles.world_good_titles 須為 JSON 物件")
    titles: dict[str, str] = {}
    for gid_raw, title_raw in raw_titles.items():
        gid = _require_non_empty_str(
            gid_raw, "rules.market_share_titles.world_good_titles key"
        )
        title = _require_non_empty_str(
            title_raw, f"rules.market_share_titles.world_good_titles.{gid}"
        )
        titles[gid] = title

    return MarketShareTitlesConfig(
        city_min_share_bps=_req_int("city_min_share_bps"),
        city_min_workshops=_req_int("city_min_workshops"),
        circle_min_share_bps=_req_int("circle_min_share_bps"),
        circle_min_workshops=_req_int("circle_min_workshops"),
        circle_reveal_min_explored_ports=_req_int("circle_reveal_min_explored_ports"),
        world_min_share_bps=_req_int("world_min_share_bps"),
        world_min_workshops=_req_int("world_min_workshops"),
        world_reveal_min_explored_ports=_req_int("world_reveal_min_explored_ports"),
        default_merchant_title=_req_str("default_merchant_title"),
        world_good_titles=titles,
    )


def canonical_owner_key(owner_account: AccountId | str) -> str:
    """將業主帳戶轉為標準鍵字串 `<account_type>:<entity_id>`。"""
    if isinstance(owner_account, AccountId):
        return f"{owner_account.account_type.value}:{owner_account.entity_id}"
    if isinstance(owner_account, str) and ":" in owner_account:
        return owner_account
    raise ValueError(f"無法轉換業主鍵：{owner_account!r}")


def _is_eligible_private_owner(
    owner_key: str, official_staple_trader_ids: frozenset[str]
) -> bool:
    if ":" not in owner_key:
        return False
    acct_type_str, entity_id_str = owner_key.split(":", 1)
    if acct_type_str == AccountType.PLAYER.value:
        return bool(entity_id_str)
    if acct_type_str == AccountType.TRADER.value:
        return bool(entity_id_str) and entity_id_str not in official_staple_trader_ids
    return False


def _strip_trailing_circle_suffix(name_zh: str) -> str:
    if name_zh.endswith("圈") and len(name_zh) > 1:
        return name_zh[:-1]
    return name_zh


def _copy_bucket_record(rec: Mapping[str, Any]) -> dict[str, Any]:
    out = dict(rec)
    owner_caps_raw = rec.get("owner_caps", {})
    out["owner_caps"] = {
        str(k): int(v) for k, v in dict(owner_caps_raw).items()
    }
    rankings_raw = rec.get("rankings", [])
    out["rankings"] = [dict(r) for r in rankings_raw]
    return out


def _copy_summary(summary: Mapping[str, Any]) -> dict[str, Any]:
    return {
        "primary_title": str(summary.get("primary_title", "")),
        "display_title": str(summary.get("display_title", "")),
        "highest_tier": str(summary.get("highest_tier", "none")),
        "world_title_count": int(summary.get("world_title_count", 0)),
        "circle_title_count": int(summary.get("circle_title_count", 0)),
        "city_title_count": int(summary.get("city_title_count", 0)),
        "world_titles": [dict(x) for x in summary.get("world_titles", [])],
        "circle_titles": [dict(x) for x in summary.get("circle_titles", [])],
        "city_titles": [dict(x) for x in summary.get("city_titles", [])],
    }


class MarketShareEngine:
    """三層級（單城、商圈、天下）工坊額定產能市佔統計與封號評定引擎。"""

    def __init__(
        self,
        config: MarketShareTitlesConfig,
        *,
        good_tiers: Mapping[str, int],
        good_names_zh: Mapping[str, str],
        city_to_circle: Mapping[str, str],
        circle_ports: Mapping[str, Sequence[str]],
        circle_names_zh: Mapping[str, str],
        city_names_zh: Mapping[str, str],
        official_staple_trader_ids: Iterable[str] = (),
    ) -> None:
        self._config = config
        self._good_tiers: dict[str, int] = {str(k): int(v) for k, v in good_tiers.items()}
        self._good_names_zh: dict[str, str] = {
            str(k): str(v) for k, v in good_names_zh.items()
        }
        self._city_to_circle: dict[str, str] = {
            str(k): str(v) for k, v in city_to_circle.items()
        }
        self._circle_ports: dict[str, tuple[str, ...]] = {
            str(cid): tuple(sorted({str(pid) for pid in ports}))
            for cid, ports in circle_ports.items()
        }
        self._circle_names_zh: dict[str, str] = {
            str(k): str(v) for k, v in circle_names_zh.items()
        }
        self._city_names_zh: dict[str, str] = {
            str(k): str(v) for k, v in city_names_zh.items()
        }
        self._official_staple_trader_ids: frozenset[str] = frozenset(
            str(tid) for tid in official_staple_trader_ids
        )

        self._last_computed_day: int = -1
        self._city_tables: dict[str, dict[str, dict[str, Any]]] = {}
        self._circle_tables: dict[str, dict[str, dict[str, Any]]] = {}
        self._world_tables: dict[str, dict[str, Any]] = {}
        self._merchant_summaries: dict[str, dict[str, Any]] = {}

    @property
    def config(self) -> MarketShareTitlesConfig:
        return self._config

    @property
    def last_computed_day(self) -> int:
        return self._last_computed_day

    def _collect_official_ids(self, world: Any) -> frozenset[str]:
        official_ids = set(self._official_staple_trader_ids)
        attr = getattr(world, "official_staple_trader_ids", None)
        if attr is not None:
            dyn_ids = attr() if callable(attr) else attr
            for tid in dyn_ids:
                official_ids.add(str(tid))
        return frozenset(official_ids)

    def _evaluate_bucket(
        self,
        *,
        good_id: str,
        total_cap_raw: int,
        total_workshops: int,
        owner_caps_raw: Mapping[str, int],
        min_share_bps: int,
        min_workshops: int,
        official_ids: frozenset[str],
        extra_fields: Mapping[str, str] | None = None,
    ) -> dict[str, Any]:
        sorted_owners = sorted(
            owner_caps_raw.items(), key=lambda kv: (-int(kv[1]), str(kv[0]))
        )
        owner_caps_sorted: dict[str, int] = {
            str(k): int(v) for k, v in sorted(owner_caps_raw.items(), key=lambda kv: str(kv[0]))
        }
        rankings: list[dict[str, Any]] = []
        top_owner_key = ""
        top_cap_raw = 0
        top_share_bps = 0
        is_tied_top = False
        winner_owner_key = ""
        winner_share_bps = 0

        if sorted_owners and total_cap_raw > 0:
            for owner_key, cap_raw in sorted_owners:
                cap_i = int(cap_raw)
                share_bps = (cap_i * BPS_SCALE) // total_cap_raw
                rankings.append(
                    {
                        "owner_key": str(owner_key),
                        "cap_raw": cap_i,
                        "share_bps": share_bps,
                        "is_eligible_private": _is_eligible_private_owner(
                            str(owner_key), official_ids
                        ),
                    }
                )
            top_cap_raw = int(sorted_owners[0][1])
            top_share_bps = (top_cap_raw * BPS_SCALE) // total_cap_raw
            top_ties = sum(1 for _, cap_raw in sorted_owners if int(cap_raw) == top_cap_raw)
            is_tied_top = top_ties > 1
            if not is_tied_top:
                top_owner_key = str(sorted_owners[0][0])
                if (
                    total_workshops >= min_workshops
                    and top_share_bps >= min_share_bps
                    and _is_eligible_private_owner(top_owner_key, official_ids)
                ):
                    winner_owner_key = top_owner_key
                    winner_share_bps = top_share_bps

        record: dict[str, Any] = {
            "good_id": good_id,
            "total_cap_raw": total_cap_raw,
            "total_workshops": total_workshops,
            "winner_owner_key": winner_owner_key,
            "winner_share_bps": winner_share_bps,
            "top_owner_key": top_owner_key,
            "top_cap_raw": top_cap_raw,
            "top_share_bps": top_share_bps,
            "is_tied_top": is_tied_top,
            "owner_caps": owner_caps_sorted,
            "rankings": rankings,
        }
        if extra_fields:
            for k, v in extra_fields.items():
                record[k] = v
        return record

    def _build_default_summary(self) -> dict[str, Any]:
        default_title = self._config.default_merchant_title
        return {
            "primary_title": default_title,
            "display_title": default_title,
            "highest_tier": "none",
            "world_title_count": 0,
            "circle_title_count": 0,
            "city_title_count": 0,
            "world_titles": [],
            "circle_titles": [],
            "city_titles": [],
        }

    def on_day_end(self, world: Any, completed_day: int) -> None:
        """日終勾點：重算最新三層級市佔與商號封號。"""
        self.recompute(world, completed_day)

    def recompute(self, world: Any, day: int) -> None:
        """依世界當前所有未封存已落成工坊重算三層級市佔率與封號（純整數零浮點）。"""
        official_ids = self._collect_official_ids(world)
        city_acc: dict[str, dict[str, list[Any]]] = {}
        circle_acc: dict[str, dict[str, list[Any]]] = {}
        world_acc: dict[str, list[Any]] = {}

        def _add_to_bucket(
            target: dict[str, list[Any]], good_id: str, owner_key: str, cap_raw: int
        ) -> None:
            bucket = target.get(good_id)
            if bucket is None:
                bucket = [0, 0, {}]
                target[good_id] = bucket
            bucket[0] += cap_raw
            bucket[1] += 1
            owner_caps: dict[str, int] = bucket[2]
            owner_caps[owner_key] = owner_caps.get(owner_key, 0) + cap_raw

        city_ids = sorted(str(cid) for cid in world.list_city_ids())
        for city_id in city_ids:
            sim = world.get_city(city_id)
            circle_id = self._city_to_circle.get(city_id, "")
            ws_raw = sim.workshops
            ws_iter = ws_raw() if callable(ws_raw) else ws_raw
            for ws in ws_iter:
                if ws.is_mothballed:
                    continue
                cap_raw = int(ws.full_output_qty.raw)
                if cap_raw <= 0:
                    continue
                good_id = str(ws.output_good_id)
                owner_key = canonical_owner_key(ws.owner_account)

                c_map = city_acc.setdefault(city_id, {})
                _add_to_bucket(c_map, good_id, owner_key, cap_raw)

                if circle_id:
                    cir_map = circle_acc.setdefault(circle_id, {})
                    _add_to_bucket(cir_map, good_id, owner_key, cap_raw)

                _add_to_bucket(world_acc, good_id, owner_key, cap_raw)

        new_city_tables: dict[str, dict[str, dict[str, Any]]] = {}
        new_circle_tables: dict[str, dict[str, dict[str, Any]]] = {}
        new_world_tables: dict[str, dict[str, Any]] = {}

        world_titles_by_owner: dict[str, list[dict[str, Any]]] = {}
        circle_titles_by_owner: dict[str, list[dict[str, Any]]] = {}
        city_titles_by_owner: dict[str, list[dict[str, Any]]] = {}

        cfg = self._config
        for city_id in sorted(city_acc.keys()):
            c_out: dict[str, dict[str, Any]] = {}
            city_zh = self._city_names_zh.get(city_id, city_id)
            for good_id in sorted(city_acc[city_id].keys()):
                total_cap, total_ws, owner_caps = city_acc[city_id][good_id]
                rec = self._evaluate_bucket(
                    good_id=good_id,
                    total_cap_raw=int(total_cap),
                    total_workshops=int(total_ws),
                    owner_caps_raw=owner_caps,
                    min_share_bps=cfg.city_min_share_bps,
                    min_workshops=cfg.city_min_workshops,
                    official_ids=official_ids,
                    extra_fields={"city_id": city_id},
                )
                c_out[good_id] = rec
                winner = str(rec["winner_owner_key"])
                if winner:
                    good_zh = self._good_names_zh.get(good_id, good_id)
                    city_titles_by_owner.setdefault(winner, []).append(
                        {
                            "good_id": good_id,
                            "good_tier": self._good_tiers.get(good_id, 0),
                            "share_bps": int(rec["winner_share_bps"]),
                            "city_id": city_id,
                            "title": f"{city_zh}{good_zh}獨佔",
                            "level": "city",
                            "scope_id": city_id,
                        }
                    )
            new_city_tables[city_id] = c_out

        for circle_id in sorted(circle_acc.keys()):
            cir_out: dict[str, dict[str, Any]] = {}
            circle_zh = self._circle_names_zh.get(circle_id, circle_id)
            circle_short = _strip_trailing_circle_suffix(circle_zh)
            for good_id in sorted(circle_acc[circle_id].keys()):
                total_cap, total_ws, owner_caps = circle_acc[circle_id][good_id]
                rec = self._evaluate_bucket(
                    good_id=good_id,
                    total_cap_raw=int(total_cap),
                    total_workshops=int(total_ws),
                    owner_caps_raw=owner_caps,
                    min_share_bps=cfg.circle_min_share_bps,
                    min_workshops=cfg.circle_min_workshops,
                    official_ids=official_ids,
                    extra_fields={"circle_id": circle_id},
                )
                cir_out[good_id] = rec
                winner = str(rec["winner_owner_key"])
                if winner:
                    good_zh = self._good_names_zh.get(good_id, good_id)
                    circle_titles_by_owner.setdefault(winner, []).append(
                        {
                            "good_id": good_id,
                            "good_tier": self._good_tiers.get(good_id, 0),
                            "share_bps": int(rec["winner_share_bps"]),
                            "circle_id": circle_id,
                            "title": f"{circle_short}{good_zh}霸主",
                            "level": "circle",
                            "scope_id": circle_id,
                        }
                    )
            new_circle_tables[circle_id] = cir_out

        for good_id in sorted(world_acc.keys()):
            total_cap, total_ws, owner_caps = world_acc[good_id]
            rec = self._evaluate_bucket(
                good_id=good_id,
                total_cap_raw=int(total_cap),
                total_workshops=int(total_ws),
                owner_caps_raw=owner_caps,
                min_share_bps=cfg.world_min_share_bps,
                min_workshops=cfg.world_min_workshops,
                official_ids=official_ids,
            )
            new_world_tables[good_id] = rec
            winner = str(rec["winner_owner_key"])
            if winner:
                good_zh = self._good_names_zh.get(good_id, good_id)
                world_title = cfg.world_good_titles.get(good_id, f"天下{good_zh}大戶")
                world_titles_by_owner.setdefault(winner, []).append(
                    {
                        "good_id": good_id,
                        "good_tier": self._good_tiers.get(good_id, 0),
                        "share_bps": int(rec["winner_share_bps"]),
                        "title": world_title,
                        "level": "world",
                        "scope_id": "world",
                    }
                )

        all_winners = sorted(
            set(world_titles_by_owner.keys())
            | set(circle_titles_by_owner.keys())
            | set(city_titles_by_owner.keys())
        )
        new_summaries: dict[str, dict[str, Any]] = {}
        for owner_key in all_winners:
            w_list = sorted(
                world_titles_by_owner.get(owner_key, []),
                key=lambda x: (-int(x["good_tier"]), -int(x["share_bps"]), str(x["good_id"])),
            )
            cir_list = sorted(
                circle_titles_by_owner.get(owner_key, []),
                key=lambda x: (
                    -int(x["good_tier"]),
                    -int(x["share_bps"]),
                    str(x["good_id"]),
                    str(x["circle_id"]),
                ),
            )
            c_list = sorted(
                city_titles_by_owner.get(owner_key, []),
                key=lambda x: (
                    -int(x["good_tier"]),
                    -int(x["share_bps"]),
                    str(x["good_id"]),
                    str(x["city_id"]),
                ),
            )
            if w_list:
                primary_title = str(w_list[0]["title"])
                highest_tier = "world"
                seat_count = len(w_list)
            elif cir_list:
                primary_title = str(cir_list[0]["title"])
                highest_tier = "circle"
                seat_count = len(cir_list)
            elif c_list:
                primary_title = str(c_list[0]["title"])
                highest_tier = "city"
                seat_count = len(c_list)
            else:
                primary_title = cfg.default_merchant_title
                highest_tier = "none"
                seat_count = 0

            display_title = (
                f"{primary_title}（兼領 {seat_count - 1} 席）"
                if seat_count > 1
                else primary_title
            )
            new_summaries[owner_key] = {
                "primary_title": primary_title,
                "display_title": display_title,
                "highest_tier": highest_tier,
                "world_title_count": len(w_list),
                "circle_title_count": len(cir_list),
                "city_title_count": len(c_list),
                "world_titles": w_list,
                "circle_titles": cir_list,
                "city_titles": c_list,
            }

        self._last_computed_day = int(day)
        self._city_tables = new_city_tables
        self._circle_tables = new_circle_tables
        self._world_tables = new_world_tables
        self._merchant_summaries = new_summaries

    def get_merchant_title_summary(self, owner_key: str) -> dict[str, Any]:
        """查詢指定商號之主封號、兼領顯示字串與各層級封號清單。"""
        existing = self._merchant_summaries.get(owner_key)
        if existing is None:
            return self._build_default_summary()
        return _copy_summary(existing)

    def is_circle_revealed(
        self, explored_port_ids: Iterable[str], circle_id: str
    ) -> bool:
        """判定該通商圈市佔榜是否已揭露（若圈總港數少於門檻，自動夾限為圈總港數）。"""
        ports = self._circle_ports.get(circle_id, ())
        if not ports:
            return False
        threshold = min(self._config.circle_reveal_min_explored_ports, len(ports))
        explored_set = {str(pid) for pid in explored_port_ids}
        found = sum(1 for pid in ports if pid in explored_set)
        return found >= threshold

    def is_world_revealed(self, explored_port_ids: Iterable[str]) -> bool:
        """判定天下貨殖總榜是否已揭露（需探索足額港口）。"""
        explored_set = {str(pid) for pid in explored_port_ids}
        return len(explored_set) >= self._config.world_reveal_min_explored_ports

    def snapshot(self) -> dict[str, Any]:
        """回傳純 int/str/bool/dict/list 之完整市佔快照（零浮點）。"""
        return {
            "last_computed_day": self._last_computed_day,
            "city_tables": {
                cid: {gid: _copy_bucket_record(rec) for gid, rec in goods.items()}
                for cid, goods in self._city_tables.items()
            },
            "circle_tables": {
                cir: {gid: _copy_bucket_record(rec) for gid, rec in goods.items()}
                for cir, goods in self._circle_tables.items()
            },
            "world_tables": {
                gid: _copy_bucket_record(rec) for gid, rec in self._world_tables.items()
            },
            "merchant_summaries": {
                ok: _copy_summary(summ) for ok, summ in self._merchant_summaries.items()
            },
        }

    def export_save_state(self) -> dict[str, Any]:
        """匯出 JSON-safe 存檔字典（純整數／字串／布林／字典／陣列）。"""
        snap = self.snapshot()
        snap["version"] = SAVE_VERSION
        return snap

    def restore_save_state(self, state: Mapping[str, Any] | None) -> None:
        """還原存檔狀態；若為空或舊存檔欠缺欄位，安全重置以待下次日終重算。"""
        if not isinstance(state, Mapping) or "last_computed_day" not in state:
            self._last_computed_day = -1
            self._city_tables = {}
            self._circle_tables = {}
            self._world_tables = {}
            self._merchant_summaries = {}
            return
        raw_day = state.get("last_computed_day", -1)
        if isinstance(raw_day, bool) or not isinstance(raw_day, int):
            self._last_computed_day = -1
            self._city_tables = {}
            self._circle_tables = {}
            self._world_tables = {}
            self._merchant_summaries = {}
            return
        self._last_computed_day = raw_day
        raw_city = state.get("city_tables")
        self._city_tables = (
            {
                str(cid): {
                    str(gid): _copy_bucket_record(rec)
                    for gid, rec in dict(goods).items()
                    if isinstance(rec, Mapping)
                }
                for cid, goods in raw_city.items()
                if isinstance(goods, Mapping)
            }
            if isinstance(raw_city, Mapping)
            else {}
        )
        raw_circle = state.get("circle_tables")
        self._circle_tables = (
            {
                str(cir): {
                    str(gid): _copy_bucket_record(rec)
                    for gid, rec in dict(goods).items()
                    if isinstance(rec, Mapping)
                }
                for cir, goods in raw_circle.items()
                if isinstance(goods, Mapping)
            }
            if isinstance(raw_circle, Mapping)
            else {}
        )
        raw_world = state.get("world_tables")
        self._world_tables = (
            {
                str(gid): _copy_bucket_record(rec)
                for gid, rec in raw_world.items()
                if isinstance(rec, Mapping)
            }
            if isinstance(raw_world, Mapping)
            else {}
        )
        raw_summaries = state.get("merchant_summaries")
        self._merchant_summaries = (
            {
                str(ok): _copy_summary(summ)
                for ok, summ in raw_summaries.items()
                if isinstance(summ, Mapping)
            }
            if isinstance(raw_summaries, Mapping)
            else {}
        )
