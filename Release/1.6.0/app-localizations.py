#!/usr/bin/env python3
"""Fill only missing or empty Xcode String Catalog translations. Dry run by default."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import stat
import tempfile


def unique_object(pairs):
    out = {}
    for key, value in pairs:
        if key in out:
            raise ValueError('Duplicate JSON key ' + repr(key))
        out[key] = value
    return out


def parse(data):
    return json.loads(data, object_pairs_hook=unique_object)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('catalog', type=Path, nargs='?', default=Path('Localizable.xcstrings'))
    parser.add_argument('--apply', action='store_true', help='Replace validated entries in place')
    args = parser.parse_args()
    path = args.catalog
    if path.is_symlink() or not path.is_file():
        raise SystemExit('Expected a regular .xcstrings file.')
    original = path.read_bytes()
    src = original.decode('utf-8')
    catalog = parse(src)
    if catalog['sourceLanguage'] != 'en' or catalog['version'] != '1.0':
        raise SystemExit('Expected an English Xcode 1.0 string catalog.')
    strings = catalog['strings']
    translations = parse(Path(__file__).with_suffix('.json').read_text(encoding='utf-8'))
    locales = {'de', 'es', 'fr', 'zh-Hans'}
    changes = []
    updated = matching = 0
    decoder = json.JSONDecoder(object_pairs_hook=unique_object)
    for key, localized in translations.items():
        if key not in strings:
            raise SystemExit('Missing key in the target catalog: ' + key)
        entry = strings[key]
        if not entry.get('shouldTranslate', True) or entry.get('extractionState') == 'stale':
            raise SystemExit('Refusing to edit inactive entry: ' + key)
        # Use the source range of the value to keep all surrounding Xcode formatting intact.
        quoted_key = json.dumps(key, ensure_ascii=False)
        positions = list(re.finditer(r'^    ' + re.escape(quoted_key) + r' *: *', src, re.M))
        if len(positions) != 1:
            raise SystemExit('Unexpected Xcode formatting for ' + repr(key))
        start = positions[0].end()
        old, end = decoder.raw_decode(src, start)
        if old != entry:
            raise SystemExit('Could not isolate the source range for ' + repr(key))
        for language, text in localized.items():
            if language not in locales or not text.strip():
                raise SystemExit('Unknown locale or blank value for ' + repr(key))
            # This patch uses exactly two substitution types, in the original order.
            tokens = r'%(?:lld|@|.)'
            if re.findall(tokens, key) != re.findall(tokens, text) or text.count('%') != key.count('%'):
                raise SystemExit('Changed placeholders for ' + repr((key, language)))
            variants = entry.setdefault('localizations', {})
            existing = variants.get(language)
            if existing is not None:
                if set(existing) != {'stringUnit'}:
                    raise SystemExit('Refusing to overwrite an alternative form for ' + repr((key, language)))
                unit = existing['stringUnit']
                if unit.get('value') == text and unit.get('state') == 'translated':
                    matching += 1
                    continue
                if unit.get('value') != '':
                    raise SystemExit('Refusing to overwrite a different translation for ' + repr((key, language)))
            else:
                unit = {}
                variants[language] = {'stringUnit': unit}
            unit.update(state='translated', value=text)
            updated += 1
        if old != entry:
            formatted = json.dumps(entry, ensure_ascii=False, indent=2, separators=(',', ' : '))
            changes.append((start, end, formatted.replace('\n', '\n    ')))
    result = src
    for start, end, replacement in sorted(changes, reverse=True):
        result = result[:start] + replacement + result[end:]
    if parse(result) != catalog:
        raise SystemExit('Round-trip validation failed. No file written.')
    incomplete = [(k, lang) for k, entry in strings.items() for lang in sorted(locales)
                  if entry.get('extractionState') != 'stale' and entry.get('shouldTranslate', True)
                  and (lang not in entry.get('localizations', {})
                       or entry['localizations'][lang].get('stringUnit', {}).get('value') == '')]
    if incomplete:
        raise SystemExit('Additional unresolved strings found. Refusing to write: ' + repr(incomplete[:10]))
    print(f'{len(changes)} keys, {updated} translations to apply, {matching} already match. No blank or missing translations after patch.')
    print('Input SHA256', hashlib.sha256(original).hexdigest())
    if not args.apply or not updated:
        print('File unchanged.')
        return
    # Atomically replace only if the source still matches the snapshot read above.
    tmp = None
    try:
        with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as f:
            tmp = Path(f.name)
            f.write(result.encode('utf-8'))
            f.flush()
            os.fsync(f.fileno())
        tmp.chmod(stat.S_IMODE(path.stat().st_mode))
        if path.is_symlink() or path.read_bytes() != original:
            raise SystemExit('Concurrent edit detected. No file written.')
        os.replace(tmp, path)
        print('Updated', path, 'SHA256', hashlib.sha256(path.read_bytes()).hexdigest())
    finally:
        if tmp is not None and tmp.exists():
            tmp.unlink()


if __name__ == '__main__':
    main()
