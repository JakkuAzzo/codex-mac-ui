#!/usr/bin/env python3
"""Find matching project-note text and chat event strings with physical lines."""
import argparse
import json
import os
import sys
from pathlib import Path

SKIP = {'.git', 'node_modules', '.venv', 'venv', '__pycache__'}
EXTENSIONS = {'.md', '.txt', '.jsonl'}


def strings(value):
    if isinstance(value, str):
        yield value
    elif isinstance(value, list):
        for item in value:
            yield from strings(item)
    elif isinstance(value, dict):
        for item in value.values():
            yield from strings(item)


def candidates(paths):
    for raw in paths:
        root = Path(raw).expanduser()
        if root.is_file():
            yield root
        elif root.is_dir():
            for base, dirs, files in os.walk(root, followlinks=False):
                dirs[:] = sorted(d for d in dirs if d not in SKIP)
                for name in sorted(files):
                    path = Path(base) / name
                    if path.suffix.lower() in EXTENSIONS and not path.is_symlink():
                        yield path
        else:
            print('Cannot access: ' + str(root), file=sys.stderr)


def preview(text, term):
    text = ' '.join(text.split())
    index = text.casefold().find(term)
    return ('…' if index > 70 else '') + text[max(0, index - 70):index + len(term) + 110] + ('…' if len(text) > index + len(term) + 110 else '')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--query', required=True, help='case-insensitive literal search text')
    parser.add_argument('--limit', type=int, default=100, help='maximum results (default: 100)')
    parser.add_argument('paths', nargs='+', help='files or directories to search')
    args = parser.parse_args()
    if not args.query.strip() or args.limit < 1:
        parser.error('query must be nonempty and limit must be positive')
    term, count, errors = args.query.casefold(), 0, 0
    missing = [p for p in args.paths if not Path(p).expanduser().exists()]
    if missing:
        for path in missing:
            print('Cannot access: ' + path, file=sys.stderr)
        errors += len(missing)
    for path in candidates(args.paths):
        try:
            with path.open(encoding='utf-8') as stream:
                for number, line in enumerate(stream, 1):
                    if term not in line.casefold():
                        continue
                    if path.suffix.lower() == '.jsonl':
                        try:
                            obj = json.loads(line)
                        except (json.JSONDecodeError, UnicodeError):
                            print(f'Malformed JSON: {path}:{number}', file=sys.stderr)
                            errors += 1
                            continue
                        if obj.get('type') not in ('response_item', 'event_msg'):
                            continue
                        payload = obj.get('payload', {})
                        if payload.get('role') in ('developer', 'system') or payload.get('type') in ('token_count', 'custom_tool_call'):
                            continue
                        matches = [s for s in strings(payload) if term in s.casefold()]
                        if not matches:
                            continue
                        text = min(matches, key=len)
                    else:
                        text = line
                    print(f'{path.resolve()}:{number}: {preview(text, term)}')
                    count += 1
                    if count >= args.limit:
                        print(f'Result limit reached ({args.limit}); narrow the search.', file=sys.stderr)
                        return 0
        except (OSError, UnicodeError) as exc:
            print(f'Cannot read {path}: {exc}', file=sys.stderr)
            errors += 1
    return 1 if errors else 0


if __name__ == '__main__':
    sys.exit(main())
