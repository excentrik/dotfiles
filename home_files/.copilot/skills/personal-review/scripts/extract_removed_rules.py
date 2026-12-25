#!/usr/bin/env python3
"""Extract removed prose rules and code blocks from unified diffs."""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import re
import stat
import sys
from dataclasses import dataclass
from pathlib import Path
from typing import Dict, Iterator, List, NoReturn, Optional, Sequence, Set, Tuple

from pr_common import TargetError, exclusive_write, validate_artifact_dir


PROSE_SUFFIXES = {
    ".md", ".rst", ".txt", ".yaml", ".yml", ".json", ".toml", ".ini",
    ".cfg", ".conf",
}
GIT_NEW_PATH_PREFIXES = ("b/", "w/", "i/", "c/", "o/")
GIT_PATH_PREFIXES = ("a/", *GIT_NEW_PATH_PREFIXES)
HUNK_RE = re.compile(
    r"^@@ -([0-9]+)(?:,([0-9]+))? \+([0-9]+)(?:,([0-9]+))? @@(?:.*)$"
)
NORMATIVE_RE = re.compile(
    r"\b(?:must|never|only|shall|reject|verify|confirm|always|ensure|ensures|"
    r"avoid|should|every)\b"
    r"|\bdo\s+not\b|\bdon['’]t\b|\brequir\w*\b|\bforbid\w*\b"
    r"|\bprohibit\w*\b|\bfail[\s-]+closed\b",
    re.IGNORECASE,
)
NUMBERED_ITEM_RE = re.compile(r"^\s{0,3}[0-9]+\.\s+\S")
BULLET_RE = re.compile(r"^\s{0,3}(?:[-*+]\s+|[0-9]{1,3}[.)]\s+)\S")
HEADING_RE = re.compile(r"^\s{0,3}#{1,6}\s+\S")
SETEXT_HEADING_RE = re.compile(r"^\s{0,3}(?:=+|-{3,})\s*$")
SENTENCE_END_RE = re.compile(r"[.!?][\"')\]]*$")
FENCE_RE = re.compile(r"^\s{0,3}(`{3,}|~{3,})(.*)$")
TOKEN_RE = re.compile(r"[a-z0-9][a-z0-9_-]*")
STOP_WORDS = {
    "a", "an", "and", "are", "as", "at", "be", "because", "before", "by",
    "can", "could", "do", "does", "for", "from", "has", "have", "if", "in",
    "into", "is", "it", "its", "may", "might", "must", "not", "of", "on",
    "or", "our", "than", "that", "the", "their", "then", "there",
    "these", "this", "those", "to", "was", "were", "will", "with", "would",
    "you", "your", "never", "only", "shall", "verify", "confirm", "require",
    "required", "requires", "requiring", "reject", "forbid", "forbids",
    "forbidden", "prohibit", "prohibits", "prohibited",
}


class ExtractError(Exception):
    """An invalid input or unsupported diff condition."""


@dataclass(frozen=True)
class DiffLine:
    path: str
    line_number: int
    text: str
    layer: Optional[str]
    hunk_id: int
    order: int
    removed: bool


@dataclass(frozen=True)
class ExtractedRule:
    kind: str
    path: str
    line_start: int
    line_end: int
    layer: Optional[str]
    text: str
    order: int


def fail(message: str) -> NoReturn:
    raise ExtractError(message)


def read_regular_file(path: Path) -> bytes:
    """Read one regular file without following a final-component symlink."""
    nofollow = getattr(os, "O_NOFOLLOW", None)
    if nofollow is None:
        fail("this platform cannot safely reject diff symlinks")
    try:
        fd = os.open(
            str(path),
            os.O_RDONLY
            | nofollow
            | getattr(os, "O_CLOEXEC", 0)
            | getattr(os, "O_NONBLOCK", 0),
        )
    except OSError as exc:
        fail("diff must be an existing regular non-symlink file: {}".format(exc))
    try:
        if not stat.S_ISREG(os.fstat(fd).st_mode):
            fail("diff must be an existing regular non-symlink file")
        chunks = []
        while True:
            chunk = os.read(fd, 1024 * 1024)
            if not chunk:
                break
            chunks.append(chunk)
        return b"".join(chunks)
    except OSError as exc:
        fail("cannot read diff: {}".format(exc))
    finally:
        os.close(fd)


def parse_layer_marker(line: str) -> Optional[Tuple[str, str]]:
    for kind, prefix, suffix in (
        ("begin", "=== BEGIN LAYER: ", " ==="),
        ("end", "=== END LAYER: ", " ==="),
        ("begin", "BEGIN LAYER: ", ""),
        ("end", "END LAYER: ", ""),
    ):
        if not (line.startswith(prefix) and line.endswith(suffix)):
            continue
        tag = line[len(prefix):len(line) - len(suffix)]
        if tag:
            return kind, tag
    return None


def _update_layer(layer: Optional[str], marker: Tuple[str, str]) -> Optional[str]:
    kind, tag = marker
    if kind == "begin":
        if layer is not None:
            fail("nested capture layer markers are invalid")
        return tag
    if layer != tag:
        fail("capture layer end marker does not match its begin marker")
    return None


def _take_quoted_path(value: str) -> Tuple[str, str]:
    escaped = False
    for index in range(1, len(value)):
        char = value[index]
        if char == '"' and not escaped:
            return value[:index + 1], value[index + 1:]
        escaped = char == "\\" and not escaped
    fail("malformed quoted unified-diff path")


def _decode_quoted_path(value: str) -> str:
    token, _ = _take_quoted_path(value)
    if len(token) < 2 or not token.startswith('"') or not token.endswith('"'):
        fail("malformed quoted unified-diff path")

    escapes = {
        "a": 0x07,
        "b": 0x08,
        "f": 0x0C,
        "n": 0x0A,
        "r": 0x0D,
        "t": 0x09,
        "v": 0x0B,
        "\\": 0x5C,
        '"': 0x22,
    }
    buf = bytearray()
    index = 1
    end = len(token) - 1
    while index < end:
        char = token[index]
        if char != "\\":
            try:
                buf.extend(char.encode("utf-8"))
            except UnicodeEncodeError:
                fail("malformed quoted unified-diff path")
            index += 1
            continue

        index += 1
        if index >= end:
            fail("malformed quoted unified-diff path")
        escape = token[index]
        if escape in escapes:
            buf.append(escapes[escape])
            index += 1
            continue
        if "0" <= escape <= "7":
            octal = token[index:index + 3]
            if len(octal) != 3 or any(char not in "01234567" for char in octal):
                fail("malformed quoted unified-diff path")
            octal_value = int(octal, 8)
            if octal_value > 0xFF:
                fail("malformed quoted unified-diff path")
            buf.append(octal_value)
            index += 3
            continue
        fail("malformed quoted unified-diff path")

    return bytes(buf).decode("utf-8", "surrogateescape")


def parse_header_path(value: str) -> Optional[str]:
    """Decode a unified-diff file header, including Git-quoted paths."""
    if value.startswith('"'):
        value = _decode_quoted_path(value)
    else:
        value = value.partition("\t")[0]
    if value.startswith(GIT_PATH_PREFIXES):
        value = value[2:]
    return value or None


def parse_rename_path(value: str) -> Optional[str]:
    """Decode a Git rename path without treating it as an a/ or b/ header path."""
    if value.startswith('"'):
        value = _decode_quoted_path(value)
    return value or None


def _decode_git_diff_path(value: str, prefixes: Tuple[str, ...]) -> str:
    path = _decode_quoted_path(value) if value.startswith('"') else value
    if path == "/dev/null":
        return path
    if not path.startswith(prefixes) or path[2:] == "":
        fail("malformed unified-diff git header")
    return path[2:]


def _identical_unquoted_path(value: str) -> Optional[str]:
    # A space may be part of a path. Only an unambiguous identical pair is usable.
    paths = set()
    for prefix in GIT_NEW_PATH_PREFIXES:
        separator = " " + prefix
        offset = 0
        while (split_at := value.find(separator, offset)) >= 0:
            try:
                old_path = _decode_git_diff_path(
                    value[:split_at], GIT_PATH_PREFIXES)
                new_path = _decode_git_diff_path(
                    prefix + value[split_at + len(separator):],
                    GIT_NEW_PATH_PREFIXES)
            except ExtractError:
                old_path = new_path = None
            if old_path is not None and old_path == new_path:
                paths.add(old_path)
            offset = split_at + 1
    return next(iter(paths)) if len(paths) == 1 else None


def parse_git_diff_paths(line: str) -> Tuple[Optional[str], Optional[str]]:
    """Read both paths from a diff --git header as fallback file paths."""
    if not line.startswith("diff --git "):
        fail("malformed unified-diff git header")
    remainder = line[len("diff --git "):]
    if remainder.startswith('"'):
        old_part, remaining = _take_quoted_path(remainder)
        if not remaining.startswith(" "):
            fail("malformed unified-diff git header")
        new_remainder = remaining[1:]
        if new_remainder.startswith('"'):
            new_part, trailing = _take_quoted_path(new_remainder)
            if trailing:
                fail("malformed unified-diff git header")
        else:
            new_part = new_remainder
    elif '"' in remainder:
        quote_index = remainder.index('"')
        if quote_index == 0 or remainder[quote_index - 1] != " ":
            fail("malformed unified-diff git header")
        old_part = remainder[:quote_index - 1]
        new_part, trailing = _take_quoted_path(remainder[quote_index:])
        if trailing:
            fail("malformed unified-diff git header")
    else:
        separators = remainder.count(" ")
        if separators == 0:
            fail("malformed unified-diff git header")
        if separators > 1:
            path = _identical_unquoted_path(remainder)
            return path, path
        old_part, new_part = remainder.split(" ")

    old_path = _decode_git_diff_path(old_part, GIT_PATH_PREFIXES)
    new_path = _decode_git_diff_path(new_part, GIT_NEW_PATH_PREFIXES)
    return old_path, new_path


def _read_hunk(
    lines: Iterator[str], header: str, old_path: Optional[str], new_path: Optional[str],
    layer: Optional[str], hunk_id: int, order: int,
) -> Tuple[List[DiffLine], List[DiffLine], int]:
    match = HUNK_RE.match(header)
    if match is None:
        fail("unsupported or malformed unified-diff hunk header")
    if old_path is None or new_path is None:
        fail("unified-diff hunk is missing file headers")
    old_line, old_count, new_line, new_count = (int(value or "1") for value in match.groups())
    old_end, new_end = old_line + old_count, new_line + new_count
    old_lines, additions = [], []

    while old_line < old_end or new_line < new_end:
        line = next(lines, None)
        if line is None:
            fail("unified-diff hunk ended before its declared line counts")
        if line == r"\ No newline at end of file":
            continue
        # Git may omit the context prefix on a blank line.
        marker, content = (line[0], line[1:]) if line else (" ", "")
        old_done, new_done = old_line == old_end, new_line == new_end
        if marker not in " -+" or (not line and (old_done or new_done)):
            fail("malformed unified-diff hunk line")
        takes_old, takes_new = marker != "+", marker != "-"
        if (takes_old and old_done) or (takes_new and new_done):
            fail("unified-diff hunk line does not match its declared counts")
        if takes_old:
            old_lines.append(DiffLine(
                old_path, old_line, content, layer, hunk_id, order, marker == "-"
            ))
            old_line += 1
        if marker == "+":
            additions.append(DiffLine(new_path, new_line, content, layer, hunk_id, order, False))
        if takes_new:
            new_line += 1
        order += 1
    return old_lines, additions, order


def parse_unified_diff(
    text: str,
) -> Tuple[List[DiffLine], List[DiffLine], List[List[DiffLine]]]:
    removed: List[DiffLine] = []
    added: List[DiffLine] = []
    old_hunks: List[List[DiffLine]] = []
    old_path: Optional[str] = None
    new_path: Optional[str] = None
    layer: Optional[str] = None
    saw_hunk = False
    hunk_id = 0
    order = 0

    raw_lines = text.split("\n")
    if text.endswith("\n"):
        raw_lines.pop()
    lines = (line.removesuffix("\r") for line in raw_lines)
    for line in lines:
        marker = parse_layer_marker(line)
        if marker is not None:
            layer = _update_layer(layer, marker)
            old_path = None
            new_path = None
            saw_hunk = False
        elif line.startswith("diff --git "):
            old_path, new_path = parse_git_diff_paths(line)
            saw_hunk = False
        elif line.startswith("rename from "):
            old_path = parse_rename_path(line[len("rename from "):])
        elif line.startswith("rename to "):
            new_path = parse_rename_path(line[len("rename to "):])
        elif line.startswith("--- "):
            old_path = parse_header_path(line[4:])
            saw_hunk = False
        elif line.startswith("+++ "):
            new_path = parse_header_path(line[4:])
            saw_hunk = False
        elif line.startswith("@@"):
            hunk_id += 1
            old_lines, additions, order = _read_hunk(
                lines, line, old_path, new_path, layer, hunk_id, order
            )
            if old_lines:
                old_hunks.append(old_lines)
                removed.extend(item for item in old_lines if item.removed)
            added.extend(additions)
            saw_hunk = True
        elif line == r"\ No newline at end of file":
            continue
        elif line.startswith(("+", "-")) or (saw_hunk and line.startswith(" ")):
            fail("unexpected hunk content outside declared counts")

    if layer is not None:
        fail("capture layer begin marker has no matching end marker")
    return removed, added, old_hunks


def is_prose_path(path: str) -> bool:
    return Path(path).suffix.lower() in PROSE_SUFFIXES


_FencedKey = Tuple[int, int, str, Optional[str]]


def _file_key(item: DiffLine) -> Tuple[str, Optional[str]]:
    return item.path, item.layer


def _fenced_key(item: DiffLine) -> _FencedKey:
    return item.hunk_id, item.line_number, item.path, item.layer


def _rule_from_lines(kind: str, lines: Sequence[DiffLine]) -> ExtractedRule:
    first = lines[0]
    return ExtractedRule(
        kind, first.path, first.line_number, lines[-1].line_number, first.layer,
        "\n".join(item.text for item in lines), first.order,
    )


def _extract_fenced_hunk(
    hunk: Sequence[DiffLine], fence: Optional[str],
    blocks: List[ExtractedRule], fenced_keys: Set[_FencedKey],
) -> Optional[str]:
    current: List[DiffLine] = []

    def flush() -> None:
        if current:
            blocks.append(_rule_from_lines("code_block", current))
            current.clear()

    for item in hunk:
        if not is_prose_path(item.path):
            flush()
            fence = None
            continue
        match = FENCE_RE.match(item.text)
        if fence is None and match is None:
            continue
        closes = (
            fence is not None and match is not None
            and match[1].startswith(fence) and not match[2].strip()
        )
        if item.removed:
            current.append(item)
            fenced_keys.add(_fenced_key(item))
        if not item.removed or closes:
            flush()
        if closes:
            fence = None
        elif fence is None and match is not None:
            fence = match[1]
    flush()
    return fence


def extract_fenced_blocks(hunks: Sequence[Sequence[DiffLine]]) -> Tuple[
    List[ExtractedRule], Set[_FencedKey]
]:
    blocks: List[ExtractedRule] = []
    fenced_keys: Set[_FencedKey] = set()
    open_fences: Dict[Tuple[str, Optional[str]], Tuple[int, str]] = {}

    for hunk in hunks:
        key = _file_key(hunk[0])
        previous = open_fences.pop(key, None)
        fence = previous[1] if previous and hunk[0].line_number <= previous[0] + 1 else None
        fence = _extract_fenced_hunk(hunk, fence, blocks, fenced_keys)
        if fence is not None:
            open_fences[key] = hunk[-1].line_number, fence

    return blocks, fenced_keys


def _starts_prose_group(previous: DiffLine, item: DiffLine) -> bool:
    return (
        previous.hunk_id != item.hunk_id
        or _file_key(previous) != _file_key(item)
        or previous.line_number + 1 != item.line_number
        or bool(BULLET_RE.match(item.text) or SENTENCE_END_RE.search(previous.text.strip()))
    )


def _prose_groups(
    removed: Sequence[DiffLine], fenced_keys: Set[_FencedKey],
) -> Iterator[List[DiffLine]]:
    current: List[DiffLine] = []
    for item in removed:
        boundary = (
            not is_prose_path(item.path) or _fenced_key(item) in fenced_keys
            or not item.text.strip()
        )
        heading = not boundary and (
            HEADING_RE.match(item.text) or SETEXT_HEADING_RE.match(item.text)
        )
        if current and (boundary or heading or _starts_prose_group(current[-1], item)):
            yield current
            current = []
        if boundary:
            continue
        if heading:
            yield [item]
        else:
            current.append(item)
    if current:
        yield current


def _normative_records(
    removed: Sequence[DiffLine], fenced_keys: Set[_FencedKey],
) -> List[ExtractedRule]:
    records = []
    for group in _prose_groups(removed, fenced_keys):
        rule = _rule_from_lines("normative_rule", group)
        if NORMATIVE_RE.search(rule.text) or NUMBERED_ITEM_RE.match(group[0].text):
            records.append(rule)
    return records


def _tokens(text: str) -> Set[str]:
    return {
        token for token in TOKEN_RE.findall(text.lower())
        if token not in STOP_WORDS and len(token) >= 3
    }


def _index_added_lines(
    added: Sequence[DiffLine],
) -> Tuple[List[Set[str]], Dict[str, List[int]], List[Tuple[int, int]]]:
    token_sets: List[Set[str]] = []
    inverted_index: Dict[str, List[int]] = {}
    for index, item in enumerate(added):
        tokens = _tokens(item.text)
        token_sets.append(tokens)
        if item.path:
            for token in tokens:
                inverted_index.setdefault(token, []).append(index)

    run_bounds: List[Tuple[int, int]] = [(0, 0)] * len(added)
    run_start = 0
    for index in range(1, len(added) + 1):
        if index < len(added) and (
            _file_key(added[index]) == _file_key(added[index - 1])
            and added[index].line_number == added[index - 1].line_number + 1
        ):
            continue
        bounds = (run_start, index)
        for run_index in range(run_start, index):
            run_bounds[run_index] = bounds
        run_start = index
    return token_sets, inverted_index, run_bounds


@dataclass(frozen=True)
class _RelocationMatch:
    path: str
    layer: str
    start_line: int
    end_line: int
    score: float

    def overlaps(self, other: "_RelocationMatch") -> bool:
        return (
            self.path == other.path and self.layer == other.layer
            and self.start_line <= other.end_line and other.start_line <= self.end_line
        )


def _score_windows(
    windows: Sequence[Tuple[int, int]], rule_tokens: Set[str],
    added: Sequence[DiffLine],
    token_sets: Sequence[Set[str]],
) -> Iterator[_RelocationMatch]:
    for start, size in windows:
        end = start + size
        if end > len(added):
            continue
        window = added[start:end]
        first = window[0]
        key = _file_key(first)
        if any(
            _file_key(item) != key
            or item.line_number != first.line_number + offset
            for offset, item in enumerate(window)
        ):
            continue
        window_tokens = set().union(*token_sets[start:end])
        shared = rule_tokens & window_tokens
        if not shared:
            continue
        score = len(shared) / len(rule_tokens | window_tokens)
        if score >= 0.35:
            yield _RelocationMatch(
                first.path, first.layer or "", first.line_number, window[-1].line_number,
                score,
            )


def _select_matches(matches: Iterator[_RelocationMatch]) -> List[Dict[str, object]]:
    ranked = sorted(matches, key=lambda match: (
        -match.score, match.end_line - match.start_line + 1,
        match.path, match.start_line, match.layer,
    ))
    selected: List[_RelocationMatch] = []
    for match in ranked:
        if any(match.overlaps(previous) for previous in selected):
            continue
        selected.append(match)
        if len(selected) == 3:
            break
    return [
        {
            "path": match.path, "line": match.start_line, "layer": match.layer,
            "score": round(match.score, 3),
        }
        for match in selected
    ]


def relocation_candidates(
    rule: ExtractedRule,
    added: Sequence[DiffLine],
    added_token_sets: Sequence[Set[str]],
    inverted_index: Dict[str, List[int]],
    added_run_bounds: Sequence[Tuple[int, int]],
) -> List[Dict[str, object]]:
    rule_tokens = _tokens(rule.text)
    if not rule_tokens:
        return []
    max_window_size = min(max(rule.line_end - rule.line_start + 3, 3), 12)
    matched_indices = {
        index
        for token in rule_tokens
        for index in inverted_index.get(token, ())
    }
    windows = set()
    for matched_index in matched_indices:
        run_start, run_end = added_run_bounds[matched_index]
        for size in range(1, min(max_window_size, run_end - run_start) + 1):
            first_start = max(run_start, matched_index - size + 1)
            last_start = min(matched_index, run_end - size)
            windows.update(
                (start, size) for start in range(first_start, last_start + 1)
            )
    return _select_matches(
        _score_windows(sorted(windows), rule_tokens, added, added_token_sets)
    )


def _report_item(
    index: int, rule: ExtractedRule, candidates: List[Dict[str, object]],
) -> Dict[str, object]:
    return {
        "id": f"removed-{index:06d}",
        "path": rule.path,
        "layer": rule.layer,
        "start_line": rule.line_start,
        "end_line": rule.line_end,
        "side": "LEFT",
        "kind": rule.kind,
        "text": rule.text[:500],
        "text_truncated": len(rule.text) > 500,
        "status": "likely_relocated" if candidates else "unmatched",
        "candidate_matches": candidates,
    }


def _report_items(
    rules: Sequence[ExtractedRule], added: Sequence[DiffLine],
) -> List[Dict[str, object]]:
    added_token_sets, added_token_index, added_run_bounds = _index_added_lines(added)
    items = []
    for index, rule in enumerate(rules, 1):
        candidates = relocation_candidates(
            rule, added, added_token_sets, added_token_index, added_run_bounds
        )
        items.append(_report_item(index, rule, candidates))
    return items


def _summarize(items: Sequence[Dict[str, object]], skipped_count: int) -> Dict[str, int]:
    relocated = sum(item["status"] == "likely_relocated" for item in items)
    return {
        "total_removed_items": len(items),
        "unmatched_count": len(items) - relocated,
        "likely_relocated_count": relocated,
        "skipped_files_count": skipped_count,
        "normative_count": sum(item["kind"] == "normative_rule" for item in items),
        "code_block_count": sum(item["kind"] == "code_block" for item in items),
    }


def build_report(data: bytes, source_path: str) -> Dict[str, object]:
    removed, added, old_hunks = parse_unified_diff(data.decode("utf-8", "surrogateescape"))
    blocks, fenced_keys = extract_fenced_blocks(old_hunks)
    rules = _normative_records(removed, fenced_keys) + blocks
    rules.sort(key=lambda item: (item.order, item.path, item.line_start, item.kind))
    extracted = _report_items(rules, added)

    prose_files, skipped_files = [], []
    for path in sorted({item.path for item in removed}):
        (prose_files if is_prose_path(path) else skipped_files).append(path)
    line_count = data.count(b"\n") + bool(data and not data.endswith(b"\n"))
    return {
        "diff_path": source_path,
        "diff_sha256": hashlib.sha256(data).hexdigest(),
        "diff_lines": line_count,
        "files_with_removals": prose_files,
        "skipped_files_with_removals": skipped_files,
        "removed_items": extracted,
        "summary": _summarize(extracted, len(skipped_files)),
    }


def _parse_args(argv: Optional[Sequence[str]]) -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description="Extract removed prose rules and fenced blocks from a unified diff."
    )
    parser.add_argument("--diff", required=True, help="regular, non-symlink unified diff file")
    parser.add_argument("--expected-sha256")
    parser.add_argument("--artifact-dir")
    parser.add_argument("--output")
    parser.add_argument("--repo-root")
    args = parser.parse_args(argv)

    if (args.artifact_dir is None) != (args.output is None):
        fail("--artifact-dir and --output must be supplied together")
    if args.repo_root is not None and args.artifact_dir is None:
        fail("--repo-root requires --artifact-dir and --output")
    if args.expected_sha256 is not None and not re.fullmatch(
        r"[0-9a-fA-F]{64}", args.expected_sha256
    ):
        fail("--expected-sha256 must be 64 hexadecimal characters")
    return args


def _write_report(report: Dict[str, object], args: argparse.Namespace) -> None:
    encoded = (json.dumps(report, ensure_ascii=True, indent=2, sort_keys=True) + "\n").encode(
        "utf-8"
    )
    if args.output is None:
        sys.stdout.buffer.write(encoded)
        return
    artifact_dir = validate_artifact_dir(
        Path(args.artifact_dir), Path(args.repo_root) if args.repo_root else None
    )
    exclusive_write(artifact_dir, args.output, encoded)


def main(argv: Optional[Sequence[str]] = None) -> int:
    args = _parse_args(argv)
    data = read_regular_file(Path(args.diff))
    if (
        args.expected_sha256 is not None
        and hashlib.sha256(data).hexdigest() != args.expected_sha256.lower()
    ):
        fail("--expected-sha256 does not match the diff")
    _write_report(build_report(data, args.diff), args)
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except (ExtractError, TargetError) as exc:
        print("extract_removed_rules.py: {}".format(exc), file=sys.stderr)
        raise SystemExit(1)
