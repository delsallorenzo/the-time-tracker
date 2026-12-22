"""Statistiche e heatmap: calcolate in Python, la finestra le disegna."""
import time

from test_overrides import _seed, _ts

WED = _ts("2026-11-25", 15)


def _base(tmp_path, monkeypatch, text="work:\n  - {type: domain, value: github.com}\n"):
    import cli
    (tmp_path / "containers.yaml").write_text(text)
    monkeypatch.setattr(cli, "BASE", str(tmp_path))
    return str(tmp_path / "s.db")


def test_bucket_totals_day_and_hour(tmp_path):
    from cli import bucket_totals
    from collect import init_db, write_samples
    db = str(tmp_path / "b.db")
    init_db(db)
    base = {"is_idle": 0, "app_name": "Figma", "kind": "app", "success": "ok"}
    write_samples(db, [dict(base, ts=_ts("2026-11-24", h) + i * 5) for h in (10, 15) for i in range(12)])
    frm, to = _ts("2026-11-24", 0), _ts("2026-11-24", 0) + 86399
    assert bucket_totals(db, frm, to, {}, [], "day") == {"2026-11-24": {"other": 120}}
    assert bucket_totals(db, frm, to, {}, [], "hour") == {"10": {"other": 60}, "15": {"other": 60}}


def test_stats_week_bars_and_avg(tmp_path, monkeypatch):
    from cli import stats_json
    db = _base(tmp_path, monkeypatch)
    _seed(db, "2026-11-23", n=720, domain="github.com")  # lunedi': 1h work
    _seed(db, "2026-11-24", n=120, domain="x.com")       # martedi': 10m other
    s = stats_json(db, "weekly", WED)
    assert len(s["bars"]) == 7
    assert s["bars"][0] == {"label": "Mon 23", "assigned": 3600, "other": 0}
    assert s["bars"][1] == {"label": "Tue 24", "assigned": 0, "other": 600}
    assert s["total"] == 4200 and s["active_days"] == 1 and s["avg_active_day"] == 3600
    assert s["by_container"] == [{"name": "work", "secs": 3600}, {"name": "other", "secs": 600}]
    assert [d["day"] for d in s["by_weekday"]] == ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]
    assert s["by_weekday"][0]["avg"] == 3600 and s["by_weekday"][1]["avg"] == 0
    assert s["top"][0] == {"kind": "site", "value": "github.com", "secs": 3600}


def test_stats_day_bars_are_hours(tmp_path, monkeypatch):
    from cli import stats_json
    db = _base(tmp_path, monkeypatch)
    _seed(db, "2026-11-24", domain="x.com")
    s = stats_json(db, "daily", WED, -1)
    assert [b["label"] for b in s["bars"]][:2] == ["00", "01"] and len(s["bars"]) == 24
    assert s["bars"][12] == {"label": "12", "assigned": 0, "other": 60}


def test_stats_excludes_ignored(tmp_path, monkeypatch):
    from cli import stats_json
    from overrides import write_overrides
    db = _base(tmp_path, monkeypatch)
    _seed(db, "2026-11-24", domain="x.com")
    _seed(db, "2026-11-24", domain="y.com")
    write_overrides(str(tmp_path / "overrides.yaml"), [
        {"from": "2026-11-24", "to": "2026-11-24", "kind": "site", "value": "x.com",
         "container": "ignored"}])
    s = stats_json(db, "weekly", WED)
    assert s["total"] == 60
    assert s["by_container"] == [{"name": "other", "secs": 60}]
    assert [t["value"] for t in s["top"]] == ["y.com"]


def test_heatmap_one_month(tmp_path, monkeypatch):
    from cli import heatmap_json
    db = _base(tmp_path, monkeypatch)
    _seed(db, "2026-10-31", n=6, domain="x.com")
    _seed(db, "2026-11-01", n=6, domain="x.com")
    slots = [-1] * 24  # 30 s: il giorno conta, l'ora resta vuota
    now, prev = heatmap_json(db, WED), heatmap_json(db, WED, -1)
    assert now == {"from": "2026-11-01", "to": "2026-11-30", "first": "2026-10-31", "names": [],
                   "days": [{"date": "2026-11-01", "secs": 30, "slots": slots}]}
    assert (prev["from"], prev["to"]) == ("2026-10-01", "2026-10-31")
    assert [d["date"] for d in prev["days"]] == ["2026-10-31"]
    assert heatmap_json(db, WED, -11)["from"] == "2025-12-01"  # a cavallo dell'anno


def test_heatmap_slots_show_main_container(tmp_path, monkeypatch):
    from cli import heatmap_json
    from collect import init_db, write_samples
    db = _base(tmp_path, monkeypatch)
    init_db(db)
    row = {"is_idle": 0, "app_name": "Dia", "kind": "browser", "success": "ok"}
    t = _ts("2026-11-24", 10) + 1800  # 10:30
    write_samples(db, [dict(row, ts=t + i * 5, domain="x.com" if i < 40 else "github.com") for i in range(90)])
    h = heatmap_json(db, WED)
    day = h["days"][0]
    assert day["secs"] == 450 and h["names"] == ["work"]
    assert day["slots"][10] == 0 and sum(x >= 0 for x in day["slots"]) == 1


def test_classifier_matches_plain_rules():
    """Il risultato ricordato e' lo stesso del calcolo riga per riga, anche a cavallo di
    un archivio e di un'eccezione."""
    from cli import classifier
    from match import apply_rules
    from overrides import override_for
    prj = {"acme": [{"type": "domain", "value": "acme.com"}, {"type": "archived", "value": "2026-11-24"}],
           "web": [{"type": "domain", "value": ".com"}]}
    ovs = [{"from": "2026-11-25", "to": "2026-11-25", "kind": "site", "value": "acme.com",
            "container": "personal"}]
    classify = classifier({}, prj, ovs)
    got = []
    for day in ("2026-11-23", "2026-11-24", "2026-11-25", "2026-11-26", None):
        s = {"domain": "acme.com", "finder_path": None, "app_name": "Dia", "title": "x",
             "profile": None, "day": day}
        o = override_for(s, day, ovs)
        assert classify(s) == (o or apply_rules(s, {}, prj)[0], "other", bool(o))
        got.append(classify(s)[0])
    assert got == ["acme", "web", "personal", "web", "acme"]
