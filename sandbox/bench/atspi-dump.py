#!/usr/bin/env python3
"""AT-SPI2 accessibility tree snapshot extractor and normalizer."""

from __future__ import annotations

import argparse
import datetime
import json
import math
import re
import sys
from typing import Any

ROLE_ALIASES = {
    "push button": "button",
    "entry": "textbox",
    "text": "textbox",
    "password text": "password",
    "combo box": "combobox",
    "check box": "checkbox",
    "radio button": "radio",
    "menu item": "menuitem",
    "page tab": "tab",
    "list item": "listitem",
    "toggle button": "switch",
    "spin button": "spinbutton",
    "slider": "slider",
    "link": "link",
    "dialog": "dialog",
    "alert": "dialog",
    "heading": "heading",
    "status bar": "status",
    "statusbar": "status",
    "status": "status",
    "search box": "textbox",
    "searchbox": "textbox",
}

INTERACTIVE_ROLES = {
    "button",
    "checkbox",
    "combobox",
    "link",
    "listitem",
    "menuitem",
    "option",
    "password",
    "radio",
    "slider",
    "spinbutton",
    "switch",
    "tab",
    "textbox",
    "treeitem",
}


def normalize_role(raw_role: Any) -> str:
    if not isinstance(raw_role, str):
        raw_role = ""
    cleaned = raw_role.strip().lower()
    cleaned = re.sub(r"[_-]+", " ", cleaned)
    cleaned = re.sub(r"\s+", " ", cleaned)
    return ROLE_ALIASES.get(cleaned, cleaned)


def normalize_states(raw_states: Any) -> list[str]:
    if not isinstance(raw_states, list):
        return []
    unique = set()
    for state in raw_states:
        if not isinstance(state, str):
            continue
        normalized = state.strip().lower()
        if normalized:
            unique.add(normalized)
    return sorted(unique)


def read_bounds(raw_bounds: Any) -> dict[str, float | int] | None:
    if not isinstance(raw_bounds, dict):
        return None
    values = []
    for key in ("x", "y", "width", "height"):
        value = raw_bounds.get(key)
        if isinstance(value, bool) or not isinstance(value, (int, float)):
            return None
        if not math.isfinite(value):
            return None
        values.append(value)
    x, y, width, height = values
    if width <= 0 or height <= 0:
        return None
    return {"x": x, "y": y, "width": width, "height": height}


def js_round(value: float) -> int:
    return int(math.floor(value + 0.5))


def limit_int(value: int, fallback: int) -> int:
    if not isinstance(value, int) or value < 0:
        return fallback
    return value


def normalize_tree(
    root: Any,
    *,
    app: str,
    captured_at: str | None,
    max_depth: int,
    max_nodes: int,
    max_name_length: int = 120,
    max_value_length: int = 120,
    require_visible: bool = True,
) -> dict[str, Any]:
    max_depth = limit_int(max_depth, 25)
    max_nodes = limit_int(max_nodes, 500)
    nodes: list[dict[str, Any]] = []

    def visit(node: Any, depth: int) -> None:
        if len(nodes) >= max_nodes:
            return
        if depth > max_depth:
            return
        if not isinstance(node, dict):
            return

        raw_role = node.get("role")
        role = normalize_role(raw_role if isinstance(raw_role, str) else "")
        raw_states = node.get("states")
        states = normalize_states(raw_states)
        states_present = isinstance(raw_states, list)
        bounds = read_bounds(node.get("bounds"))
        raw_name = node.get("name")
        base_name = raw_name.strip() if isinstance(raw_name, str) else ""

        explicit_hidden = "hidden" in states or "invisible" in states
        has_visible_state = "visible" in states or "showing" in states
        visibility_ok = (not explicit_hidden) and (
            (not require_visible) or (not states_present) or has_visible_state
        )
        is_interactive = role in INTERACTIVE_ROLES
        raw_value = node.get("value")
        trimmed_value = raw_value.strip() if isinstance(raw_value, str) else ""
        is_named_landmark = (
            (role in ("heading", "dialog") and base_name != "")
            or (role == "status" and (base_name != "" or trimmed_value != ""))
        )
        eligible = bounds is not None and visibility_ok and (is_interactive or is_named_landmark)

        if eligible and bounds is not None:
            name = base_name[:max_name_length]
            entry: dict[str, Any] = {
                "id": f"n{len(nodes) + 1}",
                "role": role,
                "name": name,
            }
            if trimmed_value:
                entry["value"] = trimmed_value[:max_value_length]
            entry["bounds"] = bounds
            entry["center"] = {
                "x": js_round(float(bounds["x"]) + float(bounds["width"]) / 2),
                "y": js_round(float(bounds["y"]) + float(bounds["height"]) / 2),
            }
            entry["states"] = states
            nodes.append(entry)

        if len(nodes) >= max_nodes:
            return
        if depth >= max_depth:
            return
        children = node.get("children")
        if isinstance(children, list):
            for child in children:
                if len(nodes) >= max_nodes:
                    break
                visit(child, depth + 1)

    visit(root, 0)
    if captured_at is None:
        captured_at = (
            datetime.datetime.now(datetime.timezone.utc)
            .isoformat(timespec="milliseconds")
            .replace("+00:00", "Z")
        )
    return {
        "version": 1,
        "capturedAt": captured_at,
        "app": app,
        "nodes": nodes,
    }


def extract_raw_root(data: Any, default_app: str) -> tuple[Any, str, str | None]:
    if not isinstance(data, dict):
        raise ValueError("raw AT-SPI JSON must be an object")
    app = default_app
    captured_at = None
    if isinstance(data.get("app"), str):
        app = data["app"]
    if isinstance(data.get("capturedAt"), str):
        captured_at = data["capturedAt"]
    if isinstance(data.get("root"), dict):
        return data["root"], app, captured_at
    if isinstance(data.get("nodes"), list):
        root = {"role": "application", "name": app, "children": data["nodes"]}
        return root, app, captured_at
    return data, app, captured_at


def fetch_live_tree(app_substring: str, max_depth: int, max_nodes: int) -> tuple[dict[str, Any], str]:
    try:
        import pyatspi  # type: ignore[import-not-found]
    except Exception as exc:  # pragma: no cover - depends on host packages
        print(
            "atspi-dump: pyatspi is not available; install python3-pyatspi or use --from-json",
            file=sys.stderr,
        )
        raise SystemExit(2) from exc

    state_name_by_value: dict[int, str] = {}
    value_to_name = getattr(pyatspi, "STATE_VALUE_TO_NAME", None)
    if isinstance(value_to_name, dict):
        for key, label in value_to_name.items():
            if isinstance(key, int) and isinstance(label, str):
                cleaned = label.strip().lower()
                if cleaned.startswith("state_"):
                    cleaned = cleaned[6:]
                state_name_by_value[int(key)] = cleaned
    for attr in dir(pyatspi):
        if not attr.startswith("STATE_") or attr == "STATE_VALUE_TO_NAME":
            continue
        value = getattr(pyatspi, attr)
        if isinstance(value, int):
            state_name_by_value.setdefault(int(value), attr[6:].lower())
    state_type = getattr(pyatspi, "StateType", None)
    if state_type is not None:
        for attr in dir(state_type):
            if not attr.isupper():
                continue
            value = getattr(state_type, attr)
            if isinstance(value, int):
                cleaned = attr.lower()
                if cleaned.startswith("state_"):
                    cleaned = cleaned[6:]
                state_name_by_value.setdefault(int(value), cleaned)

    desktop = pyatspi.Registry.getDesktop(0)
    target = None
    needle = app_substring.lower()
    for index in range(desktop.childCount):
        try:
            app_node = desktop.getChildAtIndex(index)
        except Exception:
            continue
        if app_node is None:
            continue
        name = ""
        try:
            name = app_node.name or ""
        except Exception:
            name = ""
        if needle in name.lower():
            target = app_node
            break
    if target is None:
        raise RuntimeError(f"no AT-SPI application matching {app_substring!r}")

    def state_names(accessible: Any) -> list[str]:
        names: list[str] = []
        try:
            state_set = accessible.getState()
            for state in state_set.getStates():
                nick = getattr(state, "value_nick", None)
                if isinstance(nick, str) and nick.strip():
                    cleaned = nick.strip().lower().replace("-", "_")
                    if cleaned.startswith("state_"):
                        cleaned = cleaned[6:]
                    names.append(cleaned)
                    continue
                name = state_name_by_value.get(int(state))
                if name is not None:
                    names.append(name)
        except Exception:
            return []
        return names

    counter = 0

    def collect_descendant_text(node: dict[str, Any]) -> list[str]:
        texts: list[str] = []
        children = node.get("children")
        if not isinstance(children, list):
            return texts
        for child in children:
            if not isinstance(child, dict):
                continue
            child_role = child.get("role")
            cleaned = ""
            if isinstance(child_role, str):
                cleaned = re.sub(r"[_-]+", " ", child_role.strip().lower())
                cleaned = re.sub(r"\s+", " ", cleaned)
            if cleaned in ("static", "static text", "label", "text"):
                name = child.get("name")
                if isinstance(name, str) and name.strip():
                    texts.append(name.strip())
                value_text = child.get("value")
                if isinstance(value_text, str) and value_text.strip():
                    texts.append(value_text.strip())
            texts.extend(collect_descendant_text(child))
        return texts

    def build_raw(accessible: Any, depth: int) -> dict[str, Any]:
        nonlocal counter
        counter += 1
        role = "unknown"
        try:
            role = accessible.getRoleName()
        except Exception:
            pass
        name = ""
        try:
            name = accessible.name or ""
        except Exception:
            pass
        value = ""
        try:
            text = accessible.queryText()
            if text.characterCount > 0:
                extracted = text.getText(0, min(text.characterCount, 500)) or ""
                value = extracted.replace("\ufffc", "").strip()
        except Exception:
            pass
        if not value:
            try:
                current = accessible.queryValue().currentValue
                if isinstance(current, (int, float)) and not isinstance(current, bool):
                    numeric = float(current)
                    if math.isfinite(numeric):
                        value = str(int(numeric)) if numeric == int(numeric) else str(current)
                elif isinstance(current, str):
                    value = current.replace("\ufffc", "").strip()
            except Exception:
                pass
        bounds = None
        try:
            extents = accessible.queryComponent().getExtents(pyatspi.DESKTOP_COORDS)
            bounds = {
                "x": int(extents.x),
                "y": int(extents.y),
                "width": int(extents.width),
                "height": int(extents.height),
            }
        except Exception:
            bounds = None
        raw: dict[str, Any] = {
            "role": role,
            "name": name,
            "value": value,
            "bounds": bounds,
            "states": state_names(accessible),
            "children": [],
        }
        if depth < max_depth and counter < max_nodes * 4:
            try:
                count = accessible.childCount
            except Exception:
                count = 0
            for index in range(min(count, max_nodes * 2)):
                if counter >= max_nodes * 4:
                    break
                try:
                    child = accessible.getChildAtIndex(index)
                except Exception:
                    continue
                if child is not None:
                    raw["children"].append(build_raw(child, depth + 1))
        if not value and isinstance(role, str):
            cleaned_role = re.sub(r"[_-]+", " ", role.strip().lower())
            cleaned_role = re.sub(r"\s+", " ", cleaned_role)
            if normalize_role(role) == "status" or cleaned_role in ("status bar", "statusbar", "status"):
                if not name.strip():
                    collected = collect_descendant_text(raw)
                    if collected:
                        value = " ".join(dict.fromkeys(collected))
                        raw["value"] = value
        return raw

    app_name = app_substring
    try:
        app_name = target.name or app_substring
    except Exception:
        pass
    return build_raw(target, 0), app_name


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Dump a normalized AT-SPI2 accessibility snapshot.")
    parser.add_argument("--app", default="chromium", help="application name substring to match")
    parser.add_argument("--max-nodes", type=int, default=500, help="maximum interactive nodes to emit")
    parser.add_argument("--max-depth", type=int, default=25, help="maximum tree traversal depth")
    parser.add_argument("--from-json", dest="from_json", default=None, help="read a raw tree JSON file")
    parser.add_argument("--pretty", action="store_true", help="pretty-print JSON output")
    args = parser.parse_args(argv)

    max_nodes = max(0, args.max_nodes)
    max_depth = max(0, args.max_depth)

    if args.from_json is not None:
        try:
            with open(args.from_json, "r", encoding="utf-8") as handle:
                data = json.load(handle)
            root, app, captured_at = extract_raw_root(data, args.app)
        except Exception as exc:
            print(f"atspi-dump: failed to read raw tree: {exc}", file=sys.stderr)
            return 1
    else:
        try:
            root, app = fetch_live_tree(args.app, max_depth, max_nodes)
        except SystemExit:
            raise
        except Exception as exc:  # pragma: no cover - live path
            print(f"atspi-dump: live capture failed: {exc}", file=sys.stderr)
            return 1
        captured_at = None

    snapshot = normalize_tree(
        root,
        app=app,
        captured_at=captured_at,
        max_depth=max_depth,
        max_nodes=max_nodes,
    )
    if args.pretty:
        print(json.dumps(snapshot, indent=2, ensure_ascii=False))
    else:
        print(json.dumps(snapshot, separators=(",", ":"), ensure_ascii=False))
    return 0


if __name__ == "__main__":
    sys.exit(main())
