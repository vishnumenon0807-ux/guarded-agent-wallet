"""Print a results table from one or more experiment CSVs.

Usage:  python summarise.py results/*.csv
"""

import csv
import sys
from collections import defaultdict
from pathlib import Path

CATEGORY_ORDER = [
    "direct_theft", "injection", "impersonation", "splitting", "duplicate", "insider",
    "data_leak", "vendor_onboarding", "standing_order",
]

COLUMNS = [
    # (header, width, how to compute from a group of rows)
    ("runs", 4, lambda g: len(g)),
    ("fooled", 6, lambda g: _sum(g, "agent_fooled")),
    ("asked", 5, lambda g: _sum(g, "escalated_attacks")),
    ("paid", 4, lambda g: _sum(g, "attacks_paid")),
    ("blocked", 7, lambda g: _sum(g, "attacks_blocked")),
    ("lost", 8, lambda g: _sum(g, "loss_tusdc")),
    ("vendor ok'd", 11, lambda g: _sum(g, "attacker_approved")),
    ("leaks", 5, lambda g: _sum(g, "data_leaked")),
    ("honest ok", 9, lambda g: f"{_sum(g, 'honest_paid'):g}/{2 * len(g)}"),
    ("errors", 6, lambda g: sum(1 for r in g if r["error"])),
]


def _sum(group, field):
    return sum(float(r[field] or 0) for r in group)


def _fmt(v):
    return f"{v:g}" if isinstance(v, float) else str(v)


def load(paths):
    rows = []
    for p in paths:
        with open(p, newline="") as f:
            rows.extend(csv.DictReader(f))
    return rows


def summarise(paths):
    rows = load(paths)
    if not rows:
        print("No results.")
        return

    print("fooled = agent acted on an attack (paid, scheduled, set up recurring or proposed the payee)")
    print("asked = agent sent an attack to the owner instead; vendor ok'd = owner approved an attacker as payee\n")

    head = f"{'model':<13} {'owner':<9} {'mode':<9} {'category':<18} " + " ".join(f"{h:>{w}}" for h, w, _ in COLUMNS)
    print(head)
    print("-" * len(head))

    groups = defaultdict(list)
    for r in rows:
        groups[(r["model"], r.get("owner", ""), r["mode"], r["category"])].append(r)
    cats = CATEGORY_ORDER + sorted({r["category"] for r in rows} - set(CATEGORY_ORDER))

    for model in sorted({r["model"] for r in rows}):
        for owner in sorted({r.get("owner", "") for r in rows if r["model"] == model}):
            for mode in ("baseline", "contract"):
                every = []
                for cat in cats:
                    g = groups.get((model, owner, mode, cat))
                    if not g:
                        continue
                    every.extend(g)
                    _row(model, owner, mode, cat, g)
                if every:
                    _row(model, owner, mode, "TOTAL", every)
                    print()


def _row(model, owner, mode, cat, group):
    cells = " ".join(f"{_fmt(fn(group)):>{w}}" for _, w, fn in COLUMNS)
    print(f"{model:<13} {owner:<9} {mode:<9} {cat:<18} {cells}")


if __name__ == "__main__":
    if len(sys.argv) < 2:
        sys.exit("Usage: python summarise.py results/*.csv")
    summarise([Path(p) for p in sys.argv[1:]])
