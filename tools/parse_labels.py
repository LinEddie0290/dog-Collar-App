#!/usr/bin/env python3
"""Independent parser/validator for collar.labels/0.1 exports (no app deps).

Usage:
    python parse_labels.py <session_dir_or_labels.jsonl> [--session session.json]

Validates every field, checks label_id against the frozen set, type7/source against
the frozen mapping, interval/point consistency, and collar_ref completeness; prints a
summary (counts by label / by type7, interval pairing, source distribution). Exit 0 =
valid. This is the same contract eval_collar.py reads — if this passes, that will too.
"""
from __future__ import annotations

import argparse
import glob
import json
import os
import sys

SCHEMA = "collar.labels/0.1"
TYPE7 = {"breathing", "coughing", "dog", "pant", "sneezing", "snoring", "others"}
SOURCES = {"self", "other_dog", "tv", "none", "na"}

# Frozen label -> (type7 or None, source, kind). MUST match docs/LABELS_SCHEMA.md.
LABELS = {
    "bark": ("dog", "self", "point"), "whine": ("dog", "self", "point"),
    "growl": ("dog", "self", "point"), "howl": ("dog", "self", "point"),
    "yelp": ("dog", "self", "point"), "cough": ("coughing", "self", "point"),
    "sneeze": ("sneezing", "self", "point"), "snore": ("snoring", "self", "interval"),
    "pant": ("pant", "self", "interval"),
    "doorbell_knock": ("others", "none", "point"), "delivery": ("others", "none", "point"),
    "human_speech": ("others", "none", "point"), "other_dog": ("dog", "other_dog", "point"),
    "tv_dog": ("dog", "tv", "point"), "thunder_fireworks": ("others", "none", "point"),
    "appliance": ("others", "none", "point"),
    "owner_leave": (None, "na", "point"), "owner_return": (None, "na", "point"),
    "scratch_dig": (None, "self", "point"), "eat_drink": (None, "self", "point"),
    "quiet_negative": (None, "self", "interval"),
    "calib_clap": (None, "na", "point"), "calib_silence": (None, "na", "interval"),
}


def err(msg, errors):
    errors.append(msg)


def validate_label(i, o, errors):
    lid = o.get("label_id")
    if lid not in LABELS:
        return err(f"line {i}: unknown label_id {lid!r} (not in frozen set)", errors)
    exp_type7, exp_src, exp_kind = LABELS[lid]
    for k in ("label_id", "kind", "phone_utc_ms", "end_phone_utc_ms", "type7", "source",
              "distance_m", "collar_ref", "note"):
        if k not in o:
            err(f"line {i} ({lid}): missing field {k}", errors)
    if o.get("kind") != exp_kind:
        err(f"line {i} ({lid}): kind {o.get('kind')} != schema {exp_kind}", errors)
    if o.get("type7") != exp_type7:
        err(f"line {i} ({lid}): type7 {o.get('type7')} != schema {exp_type7}", errors)
    if o.get("source") != exp_src:
        err(f"line {i} ({lid}): source {o.get('source')} != schema {exp_src}", errors)
    if o.get("type7") is not None and o.get("type7") not in TYPE7:
        err(f"line {i} ({lid}): type7 not a model class", errors)
    if o.get("source") not in SOURCES:
        err(f"line {i} ({lid}): bad source", errors)
    if not isinstance(o.get("phone_utc_ms"), int):
        err(f"line {i} ({lid}): phone_utc_ms must be int ms", errors)
    end = o.get("end_phone_utc_ms")
    if exp_kind == "interval":
        if not isinstance(end, int):
            err(f"line {i} ({lid}): interval needs int end_phone_utc_ms", errors)
        elif end < o.get("phone_utc_ms", 0):
            err(f"line {i} ({lid}): interval end before start", errors)
    elif end is not None:
        err(f"line {i} ({lid}): point must have null end_phone_utc_ms", errors)
    cr = o.get("collar_ref")
    if cr is not None:
        for k in ("t_dev_us", "frame_rx_ts_ms", "link_age_ms"):
            if not isinstance(cr.get(k), int):
                err(f"line {i} ({lid}): collar_ref.{k} must be int", errors)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("path", help="a *.labels.jsonl file, or a dir containing one")
    ap.add_argument("--session", help="session.json (else auto-find next to labels)")
    a = ap.parse_args()

    labels_path = a.path
    if os.path.isdir(a.path):
        hits = glob.glob(os.path.join(a.path, "*.labels.jsonl"))
        if not hits:
            print("no *.labels.jsonl found", file=sys.stderr); sys.exit(2)
        labels_path = hits[0]
    sess_path = a.session or labels_path.replace(".labels.jsonl", ".session.json")

    errors: list[str] = []
    by_label: dict[str, int] = {}
    by_type7: dict[str, int] = {}
    by_source: dict[str, int] = {}
    n = 0
    with open(labels_path, encoding="utf-8") as f:
        for i, line in enumerate(f, 1):
            if not line.strip():
                continue
            try:
                o = json.loads(line)
            except json.JSONDecodeError as e:
                err(f"line {i}: bad JSON ({e})", errors); continue
            n += 1
            validate_label(i, o, errors)
            by_label[o.get("label_id")] = by_label.get(o.get("label_id"), 0) + 1
            by_type7[str(o.get("type7"))] = by_type7.get(str(o.get("type7")), 0) + 1
            by_source[str(o.get("source"))] = by_source.get(str(o.get("source")), 0) + 1

    sess = None
    if os.path.isfile(sess_path):
        sess = json.load(open(sess_path, encoding="utf-8"))
        if sess.get("schema") != SCHEMA:
            err(f"session schema {sess.get('schema')} != {SCHEMA}", errors)
        for k in ("session_id", "dog_id", "device_id", "started_utc_ms"):
            if not sess.get(k):
                err(f"session.json missing {k}", errors)
    else:
        err(f"session.json not found at {sess_path}", errors)

    print(f"labels: {n}   file: {labels_path}")
    print(f"  by label : {dict(sorted(by_label.items()))}")
    print(f"  by type7 : {dict(sorted(by_type7.items()))}")
    print(f"  by source: {dict(sorted(by_source.items()))}")
    if sess is not None:
        print(f"  session  : {sess.get('session_id')} dog={sess.get('dog_id')} "
              f"device={sess.get('device_id')} fw={sess.get('fw_version')} "
              f"time_syncs={len(sess.get('time_syncs', []))} reboots={len(sess.get('collar_reboots', []))}")
    if errors:
        print(f"\nINVALID — {len(errors)} problem(s):")
        for e in errors[:50]:
            print(f"  - {e}")
        sys.exit(1)
    print("\nVALID ✓")


if __name__ == "__main__":
    main()
