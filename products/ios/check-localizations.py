"""Check native string resources and, optionally, the translations in an Xcode export."""

import argparse
from collections import Counter
import json
from pathlib import Path
import re
import xml.etree.ElementTree as ET


IOS = Path(__file__).resolve().parent
CATALOGUES = (
    'App/Localizable.xcstrings', 'Share/Localizable.xcstrings',
    'Widget/Localizable.xcstrings', 'SharedViews/WidgetPlan.xcstrings',
)
PACKAGES = ('PlanetCore', 'PlanetTools')
PLACEHOLDER = re.compile(
    r"%(?:%|(?:(?P<position>[1-9]\d*)\$)?[-+#0']*\d*(?:\.\d+)?"
    r'(?P<kind>(?:hh|ll|[hljztL])?[diouxXfFeEgGaAcCsSpn]|@))'
)
STRING_ROW = re.compile(r'("(?:[^"\\]|\\.)*")\s*=\s*("(?:[^"\\]|\\.)*")\s*;')
SWIFT_STATIC_COPY = re.compile(
    r'(?<![\w.])(?:Text|Label|Toggle|Picker|Button|Menu|GroupBox|Section|TextField|SecureField|Link|NavigationLink'
    r'|ProgressView|ShareLink|LabeledContent|ContentUnavailableView|Summary|IntentDescription'
    r'|GuideHeading|GuideLinkLabel|GuideCondition|GuideSection|GuideAnswer'
    r'|DatePicker|Stepper|SharePreview|DisplayRepresentation)\s*\(\s*(?:title:\s*)?'
    r'|\bGuide(?:Reading)?Page\(\.\w+,\s*title:\s*'
    r'|@Parameter\(\s*title:\s*'
    r'|\.(?:alert|confirmationDialog|navigationTitle|accessibilityLabel|accessibilityHint|help'
    r'|configurationDisplayName|description|needsValueError)\s*\(\s*'
    r'|\bString\(localized:\s*|\bLocalizedStringResource\s*=\s*'
    r'|\b(?:requestValueDialog|shortTitle|dialog):\s*'
)
SWIFT_STATIC_LITERAL = re.compile(r'"((?:[^"\\]|\\.)*)"(?!\s*[+?])(?=\s*[,)}{;]|\s*$)')


def signature(text: str) -> Counter[tuple[int, str]]:
    """Apple's positional markers let translators reorder arguments without changing their types."""
    arguments: Counter[tuple[int, str]] = Counter()
    position = 1
    positional = None
    for match in PLACEHOLDER.finditer(text):
        kind = match['kind']
        if kind is None:  # %% is a literal percent.
            continue
        has_index = match['position'] is not None
        if positional is not None and positional != has_index:
            raise ValueError('use either positional arguments throughout (e.g. %2$@), or none')
        positional = has_index
        arguments[int(match['position']) if has_index else position, kind] += 1
        position += 1
    return arguments


def compatible(source: str, translated: str) -> str | None:
    try:
        if signature(source) != signature(translated):
            return f'keep the argument indexes and types from {source!r} (use %1$@, %2$lld to reorder)'
    except ValueError as error:
        return str(error)
    return None


def check_catalogue(path: Path, language: str) -> tuple[int, list[str]]:
    data = json.loads(path.read_text(encoding='utf-8'))
    if data['sourceLanguage'] != 'en' or not data['strings']:
        return 0, ['Set the catalogue source language to en and include its English keys.']

    errors = []
    for key, entry in data['strings'].items():
        localizations = entry.get('localizations', {})
        target = localizations.get(language, {})
        source = localizations.get('en', {})
        source_plural = source.get('variations', {}).get('plural')
        if source_plural is not None:
            variants = target.get('variations', {}).get('plural', {})
            required = ('one', 'other') if language == 'de' else ('other',)
            for category in required:
                if category not in variants:
                    errors.append(f'{key!r}: add the {language} {category!r} plural.')
            for category, variant in variants.items():
                original = source_plural.get(category, source_plural['other'])['stringUnit']['value']
                check_unit(errors, f'{key!r} ({category})', language, original, variant.get('stringUnit', {}))
        else:
            original = source.get('stringUnit', {}).get('value', key)
            check_unit(errors, repr(key), language, original, target.get('stringUnit', {}))
    return len(data['strings']), errors


def check_unit(errors: list[str], key: str, language: str, source: str, unit: dict) -> None:
    value = unit.get('value', '')
    if unit.get('state') != 'translated' or not value.strip():
        errors.append(f'{key}: add a {language} translation and mark it Translated in Xcode.')
    elif problem := compatible(source, value):
        errors.append(f'{key} ({language}): {problem}.')


def read_strings(path: Path) -> dict[str, str]:
    result = {}
    for index, line in enumerate(path.read_text(encoding='utf-8').splitlines(), 1):
        if not line.strip() or line.lstrip().startswith('//'):
            continue
        match = STRING_ROW.fullmatch(line.strip())
        if not match:
            raise ValueError(f'{path}:{index}: write one quoted "key" = "value"; pair per line.')
        key, value = map(json.loads, match.groups())
        if key in result:
            raise ValueError(f'{path}:{index}: remove the duplicate key {key!r}.')
        result[key] = value
    return result


def check_package(path: Path, language: str) -> tuple[int, list[str]]:
    source = read_strings(path / 'en.lproj/Localizable.strings')
    translated = read_strings(path / f'{language}.lproj/Localizable.strings')
    errors = [f'{key!r}: remove the {language} key or add its English source.' for key in translated.keys() - source.keys()]
    for key, value in source.items():
        target = translated.get(key, '')
        if not target.strip():
            errors.append(f'{key!r}: add the {language} translation in {language}.lproj/Localizable.strings.')
        elif problem := compatible(value, target):
            errors.append(f'{key!r} ({language}): {problem}.')
    return len(source), errors


def check_static_copy() -> tuple[int, list[str]]:
    """Find simple source literals before Xcode runs. The Xcode export owns compiler extraction."""
    catalogues = {
        IOS / name: json.loads((IOS / name).read_text(encoding='utf-8'))['strings']
        for name in CATALOGUES
    }
    app = IOS / 'App/Localizable.xcstrings'
    widget = IOS / 'Widget/Localizable.xcstrings'
    sources = [
        (path, [IOS / target / 'Localizable.xcstrings'])
        for target in ('App', 'Share', 'Widget') for path in sorted((IOS / target).glob('*.swift'))
    ]
    sources.extend([
        (IOS / 'SharedViews/JournalQuickAction.swift', [app, widget]),
        (IOS / 'SharedViews/HomeScreenPlanCard.swift', [IOS / 'SharedViews/WidgetPlan.xcstrings']),
    ])
    errors = []
    count = 0
    for path, tables in sources:
        for number, line in enumerate(path.read_text(encoding='utf-8').splitlines(), 1):
            if line.lstrip().startswith('//'):
                continue
            for entrypoint in SWIFT_STATIC_COPY.finditer(line):
                literal = SWIFT_STATIC_LITERAL.match(line, entrypoint.end())
                if literal is None or '\\(' in literal[1] or not re.search(r'[a-zA-Z]', literal[1]):
                    continue
                key = json.loads('"' + literal[1] + '"')
                count += 1
                for table in tables:
                    if key not in catalogues[table]:
                        errors.append(
                            f'{path.relative_to(IOS)}:{number}: {key!r}: add the English key and translation '
                            f'to {table.relative_to(IOS)}, or use a verbatim initializer for an identifier.'
                        )
    return count, errors


def check_xliff(path: Path, language: str) -> tuple[int, list[str]]:
    """Use Xcode's extraction to find player-facing keys missing from the checked-in tables."""
    namespace = {'x': 'urn:oasis:names:tc:xliff:document:1.2'}
    files = ET.parse(path).findall('x:file', namespace)
    if not files:
        raise ValueError('Pass the XLIFF 1.2 file from the Xcode localization export.')
    errors = []
    count = 0
    for file in files:
        source_file = file.get('original', str(path))
        if file.get('target-language') != language:
            errors.append(f'{source_file}: export Xcode localization data for {language}.')
            continue
        for unit in file.findall('.//x:trans-unit', namespace):
            source = unit.find('x:source', namespace)
            if unit.get('translate') == 'no' or source is None or not ''.join(source.itertext()).strip():
                continue
            count += 1
            key = unit.get('id', ''.join(source.itertext()))
            target = unit.find('x:target', namespace)
            if (target is None or not ''.join(target.itertext()).strip()
                    or target.get('state', '').startswith('needs-') or target.get('state') == 'new'):
                errors.append(f'{source_file}: {key!r}: add or finish the {language} translation in Xcode.')
    if not count and not errors:
        raise ValueError('The Xcode export contains no translatable units.')
    return count, errors


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--language', default='de', help='language to check against English (default: de)')
    parser.add_argument('--xliff', type=Path, help='also check the .xliff file inside a fresh Xcode .xcloc export')
    args = parser.parse_args()
    if not re.fullmatch(r'[a-zA-Z0-9]+(?:-[a-zA-Z0-9]+)*', args.language):
        parser.error('use a language tag such as de, fr or zh-Hant')
    failed = False
    inputs = [(IOS / path, check_catalogue) for path in CATALOGUES] + [
        (IOS / 'Sources' / target / 'Resources', check_package) for target in PACKAGES
    ]
    for path, check in inputs:
        label = path.relative_to(IOS)
        try:
            count, errors = check(path, args.language)
        except (OSError, ValueError, KeyError) as error:
            count, errors = 0, [str(error)]
        if errors:
            failed = True
            for error in errors:
                print(f'{label}: {error}')
        else:
            print(f'{label}: {count} keys checked for {args.language}.')
    if not failed:
        count, errors = check_static_copy()
        if errors:
            failed = True
            for error in errors:
                print(error)
        else:
            print(f'{count} simple Swift source literals checked against their catalogues.')
    if args.xliff:
        try:
            count, errors = check_xliff(args.xliff, args.language)
        except (OSError, ValueError, ET.ParseError) as error:
            count, errors = 0, [str(error)]
        if errors:
            failed = True
            for error in errors:
                print(f'{args.xliff}: {error}')
        else:
            print(f'{args.xliff}: {count} Xcode export units checked for {args.language}.')
    return int(failed)


if __name__ == '__main__':
    raise SystemExit(main())
